import Combine
import Foundation
import QuartzCore
import RealityKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import simd
import ShotKit
import StoryboardKit
import os

let sgLog = Logger(subsystem: "com.storyboarder.ipad", category: "SG")

/// Tags an entity with the scene object it renders, for hit testing.
struct SGTag: Component { var id: String }

/// The RealityKit scene behind the Shot Generator: builds and updates one entity per scene
/// object, frames it through the active camera, and renders shots.
@MainActor
final class SGViewport {
    /// The live view, released by `tearDown()`. A hosted UIView carries the SwiftUI environment
    /// (and with it the model) in its trait collection, so a model that kept its view would keep
    /// itself alive, and its scene would keep running in RealityKit's shared engine.
    private(set) var arView: ARView!
    private let root = AnchorEntity(world: .zero)
    private let camera = PerspectiveCamera()
    private let sun = DirectionalLight()
    private let fill = DirectionalLight()
    private var ground = ModelEntity()
    private var room = Entity()
    private var environment = Entity()
    private var environmentKey = ""
    private var roomKey = ""
    private var nodes: [String: SGNode] = [:]
    private var shading: SGShading = .outline
    private var selection: Set<String> = []
    private var gizmosHidden = false
    private var ambientKey = -1.0
    var projectFolder: URL?

    /// The live view is larger than the shot: the 3D world runs on past the camera's frame to
    /// fill the screen. `shotRect` is that frame inside the view (centred in it), and the live
    /// camera's field of view is widened by `overscan`, so inside the frame the picture is
    /// exactly the shot. Snapshots are cropped back to it.
    private(set) var shotRect: CGRect?
    private var overscan: Float = 1
    /// The active camera's own (shot) vertical field of view, in degrees.
    private var shotFov: Float = 22.25

    /// The live view's vertical field of view, in radians: the shot's, widened by the overscan.
    var liveFieldOfView: Float { camera.camera.fieldOfViewInDegrees * .pi / 180 }

    // MARK: camera flight

    /// The camera the view looks through, and its pose as the scene has it now.
    private var activeCameraID: String?
    private var cameraTarget: (position: SIMD3<Float>, orientation: simd_quatf, fov: Float)?
    /// Switching cameras flies the view from where it was to the new camera instead of cutting.
    private var cameraFlight: (position: SIMD3<Float>, orientation: simd_quatf, fov: Float, start: CFTimeInterval, from: String)?
    /// How far the current flight has come (0...1, eased).
    private var flightProgress: Float = 0
    private var lastScene: SGScene?

    /// The camera whose body is left out of the picture, as we are inside it. Mid-flight both
    /// show: the camera we leave appears once we are clear of it, and the one we head for
    /// disappears only as we arrive inside it.
    private var hiddenCamera: String? {
        guard let flight = cameraFlight else { return activeCameraID }
        if flightProgress < 0.1 { return flight.from }
        if flightProgress > 0.9 { return activeCameraID }
        return nil
    }

    /// Shows or hides the two cameras' bodies as the flight passes through them.
    private func updateCameraBodies(_ ids: [String?]) {
        guard let scene = lastScene else { return }
        let hidden = hiddenCamera
        for case let id? in ids {
            guard let o = scene[id], let node = nodes[id] else { continue }
            node.entity.isEnabled = o.visible && id != hidden
        }
    }
    static let flightDuration: CFTimeInterval = 0.6
    /// Called on every frame of a flight, so overlays that project through the camera follow it.
    var onCameraMoved: (() -> Void)?

    private func placeCamera(_ position: SIMD3<Float>, _ orientation: simd_quatf, fov: Float) {
        camera.position = position
        camera.orientation = orientation
        shotFov = fov
        updateFieldOfView()
    }

    private func startFlight(from previous: String) {
        // Retargeted mid-flight: the camera we were heading for is the one we now leave.
        // Stepped from `frameTick`, so every rendered frame has a fresh pose.
        cameraFlight = (camera.position, camera.orientation, shotFov, CACurrentMediaTime(), previous)
        flightProgress = 0
    }

    // MARK: frame pacing

    /// RealityKit's per-frame update, run just before each frame renders.
    private var frameUpdates: Cancellable?
    /// A scene that arrived after this frame already had one applied: it waits for the next frame.
    private var pending: (scene: SGScene, selection: Set<String>, hiddenGizmos: Bool)?
    private var appliedThisFrame = false
    /// Called after each scene is applied, so overlays that project through the camera refresh.
    var onApplied: (() -> Void)?

    private func frameTick() {
        appliedThisFrame = false
        flushPending()
        if cameraFlight != nil { stepFlight() }
    }

    private func flushPending() {
        guard let p = pending else { return }
        pending = nil
        appliedThisFrame = true
        applyNow(p.scene, selection: p.selection, hiddenGizmos: p.hiddenGizmos)
    }

    /// ARView has no draw-on-demand mode, so a still scene is redrawn at a low rate instead.
    private static let idleDelay: CFTimeInterval = 0.6
    private var idle = false
    private var lastActivity: CFTimeInterval = 0
    private var idleCheck: Task<Void, Never>?

