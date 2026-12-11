import SwiftUI
import RealityKit
import simd
import ShotKit
import StoryboardKit

/// The state of an open Shot Generator: the scene being edited for one board, selection,
/// undo, and every edit the UI can make.
@Observable
final class ShotGeneratorModel {
    /// The camera keys being held down (see `handleKey`).
    @ObservationIgnored var heldKeys = SGHeldKeys()
    let session: ProjectSession
    private(set) var boardUID: String
    private(set) var scene: SGScene
    var selection: Set<String> = [] { didSet { if selection != oldValue { selectedBone = nil; render() } } }
    /// Bone picked for fine rotation in the inspector.
    var selectedBone: String?
    /// Joint handles on the selected character.
    var posing = true
    var showPlan = true
    var saving = false
    var toast: String?
    private(set) var dirty = false
    /// Bumped after each render so overlays that project into the view refresh.
    private(set) var frameRevision = 0

    @ObservationIgnored let viewport = SGViewport()
    @ObservationIgnored let library = SGAssets.shared.library
    @ObservationIgnored private var undoStack: [SGScene] = []
    @ObservationIgnored private var redoStack: [SGScene] = []
    @ObservationIgnored private var coalesceKey: String?
    @ObservationIgnored private var coalesceTime = Date.distantPast
    private(set) var canUndo = false
    private(set) var canRedo = false

    var userPoses: [SGPosePreset] = []
    var userHandPoses: [SGPosePreset] = []
    var characterPresets: [SGCharacterPreset] = []

    var aspect: Double { session.aspectRatio }

    init(session: ProjectSession, boardUID: String) {
        self.session = session
        self.boardUID = boardUID
        scene = Self.loadScene(session: session, uid: boardUID)
        viewport.projectFolder = session.store.folderURL
        viewport.onCameraMoved = { [weak self] in self?.frameRevision &+= 1 }
        viewport.onApplied = { [weak self] in self?.frameRevision &+= 1 }
        loadUserPresets()
        render()
    }

    private static func loadScene(session: ProjectSession, uid: String) -> SGScene {
        if let data = session.boards.first(where: { $0.uid == uid })?.shotGeneratorData {
            return SGScene(data: data)
        }
        return SGScene.empty()
    }

    var board: Board? { session.boards.first { $0.uid == boardUID } }

    /// Unsaved edits to other boards' scenes, kept while you look at another board so switching
    /// boards is instant and loses nothing. Saving a board's shot clears its draft.
    private struct Draft {
        var scene: SGScene
        var undo: [SGScene]
        var redo: [SGScene]
    }
    @ObservationIgnored private var drafts: [String: Draft] = [:]
    /// Board UIDs with unsaved edits (the current one included), for the board picker.
    private(set) var unsaved: Set<String> = []
    /// Set while Insert as New Board adds the board: the scene being edited moves to it as is.
    @ObservationIgnored private var inserting = false
    /// The Shot Explorer sheet is up.
    var exploring = false

    /// Shows the scene of the board with `uid` (the current board, which the session follows),
    /// parking unsaved edits to the one shown until now.
    func follow(_ uid: String) {
        guard uid != boardUID else { return }
        if inserting { boardUID = uid; return }
        if dirty { drafts[boardUID] = Draft(scene: scene, undo: undoStack, redo: redoStack) }
        boardUID = uid
        if let draft = drafts.removeValue(forKey: uid) {
            scene = draft.scene
            undoStack = draft.undo; redoStack = draft.redo
            dirty = true
        } else {
            scene = Self.loadScene(session: session, uid: uid)
            undoStack = []; redoStack = []
            dirty = false
        }
        endCoalescing()
        updateUndo()
        selectedBone = nil
        if selection.isEmpty { render() } else { selection = [] }    // clearing it renders
    }

    /// Throws away unsaved edits to this board's scene.
    func revertToSaved() {
        scene = Self.loadScene(session: session, uid: boardUID)
        undoStack = []; redoStack = []
        dirty = false
        endCoalescing()
        updateUndo()
        if selection.isEmpty { render() } else { selection = [] }
    }

    // MARK: rendering

    /// Hands the scene to the viewport, which applies at most one per frame; `frameRevision`
    /// is bumped once it has (see `onApplied`).
    func render() {
        viewport.apply(scene, selection: selection)
    }

    // MARK: edits & undo

    /// Applies an edit. Edits with the same `coalesce` key within a moment share one undo step
    /// (a drag, a slider).
    func edit(_ coalesce: String? = nil, deferRender: Bool = false, _ change: (inout SGScene) -> Void) {
        let now = Date()
        if coalesce == nil || coalesce != coalesceKey || now.timeIntervalSince(coalesceTime) > 0.9 {
            undoStack.append(scene)
            if undoStack.count > 200 { undoStack.removeFirst() }
            redoStack = []
        }
        coalesceKey = coalesce
        coalesceTime = now
        change(&scene)
        dirty = true
        updateUndo()
        if deferRender { renderSoon() } else { render() }
    }