    /// Back to the full frame rate; it drops again once nothing has changed for a moment.
    func noteActivity() {
        lastActivity = CACurrentMediaTime()
        if idle {
            idle = false
            arView?.__preferredFrameRate = Float(settings.sgActiveFrameRate)
        }
        guard idleCheck == nil, settings.sgIdlePowerSaving else { return }
        idleCheck = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let wait = self?.idleWait() else { return }
                if wait <= 0 { self?.goIdle(); return }
                try? await Task.sleep(for: .seconds(wait))
            }
        }
    }

    private func idleWait() -> CFTimeInterval {
        // A camera flight keeps the full rate until it lands.
        if cameraFlight != nil { return Self.idleDelay }
        // Power saving turned off: end the check (goIdle then leaves the rate alone).
        if !settings.sgIdlePowerSaving { return 0 }
        return Self.idleDelay - (CACurrentMediaTime() - lastActivity)
    }

    private func goIdle() {
        idleCheck = nil
        guard settings.sgIdlePowerSaving else { return }
        idle = true
        arView?.__preferredFrameRate = 20
    }

    private func stepFlight() {
        guard let flight = cameraFlight, let target = cameraTarget else { finishFlight(); return }
        let t = min(1, (CACurrentMediaTime() - flight.start) / Self.flightDuration)
        // Ease in and out (smootherstep): the move starts and lands gently.
        let e = Float(t * t * t * (t * (t * 6 - 15) + 10))
        let before = hiddenCamera
        flightProgress = e
        if hiddenCamera != before { updateCameraBodies([flight.from, activeCameraID]) }
        placeCamera(simd_mix(flight.position, target.position, SIMD3(repeating: e)),
                    simd_slerp(flight.orientation, target.orientation, e),
                    fov: flight.fov + (target.fov - flight.fov) * e)
        onCameraMoved?()
        if t >= 1 { finishFlight() }
    }

    private func finishFlight() {
        let from = cameraFlight?.from
        cameraFlight = nil
        flightProgress = 0
        updateCameraBodies([from, activeCameraID])
        noteActivity()
        if let target = cameraTarget { placeCamera(target.position, target.orientation, fov: target.fov) }
        onCameraMoved?()
    }

    /// Places the shot's frame inside a live view of `size` (points).
    func frameShot(_ rect: CGRect, in size: CGSize) {
        guard rect.height > 1, size.height > 1 else { return }
        shotRect = rect
        overscan = Float(size.height / rect.height)
        updateFieldOfView()
        for n in nodes.values { n.setOutlineScale(outlineScale) }
    }

    /// Outlines are sized against the shot, as on the desktop, not the wider live view.
    var outlineScale: Float { 1 / max(overscan, 0.01) }

    private func updateFieldOfView() {
        let half = shotFov * .pi / 360
        camera.camera.fieldOfViewInDegrees = 2 * atan(tan(half) * overscan) * 180 / .pi
    }

    /// Rest-pose model matrices of each character, for framing and pose handles.
    private(set) var characterJoints: [String: (rig: CharacterRig, matrices: [simd_float4x4], world: simd_float4x4)] = [:]

    init() {
        #if os(macOS)
        arView = SGMacARView(frame: CGRect(x: 0, y: 0, width: 800, height: 450))
        #else
        arView = ARView(frame: CGRect(x: 0, y: 0, width: 800, height: 450), cameraMode: .nonAR, automaticallyConfigureSession: false)
        arView.renderOptions = [.disableMotionBlur, .disableDepthOfField, .disableGroundingShadows, .disableCameraGrain,
                                .disableFaceMesh, .disableHDR, .disablePersonOcclusion]
        #endif
        arView.environment.background = .color(.init(white: 0.9, alpha: 1))
        // 60 fps unless ProMotion is turned on in Settings: half the frames, half the GPU load.
        arView.__preferredFrameRate = Float(settings.sgActiveFrameRate)
        arView.contentScaleFactor = liveScale
        observeSettings()
        arView.scene.addAnchor(root)
        frameUpdates = arView.scene.subscribe(to: SceneEvents.Update.self) { [weak self] _ in
            MainActor.assumeIsolated { self?.frameTick() }
        }
        root.addChild(camera)
        root.addChild(sun)
        root.addChild(fill)
        sun.light.intensity = 3000
        // No shadows anywhere: the desktop draws none, and shadow maps re-render every frame.
        fill.light.intensity = 600
        fill.orientation = simd_quatf(angle: -.pi / 2.5, axis: [1, 0, 0]) * simd_quatf(angle: .pi, axis: [0, 1, 0])
        buildGround()
        warmUpShaders()
        Task { await setUpAmbient() }
    }

    // MARK: world

    /// The desktop's floor: a 45 m plane with `grid_floor_1.png` repeated 100 times, just below 0.
    private func buildGround() {
        let size: Float = 135 / 3
        let repeats: Float = 100
        var d = MeshDescriptor(name: "ground")
        let h = size / 2
        d.positions = MeshBuffer([[-h, 0, -h], [h, 0, -h], [h, 0, h], [-h, 0, h]])
        d.normals = MeshBuffer([[0, 1, 0], [0, 1, 0], [0, 1, 0], [0, 1, 0]])
        d.textureCoordinates = MeshBuffer([[0, repeats], [repeats, repeats], [repeats, 0], [0, 0]])
        d.primitives = .triangles([0, 2, 1, 0, 3, 2])
        guard let mesh = try? MeshResource.generate(from: [d]) else { return }
        var m = PhysicallyBasedMaterial()
        m.roughness = .init(floatLiteral: 1); m.metallic = .init(floatLiteral: 0)
        m.specular = .init(floatLiteral: 0)
        if let tex = SGAssets.shared.texture(SGAssets.shared.library.root.appending(path: "grid_floor_1.png"), repeating: true) {
            m.baseColor = .init(tint: .white, texture: .init(tex, sampler: SGAssets.repeatSampler))
        }
        ground = ModelEntity(mesh: mesh, materials: [m])
        ground.position.y = -0.03
        root.addChild(ground)
    }

    /// RealityKit compiles a material's GPU pipeline the first time it draws it, and draws
    /// nothing for that entity until then: seconds of lag on the first character or prop in a
    /// fresh scene. Draw one of each kind, tiny and in front of the camera, while loading.
    private func warmUpShaders() {
        let holder = Entity()
        holder.position = [0, 0, -1]
        // Far below a pixel: drawn (so the pipelines compile) but never seen.
        holder.scale = SIMD3(repeating: 0.00005)
        camera.addChild(holder)
        let samples: [(SGObject, Bool)] = [
            (SGScene.makeCharacter(id: "warm-c0", model: "adult-female", height: 1.65, x: 0, y: 0), false),
            (SGScene.makeCharacter(id: "warm-c1", model: "adult-female", height: 1.65, x: 0, y: 0), true),
            (SGScene.makeObject(id: "warm-o0", model: "box", x: 0, y: 0), false),
            (SGScene.makeObject(id: "warm-o1", model: "box", x: 0, y: 0), true),
            (SGScene.makeLight(id: "warm-l0", x: 0, y: 0), false),
        ]
        for (o, selected) in samples {
            let n = SGNode(id: o.id)
            holder.addChild(n.entity)
            n.update(o, viewport: self, selected: selected, shading: .outline, force: false, activeCamera: "", hideGizmos: false)
            // Outlines are sized on screen, not with the object: at full weight the selected
            // samples showed as an orange dot in the middle of the view. Zero weight uses the
            // same shader, drawing nothing past the body.
            n.setOutlineScale(0)
            n.disablePicking()
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            holder.removeFromParent()
            for (o, _) in samples { self?.characterJoints[o.id] = nil }
        }
    }

    private func setUpAmbient() async {
        // A uniform grey sky: soft, even ambient light like the desktop's AmbientLight.
        let w = 64, h = 32
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
        ctx.setFillColor(gray: 0.75, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        guard let image = ctx.makeImage(), let env = try? await EnvironmentResource(equirectangular: image),
              let arView else { return }
        arView.environment.lighting.resource = env
    }

    /// Ends the live view when the Shot Generator closes: empties its scene, detaches it and lets
    /// it go, so nothing from this session stays in the renderer the next one uses.
    func tearDown() {
        guard let view = arView else { return }
        frameUpdates?.cancel()
        frameUpdates = nil
        idleCheck?.cancel()
        idleCheck = nil
        pending = nil
        view.scene.anchors.removeAll()
        #if os(iOS)
        view.gestureRecognizers?.forEach(view.removeGestureRecognizer)
        #endif
        view.removeFromSuperview()
        arView = nil
    }

    private func updateRoom(_ world: SGWorld) {
        let key = "\(world.roomVisible)-\(world.roomWidth)-\(world.roomLength)-\(world.roomHeight)"
        guard key != roomKey else { return }
        roomKey = key
        room.removeFromParent()
        room = Entity()
        guard world.roomVisible else { return }
        let w = Float(world.roomWidth), l = Float(world.roomLength), h = Float(world.roomHeight)
        var m = PhysicallyBasedMaterial()
        m.roughness = .init(floatLiteral: 1); m.specular = .init(floatLiteral: 0)
        if let tex = SGAssets.shared.texture(SGAssets.shared.library.root.appending(path: "grid_wall2.png"), repeating: true) {
            m.baseColor = .init(tint: .white, texture: .init(tex, sampler: SGAssets.repeatSampler))
        }
        if let mesh = Self.roomMesh(width: w, length: l, height: h) {
            room.addChild(ModelEntity(mesh: mesh, materials: [m]))
        }
        root.addChild(room)
    }

    private func updateEnvironment(_ world: SGWorld) {
        let p = world.environmentPosition
        let key = "\(world.environmentFile ?? "")-\(world.environmentVisible)"
        if key != environmentKey {
            environmentKey = key
            environment.removeFromParent()
            environment = Entity()
            if world.environmentVisible, let file = world.environmentFile,
               let url = SGAssets.shared.library.modelURL(file, type: .object, projectFolder: projectFolder),
               let model = SGAssets.shared.staticModel(url) {
                for part in model.parts {
                    environment.addChild(ModelEntity(mesh: part.mesh, materials: [SGMaterials.surface(texture: part.texture, color: part.color, tint: "#000000", shading: shading, grayscale: world.environmentGrayscale)]))
                }
            }
            root.addChild(environment)
        }
        environment.position = SIMD3(Float(p.x), Float(p.z), Float(p.y))
        environment.orientation = simd_quatf(angle: Float(world.environmentRotation), axis: [0, 1, 0])
        environment.scale = SIMD3(repeating: Float(world.environmentScale))
    }

    /// Four walls and a ceiling facing inward (desktop build-square-room: texture repeat 4.5
    /// per 13.2 m).
    static func roomMesh(width w: Float, length l: Float, height h: Float) -> MeshResource? {
        let k: Float = 4.5 / 13.2
        let x = w / 2, z = l / 2
        var pos: [SIMD3<Float>] = [], nrm: [SIMD3<Float>] = [], uv: [SIMD2<Float>] = [], idx: [UInt32] = []
        func quad(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>, _ n: SIMD3<Float>, _ uw: Float, _ uh: Float) {
            let base = UInt32(pos.count)
            pos += [a, b, c, d]
            nrm += [n, n, n, n]
            uv += [[0, 0], [uw * k, 0], [uw * k, uh * k], [0, uh * k]]
            idx += [base, base + 1, base + 2, base, base + 2, base + 3]
        }
        // Each quad is wound counter-clockwise as seen from inside the room.
        quad([-x, 0, -z], [x, 0, -z], [x, h, -z], [-x, h, -z], [0, 0, 1], w, h)    // back
        quad([x, 0, z], [-x, 0, z], [-x, h, z], [x, h, z], [0, 0, -1], w, h)       // front
        quad([-x, 0, z], [-x, 0, -z], [-x, h, -z], [-x, h, z], [1, 0, 0], l, h)    // left
        quad([x, 0, -z], [x, 0, z], [x, h, z], [x, h, -z], [-1, 0, 0], l, h)       // right
        quad([-x, h, -z], [x, h, -z], [x, h, z], [-x, h, z], [0, -1, 0], w, l)     // ceiling
        var d = MeshDescriptor(name: "room")
        d.positions = MeshBuffer(pos)
        d.normals = MeshBuffer(nrm)
        d.textureCoordinates = MeshBuffer(uv)
        d.primitives = .triangles(idx)
        return try? MeshResource.generate(from: [d])
    }

    // MARK: apply

    /// Shows `scene`. Touches can arrive faster than frames are drawn (120 Hz on ProMotion),
    /// so at most one scene is applied per frame: the first right away, for the lowest latency,
    /// and any later one in the same frame just before the next frame renders.
    func apply(_ scene: SGScene, selection: Set<String>, hiddenGizmos: Bool = false) {
        guard let arView else { return }
        noteActivity()
        // Off screen RealityKit may not tick frames, so nothing would pick up a waiting scene.
        if appliedThisFrame && arView.window != nil {
            pending = (scene, selection, hiddenGizmos)
        } else {
            pending = nil
            appliedThisFrame = true
            applyNow(scene, selection: selection, hiddenGizmos: hiddenGizmos)
        }
    }

    private var backgroundKey: Int?

    private func applyNow(_ scene: SGScene, selection: Set<String>, hiddenGizmos: Bool) {
        let world = scene.world
        let shadingChanged = world.shadingMode != shading
        shading = world.shadingMode
        self.selection = selection

        if world.backgroundColor != backgroundKey {
            backgroundKey = world.backgroundColor
            arView.environment.background = .color(PlatformColor(rgb: world.backgroundColor))
        }
        ground.isEnabled = world.ground
        let ambient = world.ambientIntensity
        if ambient != ambientKey {
            ambientKey = ambient
            arView.environment.lighting.intensityExponent = Float(log2(max(ambient, 0.02) * 2))
        }
        sun.light.intensity = Float(world.directionalIntensity) * 6000
        sun.orientation = simd_quatf(angle: Float(world.directionalRotation), axis: [0, 1, 0])
            * simd_quatf(angle: -Float(world.directionalTilt), axis: [1, 0, 0])
        updateRoom(world)
        updateEnvironment(world)

        // Remove deleted objects
        for id in nodes.keys where scene[id] == nil {
            nodes[id]?.entity.removeFromParent()
            nodes[id] = nil
            characterJoints[id] = nil
        }
        // A different camera: fly there (only once the view is on screen to watch it). Started
        // before the objects update, so they already know which camera body to leave out.
        if scene[scene.activeCamera] != nil {
            if let previous = activeCameraID, previous != scene.activeCamera, arView.window != nil {
                startFlight(from: previous)
            }
            activeCameraID = scene.activeCamera
        }
        lastScene = scene

        // Characters first, so attachables can find their bones.
        let all = scene.all
        for object in all where object.type != .attachable { update(object, hiddenGizmos: hiddenGizmos, shadingChanged: shadingChanged) }
        for object in all where object.type == .attachable { update(object, hiddenGizmos: hiddenGizmos, shadingChanged: shadingChanged) }

        if let cam = scene[scene.activeCamera] {
            cameraTarget = (cam.position, cam.orientation, Float(cam.fov))
            // Mid-flight the flight places the camera, heading for the (possibly moving) target.
            if cameraFlight == nil {
                placeCamera(cam.position, cam.orientation, fov: Float(cam.fov))
            }
            camera.camera.near = 0.01
            camera.camera.far = 1000
        }
        onApplied?()
    }

    private func update(_ object: SGObject, hiddenGizmos: Bool, shadingChanged: Bool) {
        let node = nodes[object.id] ?? {
            let n = SGNode(id: object.id)
            root.addChild(n.entity)
            nodes[object.id] = n
            return n
        }()
        node.update(object, viewport: self, selected: selection.contains(object.id) || (object.group.map(selection.contains) ?? false),
                    shading: shading, force: shadingChanged, activeCamera: hiddenCamera ?? "", hideGizmos: hiddenGizmos || gizmosHidden)
    }

    /// The objects under the pointer (one, or a whole group): outlined softly to show a click
    /// would select them.
    private var hovered: Set<String> = []

    func setHovered(_ ids: Set<String>) {
        guard ids != hovered else { return }
        for id in hovered.subtracting(ids) { nodes[id]?.setHovered(false) }
        for id in ids.subtracting(hovered) { nodes[id]?.setHovered(true) }
        hovered = ids
        noteActivity()
    }

    func setGizmosHidden(_ hidden: Bool) {
        gizmosHidden = hidden
        for n in nodes.values { n.setGizmoHidden(hidden) }
    }

    fileprivate func record(character id: String, rig: CharacterRig, matrices: [simd_float4x4], world: simd_float4x4) {
        characterJoints[id] = (rig, matrices, world)
    }

    /// World transform of a character's bone.
    func boneWorld(character id: String, bone: String) -> simd_float4x4? {
        guard let c = characterJoints[id], let i = c.rig.jointIndex[bone] else { return nil }
        return c.world * c.matrices[i]
    }

    /// Where an object's move/rotate gizmo sits: the middle of what it draws, carried with the
    /// object as it moves and turns.
    func gizmoCenter(_ id: String) -> SIMD3<Float>? {
        guard let e = nodes[id]?.entity else { return nil }
        let b = e.visualBounds(relativeTo: e)
        let local = b.isEmpty || !b.center.x.isFinite ? .zero : b.center
        return (e.transformMatrix(relativeTo: nil) * SIMD4(local, 1)).xyz
    }

    // MARK: hit testing

    /// A top-left view point (as the app's input and overlays use) in the coordinates ARView's
    /// own hit tests and rays expect. On the Mac, ARView is an unflipped NSView: its hit tests
    /// count from the bottom-left, so passing top-left points mirrored every pick vertically.
    private func arPoint(_ point: CGPoint) -> CGPoint {
        #if os(macOS)
        if !arView.isFlipped { return CGPoint(x: point.x, y: arView.bounds.height - point.y) }
        #endif
        return point
    }

    /// The camera ray through a top-left view point.
    func ray(through point: CGPoint) -> (origin: SIMD3<Float>, direction: SIMD3<Float>)? {
        arView.ray(through: arPoint(point))
    }

    func object(at point: CGPoint) -> String? {
        for hit in arView.hitTest(arPoint(point)).sorted(by: { $0.distance < $1.distance }) {
            var e: Entity? = hit.entity
            while let current = e {
                if let tag = current.components[SGTag.self] { return tag.id }
                e = current.parent
            }
        }
        return nil
    }

    /// Where a screen point's ray first touches a scene object, in world space.
    func surfacePoint(at point: CGPoint) -> SIMD3<Float>? {
        for hit in arView.hitTest(arPoint(point)).sorted(by: { $0.distance < $1.distance }) {
            var e: Entity? = hit.entity
            while let current = e {
                if current.components[SGTag.self] != nil { return hit.position }
                e = current.parent
            }
        }
        return nil
    }

    /// Where a screen point's ray meets a horizontal plane at `height`.
    func groundPoint(_ point: CGPoint, height: Float = 0) -> SIMD3<Float>? {
        guard let ray = ray(through: point) else { return nil }
        guard abs(ray.direction.y) > 1e-4 else { return nil }
        let t = (height - ray.origin.y) / ray.direction.y
        guard t > 0 else { return nil }
        return ray.origin + ray.direction * t
    }

    /// Projects a world point into view coordinates using the camera as it is now, not as of the
    /// last rendered frame (`ARView.project` lags a frame behind camera moves).
    func project(_ world: SIMD3<Float>) -> CGPoint? {
        guard let arView else { return nil }
        let size = arView.bounds.size
        guard size.width > 0, size.height > 0 else { return nil }
        let local = camera.transformMatrix(relativeTo: nil).inverse * SIMD4(world, 1)
        guard local.z < -0.01 else { return nil }
        let f = 1 / tan(camera.camera.fieldOfViewInDegrees * .pi / 360)
        let aspect = Float(size.width / size.height)
        let ndcX = (f / aspect) * local.x / -local.z
        let ndcY = f * local.y / -local.z
        return CGPoint(x: CGFloat((ndcX + 1) / 2) * size.width, y: CGFloat((1 - ndcY) / 2) * size.height)
    }

    // MARK: rendering

    private var settings: AppSettings { .shared }

    /// The live view's render scale, from the Render Resolution setting. The Simulator
    /// composites every Metal frame on the Mac, and at full Retina size it runs out of drawables
    /// and stalls for up to a second, so it always renders at 1×.
    private var liveScale: CGFloat {
        #if targetEnvironment(simulator)
        1
        #elseif os(macOS)
        min(settings.sgRenderQuality.scale, arView?.window?.backingScaleFactor ?? 2)
        #else
        min(settings.sgRenderQuality.scale, arView?.window?.screen.scale ?? 2)
        #endif
    }

    /// Follows the Shot Generator settings while the view is up.
    private func observeSettings() {
        withObservationTracking {
            _ = settings.sgProMotion
            _ = settings.sgRenderQuality
            _ = settings.sgIdlePowerSaving
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, arView != nil else { return }
                arView.contentScaleFactor = liveScale
                idle = true             // makes noteActivity set the new rate
                noteActivity()
                observeSettings()
            }
        }
    }

    /// Renders the shot exactly as framed, without helpers.

    func snapshot() async -> PlatformImage? {
        // A shot is always rendered from where the camera is, never from mid-flight.
        flushPending()
        for n in nodes.values { n.flushMorphs() }
        noteActivity()
        if cameraFlight != nil { finishFlight() }
        let hidden = gizmosHidden
        setGizmosHidden(true)
        for n in nodes.values { n.setSelectionHidden(true) }
        // Saved shots always render at full resolution.
        arView.contentScaleFactor = 2
        defer { arView.contentScaleFactor = liveScale }
        try? await Task.sleep(for: .milliseconds(120))
        let image: PlatformImage? = await withCheckedContinuation { c in
            arView.snapshot(saveToHDR: false) { c.resume(returning: $0) }
        }
        setGizmosHidden(hidden)
        for n in nodes.values { n.setSelectionHidden(false) }
        return image.map(cropToShot)
    }

    /// The part of a whole-view snapshot the camera frames.
    private func cropToShot(_ image: PlatformImage) -> PlatformImage {
        guard let shot = shotRect, let cg = image.cgImage, let arView, arView.bounds.width > 0 else { return image }
        let scale = CGFloat(cg.width) / arView.bounds.width
        let crop = CGRect(x: shot.minX * scale, y: shot.minY * scale, width: shot.width * scale, height: shot.height * scale)
            .integral.intersection(CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        guard !crop.isEmpty, let cropped = cg.cropping(to: crop) else { return image }
        #if os(macOS)
        return NSImage(cgImage: cropped)
        #else
        return PlatformImage(cgImage: cropped, scale: image.scale, orientation: image.imageOrientation)
        #endif
    }
}

/// One scene object's entity tree.
@MainActor
private final class SGNode {
    let id: String
    let entity = Entity()
    private var content = Entity()
    private var hulls: [ModelEntity] = []
    private var bodies: [ModelEntity] = []
    private var gizmo: Entity?
    private var last: SGObject?
    private var contentKey = ""
    private var selected = false
    private var hovered = false
    private var selectionHidden = false
    private var gizmoHidden = false
    private var shading: SGShading = .outline
    private var skinned: ModelEntity?
    private var rig: CharacterRig?
    /// The pose last sent to the skinned meshes, reused while the pose doesn't change.
    private var cachedLocals: [Transform] = []
    private var cachedMatrices: [simd_float4x4] = []
    /// Body shape (morph targets) baked into the current meshes. Rebuilding them is heavy, so
    /// while a slider drags they are rebuilt at most every `morphInterval`, plus once at the end.
    private var appliedMorphs: JSONValue?
    private var lastMorphBuild: CFTimeInterval = 0
    private var pendingMorph: SGObject?
    private var morphTask: Task<Void, Never>?
    private static let morphInterval: CFTimeInterval = 0.1
    private var collisionTask: Task<Void, Never>?
    private var pickable = true

    init(id: String) {
        self.id = id
        entity.components.set(SGTag(id: id))
        entity.addChild(content)
    }