    @ObservationIgnored private var renderPending = false
    /// Renders a frame later, so a toggle's own UI (its symbol transition) commits first and
    /// isn't held up by the viewport's update.
    private func renderSoon() {
        guard !renderPending else { return }
        renderPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { [weak self] in
            guard let self else { return }
            renderPending = false
            render()
        }
    }

    /// Ends a continuous gesture so the next one starts a fresh undo step.
    func endCoalescing() { coalesceKey = nil }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(scene)
        scene = previous
        selection = selection.filter { scene[$0] != nil }
        endCoalescing(); updateUndo(); render()
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(scene)
        scene = next
        selection = selection.filter { scene[$0] != nil }
        endCoalescing(); updateUndo(); render()
    }

    private func updateUndo() {
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
        var marks = Set(drafts.keys)
        if dirty { marks.insert(boardUID) }
        if marks != unsaved { unsaved = marks }
    }

    /// Changes one object.
    func update(_ id: String, coalesce: String? = nil, _ change: (inout SGObject) -> Void) {
        guard scene[id] != nil else { return }
        edit(coalesce.map { "\(id).\($0)" }) { s in
            if var o = s[id] { change(&o); s[id] = o }
        }
    }

    func updateWorld(coalesce: String? = nil, _ change: (inout SGWorld) -> Void) {
        edit(coalesce.map { "world.\($0)" }) { change(&$0.world) }
    }

    // MARK: lookups

    var selected: SGObject? { selection.count == 1 ? selection.first.flatMap { scene[$0] } : nil }
    var activeCamera: SGObject? { scene[scene.activeCamera] }

    func displayName(_ o: SGObject) -> String {
        if let n = o.name, !n.isEmpty { return n }
        if let n = o.displayName, !n.isEmpty { return n }
        let same = scene.all.filter { $0.type == o.type }
        let n = (same.firstIndex { $0.id == o.id } ?? 0) + 1
        switch o.type {
        case .object:
            let model = library.objects.first { $0.id == o.model }?.name ?? (SGLibrary.isCustom(o.model) ? URL(fileURLWithPath: o.model).deletingPathExtension().lastPathComponent : "Object")
            return model == "Box" ? "Box \(n)" : model
        case .character:
            let model = library.characters.first { $0.id == o.model }?.name ?? "Character"
            return "\(model) \(n)"
        case .attachable: return library.attachables.first { $0.id == o.model }?.name ?? "Attachable"
        default: return "\(o.type.rawValue.capitalized) \(n)"
        }
    }

    static func icon(_ type: SGObjectType) -> String {
        switch type {
        case .camera: "video"
        case .character: "figure.stand"
        case .object: "cube"
        case .light: "lightbulb"
        case .image: "photo"
        case .volume: "cloud.rain"
        case .group: "square.stack.3d.up"
        case .attachable: "eyeglasses"
        }
    }

    // MARK: placement

    /// A spot on the ground in front of the active camera, for new objects.
    func spawnPoint(distance: Double = 3) -> (x: Double, y: Double, yaw: Double) {
        guard let cam = activeCamera else { return (0, 0, 0) }
        let yaw = cam.yaw
        // Desktop cameras look down -Z; in desktop coordinates forward is (-sin, -cos).
        let x = cam.x - sin(yaw) * distance
        let y = cam.y - cos(yaw) * distance
        return (x, y, yaw)
    }

    // MARK: adding

    func addObject(model: String = "box") {
        let p = spawnPoint()
        let info = library.objects.first { $0.id == model }
        var o = SGScene.makeObject(model: model, x: p.x, y: p.y, yaw: p.yaw)
        if let info, model != "box" { o.height = 1; o.width = 1; o.depth = 1; _ = info }
        insert(o)
    }

    func addCharacter(model: String = "adult-male") {
        let p = spawnPoint()
        let info = library.characters.first { $0.id == model }
        let pose = library.defaultPose
        let o = SGScene.makeCharacter(model: model, height: info?.height ?? 1.8, x: p.x, y: p.y, yaw: p.yaw,
                                      skeleton: pose?.skeleton ?? [:], posePresetId: pose?.id)
        insert(o)
    }

    func addCharacter(preset: SGCharacterPreset) {
        let p = spawnPoint()
        var o = SGScene.makeCharacter(model: preset.model, height: preset.height, x: p.x, y: p.y, yaw: p.yaw,
                                      skeleton: library.defaultPose?.skeleton ?? [:], posePresetId: library.defaultPose?.id)
        o.headScale = preset.headScale
        o.tintColor = preset.tintColor
        o.morphTargets = preset.morphTargets
        o.characterPresetId = preset.id
        insert(o)
    }

    func addLight() {
        let p = spawnPoint(distance: 2)
        insert(SGScene.makeLight(x: p.x, y: p.y, yaw: p.yaw))
    }

    func addVolume() {
        let p = spawnPoint(distance: 6)
        insert(SGScene.makeVolume(x: p.x, y: p.y, yaw: p.yaw))
    }

    func addImage(path: String = "placeholder") {
        let p = spawnPoint(distance: 2.5)
        insert(SGScene.makeImage(path: path, x: p.x, y: p.y, yaw: p.yaw))
    }

    func addCamera() {
        guard let cam = activeCamera else { return }
        var o = SGScene.makeCamera(x: cam.x, y: cam.y, z: cam.z, yaw: cam.yaw, fov: cam.fov)
        o.tilt = cam.tilt; o.roll = cam.roll
        edit { s in
            s[o.id] = o
            s.activeCamera = o.id
        }
        selection = []
    }

    func addAttachable(_ model: SGModelInfo, to character: String) {
        let o = SGScene.makeAttachable(model: model.id, to: character, bone: model.bindBone ?? "Head",
                                       offset: model.offset, rotation: model.rotation)
        insert(o)
    }

    private func insert(_ o: SGObject) {
        edit { $0[o.id] = o }
        selection = [o.id]
    }

    /// Copies a file into the project folder (`models/...`), returning its project-relative path.
    func copyIntoProject(_ url: URL, folder sub: String) -> String? {
        let dir = session.store.folderURL.appending(path: sub)
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let dest = dir.appending(path: url.lastPathComponent)
            if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
            try FileManager.default.copyItem(at: url, to: dest)
            return "\(sub)/\(url.lastPathComponent)"
        } catch {
            toast = "Couldn’t import \(url.lastPathComponent)"
            return nil
        }
    }

    func importCharacterModel(from url: URL, replacing id: String) {
        guard let rel = copyIntoProject(url, folder: "models/characters") else { return }
        update(id) { $0.model = rel }
    }

    func importEnvironment(from url: URL) {
        guard let rel = copyIntoProject(url, folder: "models/environments") else { return }
        updateWorld { w in
            w.environmentFile = rel
            w.environmentVisible = true
        }
    }

    /// Copies a picked image into the project and adds an image plane.
    func importImage(_ image: CGImage) {
        let folder = session.store.folderURL
        let dir = folder.appending(path: "models/images")
        let name = "\(UUID().uuidString.prefix(8)).png"
        guard let png = ImageDecoding.pngData(image) else { return }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try png.write(to: dir.appending(path: name))
            if let id = selected?.id, selected?.type == .image {
                update(id) { $0.imageAttachmentIds = ["models/images/\(name)"] }
            } else {
                addImage(path: "models/images/\(name)")
            }
        } catch {
            toast = "Couldn’t add the image"
        }
    }

    // MARK: selection operations

    func deleteSelection() {
        let ids = selection.filter { scene[$0]?.type != .camera || scene.cameras.count > 1 }
        guard !ids.isEmpty else { return }
        edit { s in
            for id in ids {
                // Attachables go with their character; group members are freed.
                for a in s.all where a.attachToId == id { s[a.id] = nil }
                if let g = s[id], g.type == .group {
                    for c in g.children { s[c]?.group = nil }
                }
                if let gid = s[id]?.group, var g = s[gid] { g.children = g.children.filter { $0 != id }; s[gid] = g }
                s[id] = nil
            }
            if s[s.activeCamera] == nil { s.activeCamera = s.cameras.first?.id ?? "" }
        }
        selection = []
    }

    func duplicateSelection() {
        var created: [String] = []
        edit { s in
            for id in selection {
                guard var o = s[id], o.type != .attachable else { continue }
                o.raw["id"] = .string(SGScene.newID())
                o.raw["name"] = nil
                o.x += 0.5; o.y += 0.5
                s[o.id] = o
                created.append(o.id)
                for a in s.all where a.attachToId == id {
                    var copy = a
                    copy.raw["id"] = .string(SGScene.newID())
                    copy.attachToId = o.id
                    s[copy.id] = copy
                }
            }
        }
        if !created.isEmpty { selection = Set(created) }
    }

    func group() {
        let ids = selection.filter { scene[$0].map { $0.type != .camera && $0.type != .attachable && $0.type != .group } ?? false }
        guard ids.count > 1 else { return }
        let gid = SGScene.newID()
        edit { s in
            let members = s.all.filter { ids.contains($0.id) }
            let cx = members.map(\.x).reduce(0, +) / Double(members.count)
            let cy = members.map(\.y).reduce(0, +) / Double(members.count)
            var g = SGObject(raw: JSONObject([("id", .string(gid)), ("type", .string("group")),
                                               ("x", .number(cx)), ("y", .number(cy)), ("z", .number(0)),
                                               ("rotation", .number(0)), ("visible", .bool(true))]))
            g.children = members.map(\.id)
            s[gid] = g
            for m in members { s[m.id]?.group = gid }
        }
        selection = [gid]
    }

    func ungroup() {
        guard let g = selected, g.type == .group else { return }
        edit { s in
            for c in g.children { s[c]?.group = nil }
            s[g.id] = nil
        }
        selection = Set(g.children)
    }

    /// Moves every selected object (and group members) by a ground-plane delta.
    func move(_ ids: Set<String>, by delta: SIMD2<Double>, coalesce: String = "move") {
        edit(coalesce) { s in
            var moved = Set<String>()
            func shift(_ id: String) {
                guard !moved.contains(id), var o = s[id], !o.locked, o.type != .attachable else { return }
                moved.insert(id)
                o.x += delta.x; o.y += delta.y
                s[id] = o
                if o.type == .group { o.children.forEach(shift) }
            }
            ids.forEach(shift)
        }
    }

    func rotate(_ ids: Set<String>, by angle: Double) {
        edit("rotate") { s in
            for id in ids {
                guard var o = s[id], !o.locked else { continue }
                o.yaw += angle
                s[id] = o
            }
        }
    }

    /// Moves one object along a world axis by `delta` metres in Y-up world space (the gizmo's
    /// arrows). Height never goes below the floor.
    func translate(_ id: String, by delta: SIMD3<Float>) {
        update(id, coalesce: "gizmo.move") { o in
            o.x += Double(delta.x)
            o.y += Double(delta.z)
            o.z = max(o.type == .character || o.type == .object ? -10 : 0, o.z + Double(delta.y))
        }
    }

    /// Turns one object about a world axis through its origin by `angle`, starting from
    /// `start` (the object when the turn began, so a drag never drifts), storing the result in
    /// the object's own convention.
    func turn(_ id: String, from start: SGObject, worldAxis: SIMD3<Float>, angle: Float) {
        let q = (simd_quatf(angle: angle, axis: simd_normalize(worldAxis)) * start.orientation).normalized
        update(id, coalesce: "gizmo.turn") { o in
            switch o.type {
            case .camera, .light:
                let e = Euler.yxz(from: q)
                o.yaw = e.yaw; o.tilt = e.tilt; o.roll = e.roll
            case .character, .volume:
                // These only turn about the vertical.
                o.yaw = start.yaw + Double(angle) * (worldAxis.y < 0 ? -1 : 1)
            default:
                o.eulerRotation = Euler.xyz(from: q)
            }
        }
    }

    func toggleVisible(_ id: String) { toggle(id) { $0.visible.toggle() } }
    func toggleLocked(_ id: String) { toggle(id) { $0.locked.toggle() } }

    private func toggle(_ id: String, _ change: (inout SGObject) -> Void) {
        guard scene[id] != nil else { return }
        edit(deferRender: true) { s in
            if var o = s[id] { change(&o); s[id] = o }
        }
    }

    func setActiveCamera(_ id: String) {
        guard scene[id]?.type == .camera else { return }
        edit { $0.activeCamera = id }
    }

    // MARK: camera

    func updateCamera(coalesce: String?, _ change: (inout SGObject) -> Void) {
        update(scene.activeCamera, coalesce: coalesce, change)
    }

    /// Looks around (pan/tilt) by screen-space deltas, in radians.
    func look(dYaw: Double, dTilt: Double) {
        updateCamera(coalesce: "look") { c in
            c.yaw += dYaw
            c.tilt = max(-.pi / 2 + 0.01, min(.pi / 2 - 0.01, c.tilt + dTilt))
        }
    }

    /// Moves the camera in its own frame: right, up and forward (metres).
    func moveCamera(right: Double, up: Double, forward: Double, coalesce: String = "truck") {
        updateCamera(coalesce: coalesce) { c in
            let yaw = c.yaw
            // Forward follows the view on the ground plane (like the desktop's WASD).
            c.x += cos(yaw) * right - sin(yaw) * forward
            c.y += -sin(yaw) * right - cos(yaw) * forward
            c.z = max(0.05, c.z + up)
        }
    }

    /// Orbits the camera around a point on the ground plane.
    func orbit(around center: SIMD3<Float>, dYaw: Double) {
        updateCamera(coalesce: "orbit") { c in
            let p = SIMD2(c.x - Double(center.x), c.y - Double(center.z))
            let cs = cos(-dYaw), sn = sin(-dYaw)
            let r = SIMD2(p.x * cs - p.y * sn, p.x * sn + p.y * cs)
            c.x = Double(center.x) + r.x
            c.y = Double(center.z) + r.y
            c.yaw += dYaw
        }
    }

    var focalLength: Double {
        get { SGLens.focalLength(forFov: activeCamera?.fov ?? 22.25, aspect: aspect) }
        set {
            let fov = SGLens.fov(forFocalLength: max(4, min(1200, newValue)), aspect: aspect)
            updateCamera(coalesce: "lens") { $0.fov = fov }
        }
    }

    /// Frames a character (the selected one, else the one the camera sees best) like the
    /// desktop's shot size / angle buttons.
    func frame(size: SGShotSize?, angle: SGShotAngle?) {
        guard let cam = activeCamera else { return }
        let characters = scene.characters.filter(\.visible)
        guard !characters.isEmpty else { toast = "Add a character to frame a shot"; return }
        let target = selected.flatMap { $0.type == .character ? $0 : nil } ?? closestCharacter(characters, camera: cam)
        guard let shot = SGFraming.shot(camera: cam, character: target, all: characters, size: size, angle: angle, viewport: viewport) else { return }
        updateCamera(coalesce: nil) { c in
            c.position = shot.position
            let r = Euler.yxz(from: shot.orientation)
            c.yaw = r.yaw; c.tilt = r.tilt; c.roll = r.roll
        }
    }

    private func closestCharacter(_ characters: [SGObject], camera: SGObject) -> SGObject {
        let forward = camera.orientation.act(SIMD3<Float>(0, 0, -1))
        let visible = characters.filter { c in
            let d = c.position - camera.position
            return simd_dot(simd_normalize(d), forward) > cos(Float(camera.fov) * .pi / 180)
        }
        let pool = visible.isEmpty ? characters : visible
        return pool.min { simd_distance($0.position, camera.position) < simd_distance($1.position, camera.position) } ?? characters[0]
    }

    // MARK: characters & posing

    func applyPose(_ pose: SGPosePreset, to id: String) {
        update(id) { c in
            c.skeleton = pose.skeleton
            c.posePresetId = pose.id
        }
    }

    enum HandSide: String, CaseIterable, Identifiable { case both = "Both", left = "Left", right = "Right"; var id: String { rawValue } }

    /// Hand presets are stored for the right hand; the left hand gets a mirrored copy.
    func applyHandPose(_ pose: SGPosePreset, side: HandSide, to id: String) {
        update(id) { c in
            var hands = c.handSkeleton
            for (bone, r) in pose.skeleton {
                let isRight = bone.hasPrefix("Right")
                let base = isRight ? String(bone.dropFirst(5)) : bone.hasPrefix("Left") ? String(bone.dropFirst(4)) : bone
                if side != .left { hands["Right" + base] = isRight ? r : SIMD3(r.x, -r.y, -r.z) }
                if side != .right { hands["Left" + base] = isRight ? SIMD3(r.x, -r.y, -r.z) : r }
            }
            c.handSkeleton = hands
            c.handPosePresetId = pose.id
        }
    }

    func setBone(_ bone: String, of id: String, rotation: SIMD3<Double>, coalesce: String = "bone") {
        update(id, coalesce: coalesce) { c in
            var sk = c.skeleton
            sk[bone] = rotation
            c.skeleton = sk
            c.posePresetId = nil
        }
    }

    /// The current local rotation of a bone (the pose's, else its rest rotation).
    func boneRotation(_ bone: String, of character: SGObject) -> SIMD3<Double> {
        if let r = character.skeleton[bone] ?? character.handSkeleton[bone] { return r }
        guard let rig = rig(for: character), let i = rig.jointIndex[bone] else { return .zero }
        return Euler.xyz(from: rig.restTransforms[i].rotation)
    }

    func rig(for character: SGObject) -> CharacterRig? {
        library.modelURL(character.model, type: .character, projectFolder: session.store.folderURL).flatMap { SGAssets.shared.rig($0) }
    }

    /// Drags a joint toward a world-space target with CCD inverse kinematics.
    func dragJoint(_ handle: SGPoseHandle, of id: String, to target: SIMD3<Float>) {
        guard let c = scene[id], let rig = rig(for: c), let end = rig.jointIndex[handle.bone] else { return }
        let chain = handle.chain.compactMap { rig.jointIndex[$0] }
        guard !chain.isEmpty, let joints = viewport.characterJoints[id] else { return }
        let world = joints.world
        let inverseWorld = world.inverse
        let localTarget = (inverseWorld * SIMD4(target, 1)).xyz

        var skeleton = c.skeleton
        var locals = rig.localTransforms(skeleton: skeleton, hands: c.handSkeleton, headScale: c.headScale)
        for _ in 0 ..< 8 {
            for j in chain {
                let m = rig.modelMatrices(locals)
                let jointPos = m[j].columns.3.xyz
                let endPos = m[end].columns.3.xyz
                let toEnd = endPos - jointPos, toTarget = localTarget - jointPos
                guard simd_length(toEnd) > 1e-5, simd_length(toTarget) > 1e-5 else { continue }
                let delta = simd_quatf(from: simd_normalize(toEnd), to: simd_normalize(toTarget))
                let current = simd_quatf(m[j])
                let next = (delta * current).normalized
                let e = rig.localEuler(forModelRotation: next, joint: j, matrices: m)
                locals[j].rotation = Euler.xyz(e)
                skeleton[rig.jointNames[j]] = e
            }
        }
        update(id, coalesce: "ik") { o in
            o.skeleton = skeleton
            o.posePresetId = nil
        }
    }

    /// Turns a bone about a world-space axis through its joint by `angle` radians, starting
    /// from `start`, its local rotation when the turn began (so a drag never drifts).
    func turnBone(_ bone: String, of id: String, from start: SIMD3<Double>, worldAxis: SIMD3<Float>, angle: Float) {
        guard let c = scene[id], let rig = rig(for: c), let j = rig.jointIndex[bone],
              let world = viewport.characterJoints[id]?.world else { return }
        // Finger bones live in the hand skeleton, which overrides the body's.
        let isHand = c.handSkeleton[bone] != nil
        var skeleton = c.skeleton, hands = c.handSkeleton
        if isHand { hands[bone] = start } else { skeleton[bone] = start }
        let m = rig.modelMatrices(rig.localTransforms(skeleton: skeleton, hands: hands, headScale: c.headScale))
        let modelAxis = (world.inverse * SIMD4(worldAxis, 0)).xyz
        guard simd_length(modelAxis) > 1e-6 else { return }
        let u = m[j].upper3x3
        let current = simd_quatf(simd_float3x3(simd_normalize(u.columns.0), simd_normalize(u.columns.1), simd_normalize(u.columns.2)))
        let next = (simd_quatf(angle: angle, axis: simd_normalize(modelAxis)) * current).normalized
        let e = rig.localEuler(forModelRotation: next, joint: j, matrices: m)
        if isHand {
            update(id, coalesce: "turn.\(bone)") { o in
                var h = o.handSkeleton
                h[bone] = e
                o.handSkeleton = h
                o.handPosePresetId = nil
            }
        } else {
            setBone(bone, of: id, rotation: e, coalesce: "turn.\(bone)")
        }
    }

    /// Model-space joint position in world space.
    func jointWorld(_ bone: String, of id: String) -> SIMD3<Float>? {
        viewport.boneWorld(character: id, bone: bone)?.columns.3.xyz
    }

    // MARK: presets

    private static var presetsURL: URL {
        let dir = URL.applicationSupportDirectory.appending(path: "ShotGenerator")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "presets.json")
    }

    private struct StoredPresets: Codable {
        struct Pose: Codable { var id: String; var name: String; var skeleton: [String: [Double]] }
        var poses: [Pose] = []
        var handPoses: [Pose] = []
        var characters: [SGCharacterPreset] = []
    }

    private func loadUserPresets() {
        guard let data = try? Data(contentsOf: Self.presetsURL),
              let stored = try? JSONDecoder().decode(StoredPresets.self, from: data) else { return }
        func map(_ p: StoredPresets.Pose) -> SGPosePreset {
            SGPosePreset(id: p.id, name: p.name, priority: 1000,
                         skeleton: p.skeleton.mapValues { SIMD3($0[safe: 0] ?? 0, $0[safe: 1] ?? 0, $0[safe: 2] ?? 0) }, isUser: true)
        }
        userPoses = stored.poses.map(map)
        userHandPoses = stored.handPoses.map(map)
        characterPresets = stored.characters
    }

    private func persistPresets() {
        func map(_ p: SGPosePreset) -> StoredPresets.Pose {
            .init(id: p.id, name: p.name, skeleton: p.skeleton.mapValues { [$0.x, $0.y, $0.z] })
        }
        let stored = StoredPresets(poses: userPoses.map(map), handPoses: userHandPoses.map(map), characters: characterPresets)
        if let data = try? JSONEncoder().encode(stored) { try? data.write(to: Self.presetsURL, options: .atomic) }
    }

    func savePose(of id: String, name: String) {
        guard let c = scene[id] else { return }
        let p = SGPosePreset(id: SGScene.newID(), name: name, priority: 1000, skeleton: c.skeleton, isUser: true)
        userPoses.insert(p, at: 0)
        persistPresets()
        update(id) { $0.posePresetId = p.id }
    }

    func saveHandPose(of id: String, name: String) {
        guard let c = scene[id], !c.handSkeleton.isEmpty else { return }
        let p = SGPosePreset(id: SGScene.newID(), name: name, priority: 1000, skeleton: c.handSkeleton, isUser: true)
        userHandPoses.insert(p, at: 0)
        persistPresets()
    }

    func deleteUserPose(_ p: SGPosePreset) {
        userPoses.removeAll { $0.id == p.id }
        userHandPoses.removeAll { $0.id == p.id }
        persistPresets()
    }

    func saveCharacterPreset(of id: String, name: String) {
        guard let c = scene[id] else { return }
        let p = SGCharacterPreset(id: SGScene.newID(), name: name, model: c.model, height: c.height,
                                  headScale: c.headScale, tintColor: c.tintColor, morphTargets: c.morphTargets)
        characterPresets.insert(p, at: 0)
        persistPresets()
        update(id) { $0.characterPresetId = p.id }
    }

    func applyCharacterPreset(_ p: SGCharacterPreset, to id: String) {
        update(id) { c in
            c.model = p.model; c.height = p.height; c.headScale = p.headScale
            c.tintColor = p.tintColor; c.morphTargets = p.morphTargets; c.characterPresetId = p.id
        }
    }

    func deleteCharacterPreset(_ p: SGCharacterPreset) {
        characterPresets.removeAll { $0.id == p.id }
        persistPresets()
    }

    // MARK: saving

    /// Renders the shot through the active camera, plus the top-down plot.
    func renderShot() async -> (image: CGImage, plot: CGImage?)? {
        let previous = selection
        selection = []
        defer { selection = previous }
        guard let image = await viewport.snapshot()?.cgImage else { return nil }
        let plot = SGPlanRenderer.image(scene: scene, model: self, size: 900)
        return (image, plot)
    }

    func saveToBoard() async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        guard let shot = await renderShot() else { toast = "Couldn’t render the shot"; return }
        if await session.saveShot(data: scene.data, image: shot.image, plot: shot.plot, toBoard: boardUID) {
            dirty = false
            updateUndo()
            toast = "Saved to Board \(board?.number ?? 0)"
        } else {
            toast = "Couldn’t save the shot"
        }
    }

    func insertAsNewBoard() async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        guard let shot = await renderShot() else { toast = "Couldn’t render the shot"; return }
        // The new board becomes the current one: the scene goes with it rather than being
        // swapped for the new board's empty stage.
        inserting = true
        let inserted = await session.insertShot(data: scene.data, image: shot.image, plot: shot.plot)
        inserting = false
        if let uid = inserted {
            boardUID = uid
            dirty = false
            updateUndo()
            toast = "Inserted Board \(board?.number ?? 0)"
        } else {
            toast = "Couldn’t insert the shot"
        }
    }

    // MARK: shot explorer

    struct ExploredShot: Identifiable {
        let id = UUID()
        var camera: SGObject
        var image: PlatformImage
        var label: String
    }

    /// Renders a set of varied framings around the character the camera is looking at.
    func exploreShots(count: Int = 12) async -> [ExploredShot] {
        guard let original = activeCamera else { return [] }
        let characters = scene.characters.filter(\.visible)
        guard !characters.isEmpty else { toast = "Add a character to explore shots"; return [] }
        let target = selected.flatMap { $0.type == .character ? $0 : nil } ?? closestCharacter(characters, camera: original)
        let sizes: [SGShotSize] = [.extremeCloseUp, .closeUp, .mediumCloseUp, .bust, .medium, .mediumLong, .long, .extremeLong, .otsLeft, .otsRight]
        var results: [ExploredShot] = []
        let savedSelection = selection
        selection = []
        defer { selection = savedSelection }
        var rng = SystemRandomNumberGenerator()
        for i in 0 ..< count {
            let size = sizes[i % sizes.count]
            let angle = SGShotAngle.allCases.randomElement(using: &rng) ?? .eye
            var cam = original
            // Walk around the character a little, and vary the lens.
            let around = Double.random(in: -1.1 ... 1.1, using: &rng)
            let lenses: [Double] = [22, 28, 35, 50, 85]
            let lens = lenses.randomElement(using: &rng) ?? 35
            cam.fov = SGLens.fov(forFocalLength: lens, aspect: aspect)
            let offset = SIMD2(cam.x - target.x, cam.y - target.y)
            let cs = cos(around), sn = sin(around)
            cam.x = target.x + offset.x * cs - offset.y * sn
            cam.y = target.y + offset.x * sn + offset.y * cs
            cam.yaw += around
            guard let shot = SGFraming.shot(camera: cam, character: target, all: characters, size: size, angle: angle, viewport: viewport) else { continue }
            cam.position = shot.position
            let r = Euler.yxz(from: shot.orientation)
            cam.yaw = r.yaw; cam.tilt = r.tilt
            cam.roll = Double.random(in: -0.08 ... 0.08, using: &rng) * (i % 3 == 0 ? 1 : 0)
            var preview = scene
            preview[cam.id] = cam
            viewport.apply(preview, selection: [])
            if let image = await viewport.snapshot() {
                results.append(ExploredShot(camera: cam, image: image, label: "\(size.abbreviation) · \(angle.title) · \(Int(lens))mm"))
            }
        }
        render()
        return results
    }

    func adopt(_ shot: ExploredShot) {
        updateCamera(coalesce: nil) { c in
            c.position = shot.camera.position
            c.yaw = shot.camera.yaw; c.tilt = shot.camera.tilt; c.roll = shot.camera.roll; c.fov = shot.camera.fov
        }
    }
}