    private func key(for o: SGObject) -> String {
        switch o.type {
        case .character: "\(o.model)|\(o.emotionPresetId ?? "")"     // body shape: see updateMorphs
        case .object, .attachable: o.model
        case .image: o.imageAttachmentIds.joined(separator: ",")
        case .volume: "\(o.volumeImageAttachmentIds)|\(o.numberOfLayers)|\(o.distanceBetweenLayers)|\(o.color)"
        default: o.type.rawValue
        }
    }

    func update(_ o: SGObject, viewport: SGViewport, selected: Bool, shading: SGShading, force: Bool, activeCamera: String, hideGizmos: Bool) {
        outlineScale = viewport.outlineScale
        let previous = last
        let k = key(for: o)
        let rebuild = force || k != contentKey || previous?.type != o.type
        let restyle = rebuild || selected != self.selected || o.tintColor != previous?.tintColor
            || o.opacity != previous?.opacity || o.color != previous?.color
        self.selected = selected
        self.shading = shading
        if rebuild {
            contentKey = k
            build(o, viewport: viewport)
        } else if o.type == .character, o.raw["morphTargets"] != appliedMorphs {
            updateMorphs(o)
        }
        if restyle { style(o) }
        last = o

        // Transform
        switch o.type {
        case .attachable:
            if let parent = o.attachToId, let bone = o.bindBone, let m = viewport.boneWorld(character: parent, bone: bone) {
                let local = Transform(scale: SIMD3(repeating: Float(o.size)), rotation: Euler.xyz(o.eulerRotation),
                                      translation: SIMD3(Float(o.x), Float(o.y), Float(o.z)))
                entity.transform = Transform(matrix: m * local.matrix)
            }
        default:
            entity.position = o.position
            entity.orientation = o.orientation
        }
        switch o.type {
        case .object:
            content.scale = SIMD3(Float(o.width), Float(o.height), Float(o.depth))
        case .image:
            let aspect = imageAspect
            content.scale = SIMD3(Float(o.height) * aspect, Float(o.height), 1)
        case .volume:
            content.scale = SIMD3(Float(o.width), Float(o.height), Float(o.depth) / max(Float(o.depth), 0.001))
        case .character:
            let height = Float(o.height)
            let s = rig.map { height / max($0.originalHeight, 0.01) } ?? 1
            content.scale = SIMD3(repeating: s)
            if let rig, let skinned {
                // Re-posing re-uploads both skeletons: only when the pose itself changed, not
                // on every camera move or edit elsewhere in the scene.
                let poseChanged = rebuild || cachedMatrices.isEmpty
                    || previous?.raw["skeleton"] != o.raw["skeleton"]
                    || previous?.raw["handSkeleton"] != o.raw["handSkeleton"]
                    || previous?.raw["headScale"] != o.raw["headScale"]
                if poseChanged {
                    cachedLocals = rig.localTransforms(skeleton: o.skeleton, hands: o.handSkeleton, headScale: o.headScale)
                    skinned.jointTransforms = cachedLocals
                    for h in hulls { h.jointTransforms = cachedLocals }
                    cachedMatrices = rig.modelMatrices(cachedLocals)
                    updateCollision(o)
                }
                viewport.record(character: o.id, rig: rig, matrices: cachedMatrices, world: entity.transformMatrix(relativeTo: nil) * Transform(scale: content.scale).matrix)
            }
        default:
            break
        }
        let isActiveCamera = o.type == .camera && o.id == activeCamera
        entity.isEnabled = o.visible && !isActiveCamera
        if o.type == .light, let spot = content.children.first(where: { $0 is SpotLight }) as? SpotLight {
            spot.light.intensity = Float(o.intensity) * 40000
            spot.light.innerAngleInDegrees = Float(o.angle * (1 - o.penumbra) * 180 / .pi)
            spot.light.outerAngleInDegrees = Float(o.angle * 180 / .pi)
            spot.light.attenuationRadius = Float(o.distance)
        }
        if o.type == .image { content.isEnabled = true }
        imageHiddenInShot = o.type == .image && !o.visibleToCam
        gizmoHidden = hideGizmos
        gizmo?.isEnabled = !hideGizmos
    }

    private var imageAspect: Float = 1
    private var imageHiddenInShot = false

    private func build(_ o: SGObject, viewport: SGViewport) {
        content.removeFromParent()
        content = Entity()
        entity.addChild(content)
        hulls = []; bodies = []; skinned = nil; rig = nil; gizmo = nil
        cachedLocals = []; cachedMatrices = []
        morphTask?.cancel(); morphTask = nil; pendingMorph = nil
        let assets = SGAssets.shared
        switch o.type {
        case .object, .attachable:
            let model: SGAssets.StaticModel? = o.model == "box" && o.type == .object
                ? assets.box
                : assets.library.modelURL(o.model, type: o.type, projectFolder: viewport.projectFolder).flatMap(assets.staticModel)
            guard let model else { break }
            let holder = Entity()
            if o.model == "box" && o.type == .object { holder.position.y = 0.5 }
            for part in model.parts {
                let body = ModelEntity(mesh: part.mesh, materials: [])
                body.components.set(SGPart(texture: part.texture, color: part.color))
                let hull = ModelEntity(mesh: part.hull, materials: [])
                holder.addChild(body); holder.addChild(hull)
                bodies.append(body); hulls.append(hull)
            }
            content.addChild(holder)
        case .character:
            guard let url = assets.library.modelURL(o.model, type: .character, projectFolder: viewport.projectFolder),
                  let rig = assets.rig(url) else { break }
            guard let meshes = rig.meshes(morphs: o.morphTargets, order: Self.morphOrder(o)) else { break }
            appliedMorphs = o.raw["morphTargets"]
            lastMorphBuild = CACurrentMediaTime()
            let body = ModelEntity(mesh: meshes.body, materials: [])
            let emotion = o.emotionPresetId.flatMap { assets.library.imageURL($0, type: .character, projectFolder: viewport.projectFolder) }
            body.components.set(SGPart(texture: rig.texture(emotion: emotion), color: [1, 1, 1, 1]))
            let hull = ModelEntity(mesh: meshes.hull, materials: [])
            content.addChild(body); content.addChild(hull)
            bodies = [body]; hulls = [hull]
            skinned = body; self.rig = rig
        case .camera:
            let g = SGGizmos.camera()
            content.addChild(g); gizmo = g
        case .light:
            let spot = SpotLight()
            // The desktop's spot is rotated π/2 about X with its target at local +Z: at
            // tilt 0 it shines straight down. RealityKit spots shine along -Z.
            spot.orientation = simd_quatf(angle: -.pi / 2, axis: [1, 0, 0])
            content.addChild(spot)
            let g = SGGizmos.light()
            content.addChild(g); gizmo = g
        case .image:
            let id = o.imageAttachmentIds.first ?? "placeholder"
            let url = assets.library.imageURL(id, type: .image, projectFolder: viewport.projectFolder)
            let tex = url.flatMap { assets.texture($0) }
            imageAspect = tex.map { Float($0.width) / Float(max($0.height, 1)) } ?? 1
            let plane = ModelEntity(mesh: .generatePlane(width: 1, height: 1), materials: [])
            plane.position.y = 0.5
            plane.components.set(SGPart(texture: tex, color: [1, 1, 1, 1]))
            content.addChild(plane)
            bodies = [plane]
        case .volume:
            let ids = o.volumeImageAttachmentIds.isEmpty ? ["rain1"] : o.volumeImageAttachmentIds
            let layers = max(1, o.numberOfLayers)
            for i in 0 ..< layers {
                let url = assets.library.imageURL(ids[i % ids.count], type: .volume, projectFolder: viewport.projectFolder)
                let tex = url.flatMap { assets.texture($0) }
                let plane = ModelEntity(mesh: .generatePlane(width: 1, height: 1), materials: [])
                let offset = (Float(i) - Float(layers - 1) / 2) * Float(o.distanceBetweenLayers)
                plane.position = [0, 0.5, offset]
                plane.components.set(SGPart(texture: tex, color: [1, 1, 1, 1]))
                content.addChild(plane)
                bodies.append(plane)
            }
        case .group:
            break
        }
        updateCollision(o)
    }