/// A draggable joint on a posed character and the bones IK may turn to reach it.
struct SGPoseHandle: Hashable, Identifiable {
    var bone: String
    var chain: [String]
    var id: String { bone }

    static let all: [SGPoseHandle] = [
        .init(bone: "Head", chain: ["Neck", "Spine2"]),
        .init(bone: "Spine2", chain: ["Spine1", "Spine"]),
        .init(bone: "LeftHand", chain: ["LeftForeArm", "LeftArm"]),
        .init(bone: "RightHand", chain: ["RightForeArm", "RightArm"]),
        .init(bone: "LeftForeArm", chain: ["LeftArm"]),
        .init(bone: "RightForeArm", chain: ["RightArm"]),
        .init(bone: "LeftFoot", chain: ["LeftLeg", "LeftUpLeg"]),
        .init(bone: "RightFoot", chain: ["RightLeg", "RightUpLeg"]),
        .init(bone: "LeftLeg", chain: ["LeftUpLeg"]),
        .init(bone: "RightLeg", chain: ["RightUpLeg"]),
    ]
}

/// The desktop's shot-size framing (cameraUtils.js `setShot`).
@MainActor
enum SGFraming {
    static func shot(camera: SGObject, character: SGObject, all: [SGObject], size: SGShotSize?, angle: SGShotAngle?,
                     viewport: SGViewport) -> (position: SIMD3<Float>, orientation: simd_quatf)? {
        guard let joints = viewport.characterJoints[character.id] else { return nil }
        let rig = joints.rig
        let camPos = camera.position
        var direction = -camera.orientation.act(SIMD3<Float>(0, 0, -1))   // toward the camera

        func boneBox(_ names: [String]) -> (min: SIMD3<Float>, max: SIMD3<Float>) {
            var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
            for name in names {
                guard let i = rig.jointIndex[name] else { continue }
                let start = (joints.world * joints.matrices[i]).columns.3.xyz
                // The desktop adds the bone's local offset (unscaled) as its "end".
                let end = start + rig.restTransforms[i].translation
                lo = simd_min(lo, simd_min(start, end)); hi = simd_max(hi, simd_max(start, end))
            }
            return (lo, hi)
        }

        let fov = Float(camera.fov) * .pi / 180
        var box: (min: SIMD3<Float>, max: SIMD3<Float>)
        if let size {
            box = boneBox(size.bones)
            if let r = size.yReduction {
                box.min.y += r.bottom; box.max.y -= r.top
            } else if let rel = size.relativeToScreen {
                let h = (box.max.y - box.min.y) / rel
                let extra = (h - (box.max.y - box.min.y)) / 2
                box.min.y -= extra; box.max.y += extra
            }
            if size == .establishing {
                for c in all {
                    let h = Float(c.height)
                    box.min = simd_min(box.min, c.position - SIMD3(0.5, 0, 0.5))
                    box.max = simd_max(box.max, c.position + SIMD3(0.5, h, 0.5))
                }
            }
        } else {
            box = boneBox(["leaf"])
        }
        guard box.min.x.isFinite else { return nil }

        var position: SIMD3<Float>
        var target: SIMD3<Float>
        if let size {
            if size.backSide { direction = -direction }
            let center = (box.min + box.max) / 2
            let radius = simd_length(box.max - box.min) / 2
            let distance = radius / tan(fov / 2)
            position = center + simd_normalize(direction) * distance
            target = center
            if size.pan != 0 {
                let panVector = simd_normalize(simd_cross(direction, SIMD3<Float>(0, 1, 0))) * size.pan
                position += panVector
                target -= simd_normalize(direction) * abs(size.pan)
            }
        } else {
            position = camPos
            target = (box.min + box.max) / 2
        }

        var dir = simd_normalize(target - position)
        if let angle {
            let distance = simd_distance(position, target)
            dir.y = 0
            dir = simd_length(dir) > 0 ? simd_normalize(dir) : SIMD3(0, 0, -1)
            let axis = simd_normalize(simd_cross(SIMD3<Float>(0, 1, 0), dir))
            dir = simd_quatf(angle: -angle.radians, axis: axis).act(dir)
            position = target - dir * distance
        }
        if position.y < 0.05 {
            position.y = 0.05
        }
        let orientation = lookRotation(from: position, to: target)
        return (position, orientation)
    }

    /// A camera rotation looking from `eye` at `target` with +Y up (three.js `lookAt`).
    static func lookRotation(from eye: SIMD3<Float>, to target: SIMD3<Float>) -> simd_quatf {
        let back = simd_normalize(eye - target)
        var right = simd_cross(SIMD3<Float>(0, 1, 0), back)
        if simd_length(right) < 1e-4 { right = [1, 0, 0] }
        right = simd_normalize(right)
        let up = simd_cross(back, right)
        return simd_quatf(simd_float3x3(right, up, back)).normalized
    }
}