    /// Hit testing, so a pick lands exactly where the object shows. A box around what we drew
    /// goes on `content` at once (so it scales and turns with it, and cameras and lights keep
    /// it around their gizmo); then the real surfaces replace it once they're built: each
    /// part's own triangles, or for a character its body as it is posed.
    private func updateCollision(_ o: SGObject) {
        collisionTask?.cancel(); collisionTask = nil
        guard pickable else { return }
        let target = content
        if target.components[CollisionComponent.self] == nil, bodies.allSatisfy({ $0.components[CollisionComponent.self] == nil }) {
            let b = target.visualBounds(relativeTo: target)
            if !b.isEmpty, b.extents.x.isFinite {
                let size = simd_max(b.extents, SIMD3(repeating: 0.01))
                target.components.set(CollisionComponent(shapes: [ShapeResource.generateBox(size: size).offsetBy(translation: b.center)]))
            }
        }
        switch o.type {
        case .character:
            // Re-posing (an IK drag) changes this every frame: the last shape stays until the
            // pose settles for a moment.
            guard let rig, !cachedMatrices.isEmpty else { return }
            let matrices = cachedMatrices, morphs = o.morphTargets, order = Self.morphOrder(o)
            collisionTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled, let mesh = rig.posedMesh(morphs: morphs, order: order, matrices: matrices),
                      let shape = try? await ShapeResource.generateStaticMesh(from: mesh),
                      !Task.isCancelled, let self, self.content === target else { return }
                target.components.set(CollisionComponent(shapes: [shape]))
            }
        case .object, .attachable, .image, .volume:
            let parts = bodies.compactMap { b in b.model.map { (b, $0.mesh) } }
            guard !parts.isEmpty else { return }
            collisionTask = Task { @MainActor [weak self] in
                var shapes: [(ModelEntity, ShapeResource)] = []
                for (body, mesh) in parts {
                    guard let shape = try? await ShapeResource.generateStaticMesh(from: mesh) else { return }
                    shapes.append((body, shape))
                }
                guard !Task.isCancelled, let self, self.content === target else { return }
                for (body, shape) in shapes { body.components.set(CollisionComponent(shapes: [shape])) }
                target.components.remove(CollisionComponent.self)
            }
        default:
            break
        }
    }

    /// Takes the node out of hit testing for good (the off-screen warm-up samples).
    func disablePicking() {
        pickable = false
        collisionTask?.cancel(); collisionTask = nil
        content.components.remove(CollisionComponent.self)
        for b in bodies { b.components.remove(CollisionComponent.self) }
    }

    private static func morphOrder(_ o: SGObject) -> [String] {
        SGAssets.shared.library.characters.first { $0.id == o.model }?.morphTargets ?? ["ectomorphic", "mesomorphic", "endomorphic"]
    }

    /// A new body shape: the first change is rebuilt at once, later ones at most every
    /// `morphInterval`, and the last one always lands.
    private func updateMorphs(_ o: SGObject) {
        pendingMorph = o
        let wait = Self.morphInterval - (CACurrentMediaTime() - lastMorphBuild)
        if wait <= 0 {
            morphTask?.cancel(); morphTask = nil
            applyPendingMorph()
            return
        }
        guard morphTask == nil else { return }
        morphTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled, let self else { return }
            morphTask = nil
            applyPendingMorph()
        }
    }

    /// Lands a waiting body shape now (before a snapshot).
    func flushMorphs() {
        morphTask?.cancel(); morphTask = nil
        applyPendingMorph()
    }

    /// Swaps in meshes for the waiting body shape, keeping the entities, materials and pose.
    private func applyPendingMorph() {
        guard let o = pendingMorph else { return }
        pendingMorph = nil
        guard let rig, let skinned, let hull = hulls.first,
              let meshes = rig.meshes(morphs: o.morphTargets, order: Self.morphOrder(o)) else { return }
        appliedMorphs = o.raw["morphTargets"]
        lastMorphBuild = CACurrentMediaTime()
        skinned.model?.mesh = meshes.body
        hull.model?.mesh = meshes.hull
        if !cachedLocals.isEmpty {
            skinned.jointTransforms = cachedLocals
            hull.jointTransforms = cachedLocals
        }
        updateCollision(o)
    }

    private func style(_ o: SGObject) {
        let tint = o.tintColor
        for body in bodies {
            let part = body.components[SGPart.self] ?? SGPart(texture: nil, color: [1, 1, 1, 1])
            switch o.type {
            case .image:
                body.model?.materials = [SGMaterials.image(texture: part.texture, opacity: o.opacity)]
            case .volume:
                body.model?.materials = [SGMaterials.volume(texture: part.texture, color: o.color, opacity: o.opacity)]
            default:
                body.model?.materials = [SGMaterials.surface(texture: part.texture, color: part.color, tint: tint, shading: shading, grayscale: false)]
            }
        }
        applyOutline()
    }

    /// The outline (and a camera's or light's helper) for the node's state: selected, under
    /// the pointer, or neither. Hidden selection (a shot being rendered) shows neither.
    private func applyOutline() {
        let state: SGMaterials.OutlineState = selectionHidden ? .plain : selected ? .selected : hovered ? .hovered : .plain
        for hull in hulls {
            hull.model?.materials = [SGMaterials.outline(state, scale: outlineScale)]
            hull.isEnabled = shading == .outline || state != .plain
        }
        if let gizmo { SGGizmos.highlight(gizmo, state: state) }
    }

    func setHovered(_ hovered: Bool) {
        guard hovered != self.hovered else { return }
        self.hovered = hovered
        applyOutline()
    }

    private var outlineScale: Float = 1

    func setOutlineScale(_ scale: Float) {
        guard scale != outlineScale else { return }
        outlineScale = scale
        applyOutline()
    }

    func setGizmoHidden(_ hidden: Bool) {
        gizmoHidden = hidden
        gizmo?.isEnabled = !hidden
        if imageHiddenInShot { content.isEnabled = !hidden }
    }

    func setSelectionHidden(_ hidden: Bool) {
        selectionHidden = hidden
        applyOutline()
    }
}

/// The texture/colour a body part was loaded with, kept for restyling.
struct SGPart: Component {
    var texture: TextureResource?
    var color: SIMD4<Float>
}

enum SGMaterials {
    static func surface(texture: TextureResource?, color: SIMD4<Float>, tint: String, shading: SGShading, grayscale: Bool) -> any RealityKit.Material {
        let base = PlatformColor(red: CGFloat(color.x), green: CGFloat(color.y), blue: CGFloat(color.z), alpha: 1)
        switch shading {
        case .flat, .depth:
            var m = UnlitMaterial()
            if let texture, shading == .flat { m.color = .init(tint: base, texture: .init(texture)) }
            else { m.color = .init(tint: shading == .depth ? PlatformColor(white: 0.85, alpha: 1) : base) }
            return m
        case .wireframe:
            var m = UnlitMaterial(color: PlatformColor(white: 0.25, alpha: 1))
            m.triangleFillMode = .lines
            return m
        case .outline:
            var m = PhysicallyBasedMaterial()
            if let texture { m.baseColor = .init(tint: base, texture: .init(texture)) } else { m.baseColor = .init(tint: base) }
            m.roughness = 0.95
            m.metallic = .init(floatLiteral: 0)
            let t = PlatformColor(hex: tint)
            if t != .black { m.emissiveColor = .init(color: t); m.emissiveIntensity = 0.6 }
            return m
        }
    }

    /// An outline, `scale` times the desktop's weight: the live view passes the shot's share
    /// of its height, so outlines measure against the shot frame as the desktop's do.
    enum OutlineState: Hashable { case plain, hovered, selected }

    /// The hover outline: the selection's orange, paler, so it reads as "click to select"
    /// rather than "selected".
    static let hoverColor = PlatformColor(red: 0.98, green: 0.66, blue: 0.52, alpha: 1)

    static func outline(_ state: OutlineState, scale: Float = 1) -> any RealityKit.Material {
        // Three materials per scale, made once (the scale changes only with the layout).
        let key = OutlineKey(state: state, scale: Int((scale * 1000).rounded()))
        if let m = outlines[key] { return m }
        let color: PlatformColor = switch state {
        case .plain: .black
        case .hovered: hoverColor
        case .selected: PlatformColor(Theme.tally)
        }
        let m = makeOutline(color, thickness: outlineThickness * Float(key.scale) / 1000)
        outlines[key] = m
        return m
    }

    /// Outline weight as a share of the shot's clip space: a touch lighter than the desktop's
    /// 0.008 (`outlineMaterial.js`).
    static let outlineThickness: Float = 0.006
    private struct OutlineKey: Hashable { var state: OutlineState; var scale: Int }
    private static var outlines: [OutlineKey: any RealityKit.Material] = [:]

    /// The screen-sized outline (`SGOutline.metal`), or a plain one on the shell as built.
    private static func makeOutline(_ color: PlatformColor, thickness: Float) -> any RealityKit.Material {
        if let library = MTLCreateSystemDefaultDevice()?.makeDefaultLibrary(),
           var m = try? CustomMaterial(surfaceShader: .init(named: "sgOutlineSurface", in: library),
                                       geometryModifier: .init(named: "sgOutlineGeometry", in: library),
                                       lightingModel: .unlit) {
            m.baseColor = .init(tint: color)
            m.custom.value = [thickness, 0, 0, 0]
            m.faceCulling = .front
            return m
        }
        var m = UnlitMaterial(color: color)
        m.faceCulling = .front
        return m
    }

    static func image(texture: TextureResource?, opacity: Double) -> any RealityKit.Material {
        var m = UnlitMaterial()
        if let texture { m.color = .init(tint: .white, texture: .init(texture)) } else { m.color = .init(tint: .lightGray) }
        m.faceCulling = .none
        if opacity < 1 { m.blending = .transparent(opacity: .init(floatLiteral: Float(opacity))) }
        return m
    }

    static func volume(texture: TextureResource?, color: Int, opacity: Double) -> any RealityKit.Material {
        var m = UnlitMaterial()
        m.color = .init(tint: PlatformColor(rgb: color), texture: texture.map { .init($0) })
        m.faceCulling = .none
        m.blending = .transparent(opacity: .init(scale: Float(opacity), texture: texture.map { .init($0) }))
        return m
    }
}

/// Helper models for cameras and lights (hidden when a shot is rendered).
@MainActor
enum SGGizmos {
    static func camera() -> Entity {
        let e = Entity()
        let body = ModelEntity(mesh: .generateBox(width: 0.18, height: 0.14, depth: 0.24, cornerRadius: 0.02), materials: [UnlitMaterial(color: .darkGray)])
        body.position.z = 0.12
        let lens = ModelEntity(mesh: .generateCylinder(height: 0.1, radius: 0.05), materials: [UnlitMaterial(color: .gray)])
        lens.orientation = simd_quatf(angle: .pi / 2, axis: [1, 0, 0])
        lens.position.z = -0.04
        e.addChild(body); e.addChild(lens)
        e.name = "gizmo"
        return e
    }

    static func light() -> Entity {
        let e = Entity()
        let bulb = ModelEntity(mesh: .generateSphere(radius: 0.08), materials: [UnlitMaterial(color: PlatformColor(red: 0.55, green: 0.47, blue: 0.95, alpha: 1))])
        let cone = ModelEntity(mesh: .generateCone(height: 0.16, radius: 0.08), materials: [UnlitMaterial(color: PlatformColor(red: 0.55, green: 0.47, blue: 0.95, alpha: 1))])
        // Cones are built along +Y; flip so the tip shows the beam (down at tilt 0).
        cone.orientation = simd_quatf(angle: .pi, axis: [1, 0, 0])
        cone.position.y = -0.1
        e.addChild(bulb); e.addChild(cone)
        e.name = "gizmo"
        return e
    }

    /// Tints a camera's or light's helper for its state, and puts its own colors back after.
    static func highlight(_ gizmo: Entity, state: SGMaterials.OutlineState) {
        for case let m as ModelEntity in gizmo.children {
            if m.components[OwnLook.self] == nil, let own = m.model?.materials {
                m.components.set(OwnLook(materials: own))
            }
            switch state {
            case .selected: m.model?.materials = [UnlitMaterial(color: PlatformColor(Theme.tally))]
            case .hovered: m.model?.materials = [UnlitMaterial(color: SGMaterials.hoverColor)]
            case .plain: if let own = m.components[OwnLook.self] { m.model?.materials = own.materials }
            }
        }
    }

    /// A helper part's own materials, kept while it is tinted.
    private struct OwnLook: Component { var materials: [any RealityKit.Material] }
}

extension PlatformColor {
    convenience init(rgb: Int) {
        self.init(red: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255, blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }

    convenience init(hex: String) {
        let s = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        self.init(rgb: Int(s, radix: 16) ?? 0)
    }

    var rgbInt: Int {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        #if os(macOS)
        (usingColorSpace(.sRGB) ?? self).getRed(&r, green: &g, blue: &b, alpha: &a)
        #else
        getRed(&r, green: &g, blue: &b, alpha: &a)
        #endif
        return (Int(max(0, min(1, r)) * 255) << 16) | (Int(max(0, min(1, g)) * 255) << 8) | Int(max(0, min(1, b)) * 255)
    }

    var hexString: String { String(format: "#%06x", rgbInt) }
}

#if os(macOS)
extension ARView {
    /// The iPad's render-scale knob. On the Mac the view draws at its layer's scale.
    var contentScaleFactor: CGFloat {
        get { layer?.contentsScale ?? 2 }
        set {
            guard let layer, layer.contentsScale != newValue else { return }
            layer.contentsScale = newValue
        }
    }
}
#endif
