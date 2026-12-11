import Foundation
import CoreGraphics
import Metal
import RealityKit
import simd
import ShotKit
import StoryboardKit

/// Loads the Shot Generator's GLB models into RealityKit and caches them.
@MainActor
final class SGAssets {
    static let shared = SGAssets()

    let library: SGLibrary
    private var documents: [URL: GLBDocument] = [:]
    private var statics: [URL: StaticModel] = [:]
    private var rigs: [URL: CharacterRig] = [:]
    private var textures: [String: TextureResource] = [:]

    init() {
        let root = Bundle.main.url(forResource: "ShotGenerator", withExtension: nil)
            ?? Bundle.main.bundleURL.appending(path: "ShotGenerator")
        library = SGLibrary(root: root)
    }

    func document(_ url: URL) -> GLBDocument? {
        if let d = documents[url] { return d }
        guard let d = try? GLBDocument(url: url) else { return nil }
        documents[url] = d
        return d
    }

    // MARK: textures

    func texture(_ url: URL, repeating: Bool = false) -> TextureResource? {
        let key = url.path + (repeating ? "#r" : "")
        if let t = textures[key] { return t }
        guard let image = ImageDecoding.image(at: url) else { return nil }
        return texture(image, key: key)
    }

    func texture(_ image: CGImage, key: String) -> TextureResource? {
        if let t = textures[key] { return t }
        let t = try? TextureResource(image: image, options: .init(semantic: .color, mipmapsMode: .allocateAndGenerateAll))
        textures[key] = t
        return t
    }

    func texture(data: Data, key: String) -> TextureResource? {
        if let t = textures[key] { return t }
        guard let image = ImageDecoding.image(data: data) else { return nil }
        return texture(image, key: key)
    }

    static let repeatSampler: MaterialParameters.Texture.Sampler = {
        let d = MTLSamplerDescriptor()
        d.sAddressMode = .repeat; d.tAddressMode = .repeat
        d.minFilter = .linear; d.magFilter = .linear; d.mipFilter = .linear
        d.maxAnisotropy = 8
        return MaterialParameters.Texture.Sampler(d)
    }()

    // MARK: static models

    struct StaticPart {
        var mesh: MeshResource
        var hull: MeshResource
        var texture: TextureResource?
        var color: SIMD4<Float>
    }

    struct StaticModel {
        var parts: [StaticPart]
        var bounds: BoundingBox
    }

    func staticModel(_ url: URL) -> StaticModel? {
        if let m = statics[url] { return m }
        guard let doc = document(url) else { return nil }
        let world = doc.worldTransforms()
        var parts: [StaticPart] = []
        var bounds = BoundingBox.empty
        for (i, node) in doc.nodes.enumerated() {
            guard let meshIndex = node.mesh, node.skin == nil, let mesh = doc.meshes[safe: meshIndex] else { continue }
            let m = world[i]
            let normalMatrix = m.upper3x3.inverse.transpose
            for (pi, p) in mesh.primitives.enumerated() where !p.positions.isEmpty {
                let pos = p.positions.map { SIMD3<Float>((m * SIMD4($0, 1)).xyz) }
                let nrm = p.normals.isEmpty ? SGMesh.flatNormals(pos, p.indices) : p.normals.map { simd_normalize(normalMatrix * $0) }
                for v in pos { bounds.formUnion(v) }
                let material = p.material.flatMap { doc.materials[safe: $0] }
                var tex: TextureResource?
                if let img = material?.baseColorImage, let data = doc.images[safe: img], !data.isEmpty {
                    tex = texture(data: data, key: "\(url.path)#img\(img)")
                }
                guard let main = SGMesh.make(name: "\(i)-\(pi)", positions: pos, normals: nrm, uvs: p.uvs, indices: p.indices),
                      let hull = SGMesh.make(name: "\(i)-\(pi)-hull", positions: SGMesh.extrude(pos, nrm, by: SGMesh.hullBase),
                                             normals: SGMesh.smoothNormals(pos, nrm), uvs: [], indices: p.indices)
                else { continue }
                parts.append(StaticPart(mesh: main, hull: hull, texture: tex, color: material?.baseColor ?? [1, 1, 1, 1]))
            }
        }
        guard !parts.isEmpty else { return nil }
        let model = StaticModel(parts: parts, bounds: bounds)
        statics[url] = model
        return model
    }

    /// A unit box sitting on the ground, like the desktop's built-in `box`.
    lazy var box: StaticModel = {
        let mesh = MeshResource.generateBox(size: 1)
        let hull = SGMesh.boxHull() ?? MeshResource.generateBox(size: 1.004)
        return StaticModel(parts: [StaticPart(mesh: mesh, hull: hull, texture: nil, color: [1, 1, 1, 1])],
                           bounds: BoundingBox(min: [-0.5, -0.5, -0.5], max: [0.5, 0.5, 0.5]))
    }()

    // MARK: characters

    func rig(_ url: URL) -> CharacterRig? {
        if let r = rigs[url] { return r }
        guard let doc = document(url), let r = CharacterRig(doc: doc, key: url.path) else { return nil }
        rigs[url] = r
        return r
    }
}

/// Mesh construction helpers.
enum SGMesh {
    static func make(name: String, positions: [SIMD3<Float>], normals: [SIMD3<Float>], uvs: [SIMD2<Float>], indices: [UInt32]) -> MeshResource? {
        var d = MeshDescriptor(name: name)
        d.positions = MeshBuffer(positions)
        if normals.count == positions.count { d.normals = MeshBuffer(normals) }
        if uvs.count == positions.count { d.textureCoordinates = MeshBuffer(uvs.map { SIMD2($0.x, 1 - $0.y) }) }
        d.primitives = .triangles(indices)
        return try? MeshResource.generate(from: [d])
    }

    /// How far the outline shell sits off the surface in the mesh itself. The outline's
    /// visible width comes from `SGOutline.metal`, which pushes the shell out by a fixed share
    /// of the screen as the desktop does; this only keeps the shell clear of the surface (and is
    /// the whole outline if that shader can't load).
    static let hullBase: Float = 0.002

    /// Pushes vertices out along their normals: the back faces of this shell draw the outline.
    static func extrude(_ positions: [SIMD3<Float>], _ normals: [SIMD3<Float>], by amount: Float) -> [SIMD3<Float>] {
        guard normals.count == positions.count else { return positions }
        let smooth = smoothNormals(positions, normals)
        return zip(positions, smooth).map { $0 + $1 * amount }
    }

    /// Normals averaged over coincident vertices, so pushing the shell out along them doesn't
    /// split it open at hard edges.
    static func smoothNormals(_ positions: [SIMD3<Float>], _ normals: [SIMD3<Float>]) -> [SIMD3<Float>] {
        guard normals.count == positions.count else { return normals }
        var shared: [SIMD3<Int32>: SIMD3<Float>] = [:]
        func key(_ p: SIMD3<Float>) -> SIMD3<Int32> { SIMD3(Int32((p.x * 10000).rounded()), Int32((p.y * 10000).rounded()), Int32((p.z * 10000).rounded())) }
        for (p, n) in zip(positions, normals) { shared[key(p), default: .zero] += n }
        return positions.map { p in
            let n = shared[key(p)] ?? .zero
            return simd_length(n) > 0 ? simd_normalize(n) : .zero
        }
    }

    /// A unit box's outline shell: eight shared corners with diagonal normals, so it grows
    /// without opening at its edges.
    static func boxHull() -> MeshResource? {
        let s = 0.5 + hullBase
        let corners: [SIMD3<Float>] = (0 ..< 8).map { i in
            SIMD3(i & 1 == 0 ? -s : s, i & 2 == 0 ? -s : s, i & 4 == 0 ? -s : s)
        }
        let faces: [(SIMD3<Float>, [UInt32])] = [
            ([1, 0, 0], [1, 3, 7, 5]), ([-1, 0, 0], [0, 4, 6, 2]),
            ([0, 1, 0], [2, 6, 7, 3]), ([0, -1, 0], [0, 1, 5, 4]),
            ([0, 0, 1], [4, 5, 7, 6]), ([0, 0, -1], [0, 2, 3, 1]),
        ]
        var indices: [UInt32] = []
        for (n, q) in faces {
            for tri in [[q[0], q[1], q[2]], [q[0], q[2], q[3]]] {
                let a = corners[Int(tri[0])], b = corners[Int(tri[1])], c = corners[Int(tri[2])]
                // Wind each triangle to face out.
                indices += simd_dot(simd_cross(b - a, c - a), n) >= 0 ? tri : [tri[0], tri[2], tri[1]]
            }
        }
        return make(name: "box-hull", positions: corners, normals: corners.map(simd_normalize), uvs: [], indices: indices)
    }

    static func flatNormals(_ positions: [SIMD3<Float>], _ indices: [UInt32]) -> [SIMD3<Float>] {
        var n = [SIMD3<Float>](repeating: .zero, count: positions.count)
        for t in stride(from: 0, to: indices.count - 2, by: 3) {
            let a = Int(indices[t]), b = Int(indices[t + 1]), c = Int(indices[t + 2])
            let f = simd_cross(positions[b] - positions[a], positions[c] - positions[a])
            n[a] += f; n[b] += f; n[c] += f
        }
        return n.map { simd_length($0) > 0 ? simd_normalize($0) : [0, 1, 0] }
    }
}

/// A character model's skeleton and skinned mesh, with CPU forward kinematics for posing,
/// framing and IK.
@MainActor
final class CharacterRig {
    let key: String
    /// Joints in parent-first order.
    let jointNames: [String]
    let parentIndices: [Int]
    let restTransforms: [Transform]
    let inverseBind: [simd_float4x4]
    let jointIndex: [String: Int]

    // LOD0 mesh data (joint indices remapped to `jointNames` order)
    private let positions: [SIMD3<Float>]
    private let normals: [SIMD3<Float>]
    private let uvs: [SIMD2<Float>]
    private let indices: [UInt32]
    private let influences: [MeshJointInfluence]
    private let targets: [(positions: [SIMD3<Float>], normals: [SIMD3<Float>])]
    let targetNames: [String]
    let texture: TextureResource?
    let baseImage: CGImage?
    private var emotionTextures: [String: TextureResource] = [:]
    private var faceUVCache: SIMD2<Float>??
    /// Height of the model in its rest pose (desktop `originalHeight`).
    let originalHeight: Float

    init?(doc: GLBDocument, key: String) {
        guard let meshNode = doc.nodes.firstIndex(where: { $0.skin != nil && $0.mesh != nil }),
              let skinIndex = doc.nodes[meshNode].skin, let meshIndex = doc.nodes[meshNode].mesh,
              let skin = doc.skins[safe: skinIndex], let mesh = doc.meshes[safe: meshIndex],
              let prim = mesh.primitives.first
        else { return nil }
        self.key = key

        // Topologically order the skin's joints (parents first).
        let parents = doc.parents()
        let jointSet = Set(skin.joints)
        var ordered: [Int] = []
        var placed = Set<Int>()
        func place(_ n: Int) {
            guard !placed.contains(n), jointSet.contains(n) else { return }
            if let p = parents[n], jointSet.contains(p) { place(p) }
            placed.insert(n); ordered.append(n)
        }
        skin.joints.forEach(place)
        let nodeToJoint = Dictionary(uniqueKeysWithValues: ordered.enumerated().map { ($1, $0) })
        let skinSlotToJoint = skin.joints.map { nodeToJoint[$0]! }

        let world = doc.worldTransforms()
        // three.js sanitizes node names (`leaf.011` → `leaf011`); the desktop's poses use those.
        jointNames = ordered.map { doc.nodes[$0].name.replacingOccurrences(of: "[\\[\\]\\.:/]", with: "", options: .regularExpression)
            .replacingOccurrences(of: " ", with: "_") }
        parentIndices = ordered.map { n in parents[n].flatMap { nodeToJoint[$0] } ?? -1 }
        restTransforms = ordered.map { n in
            // A root joint carries its non-joint ancestors' transform.
            if let p = parents[n], nodeToJoint[p] == nil {
                return Transform(matrix: world[n])
            }
            return Transform(matrix: doc.nodes[n].localTransform)
        }
        var ibm = [simd_float4x4](repeating: matrix_identity_float4x4, count: ordered.count)
        for (slot, j) in skinSlotToJoint.enumerated() { ibm[j] = skin.inverseBindMatrices[safe: slot] ?? matrix_identity_float4x4 }
        inverseBind = ibm
        jointIndex = Dictionary(uniqueKeysWithValues: jointNames.enumerated().map { ($1, $0) })

        positions = prim.positions
        normals = prim.normals.count == prim.positions.count ? prim.normals : SGMesh.flatNormals(prim.positions, prim.indices)
        uvs = prim.uvs.map { SIMD2($0.x, 1 - $0.y) }
        indices = prim.indices
        var infl: [MeshJointInfluence] = []
        infl.reserveCapacity(prim.positions.count * 4)
        for v in 0 ..< prim.positions.count {
            let j = prim.joints[safe: v] ?? .zero
            var w = prim.weights[safe: v] ?? [1, 0, 0, 0]
            let sum = w.x + w.y + w.z + w.w
            if sum > 0 { w /= sum }
            for k in 0 ..< 4 {
                infl.append(MeshJointInfluence(jointIndex: skinSlotToJoint[safe: Int(j[k])] ?? 0, weight: w[k]))
            }
        }
        influences = infl
        targets = prim.targets
        targetNames = mesh.targetNames
        var tex: TextureResource?
        var base: CGImage?
        if let mi = prim.material, let img = doc.materials[safe: mi]?.baseColorImage, let data = doc.images[safe: img], !data.isEmpty,
           let image = ImageDecoding.image(data: data) {
            base = image
            tex = try? TextureResource(image: image, options: .init(semantic: .color))
        }
        texture = tex
        baseImage = base
        let ys = prim.positions.map(\.y)
        originalHeight = (ys.max() ?? 1) - (ys.min() ?? 0)
    }

    /// Builds the skinned mesh (and its outline shell) for the given body morphs. Like the
    /// desktop, the model's valid morph names map onto its targets by position.
    func meshes(morphs: [String: Double], order: [String]) -> (body: MeshResource, hull: MeshResource)? {
        var pos = positions
        var nrm = normals
        for (ti, t) in targets.enumerated() {
            let name = order[safe: ti] ?? ""
            let w = Float(morphs[name] ?? 0)
            guard w != 0, t.positions.count == pos.count else { continue }
            for i in pos.indices { pos[i] += t.positions[i] * w }
            if t.normals.count == nrm.count { for i in nrm.indices { nrm[i] += t.normals[i] * w } }
        }
        nrm = nrm.map { simd_length($0) > 0 ? simd_normalize($0) : $0 }
        guard let body = makeSkinned(id: "body", positions: pos, normals: nrm, uvs: uvs),
              let hull = makeSkinned(id: "hull", positions: SGMesh.extrude(pos, nrm, by: SGMesh.hullBase),
                                     normals: SGMesh.smoothNormals(pos, nrm), uvs: [])
        else { return nil }
        return (body, hull)
    }

    /// The body as it stands, skinned on the CPU into a plain mesh in model space: what hit
    /// testing measures against, so a pick follows the pose rather than the rest pose.
    func posedMesh(morphs: [String: Double], order: [String], matrices: [simd_float4x4]) -> MeshResource? {
        guard matrices.count == inverseBind.count else { return nil }
        let skin = zip(matrices, inverseBind).map { $0 * $1 }
        var pos = positions
        for (ti, t) in targets.enumerated() {
            let w = Float(morphs[order[safe: ti] ?? ""] ?? 0)
            guard w != 0, t.positions.count == pos.count else { continue }
            for i in pos.indices { pos[i] += t.positions[i] * w }
        }
        for v in pos.indices {
            let p = SIMD4(pos[v], 1)
            var out = SIMD4<Float>.zero
            for k in 0 ..< 4 {
                let inf = influences[v * 4 + k]
                guard inf.weight > 0, inf.jointIndex < skin.count else { continue }
                out += (skin[inf.jointIndex] * p) * inf.weight
            }
            pos[v] = out.w > 0 ? out.xyz / out.w : pos[v]
        }
        return SGMesh.make(name: "pose-pick", positions: pos, normals: [], uvs: [], indices: indices)
    }

    private func makeSkinned(id: String,positions: [SIMD3<Float>], normals: [SIMD3<Float>], uvs: [SIMD2<Float>]) -> MeshResource? {
        guard let skeleton = MeshResource.Skeleton(
            id: "rig",
            jointNames: jointNames,
            inverseBindPoseMatrices: inverseBind,
            restPoseTransforms: restTransforms,
            parentIndices: parentIndices.map { $0 >= 0 ? $0 : nil }
        ) else { return nil }
        var part = MeshResource.Part(id: "\(id)-part", materialIndex: 0)
        part.positions = MeshBuffer(positions)
        part.normals = MeshBuffer(normals)
        if !uvs.isEmpty { part.textureCoordinates = MeshBuffer(uvs) }
        part.triangleIndices = MeshBuffer(indices)
        part.jointInfluences = MeshResource.JointInfluences(influences: MeshBuffer(influences), influencesPerVertex: 4)
        part.skeletonID = "rig"
        var contents = MeshResource.Contents()
        contents.skeletons = MeshSkeletonCollection([skeleton])
        contents.models = MeshModelCollection([MeshResource.Model(id: id, parts: [part])])
        contents.instances = MeshInstanceCollection([MeshResource.Instance(id: "\(id)-instance", model: id)])
        return try? MeshResource.generate(from: contents)
    }

    // MARK: emotions

    /// Where the face is on the texture: like the desktop's FaceMesh, a ray from in front of
    /// the head (between head and eyes) back into the mesh, in the rest pose.
    var faceUV: SIMD2<Float>? {
        if let cached = faceUVCache { return cached }
        let rest = modelMatrices(restTransforms)
        func pos(_ name: String) -> SIMD3<Float>? { jointIndex[name].map { rest[$0].columns.3.xyz } }
        var result: SIMD2<Float>?
        if let head = pos("Head"), let l = pos("LeftEye"), let r = pos("RightEye") {
            let mid = (head + l + r) / 3
            let origin = mid + SIMD3(0, 0, 2)
            let dir = SIMD3<Float>(0, 0, -1)
            var best = Float.infinity
            for t in stride(from: 0, to: indices.count - 2, by: 3) {
                let a = Int(indices[t]), b = Int(indices[t + 1]), c = Int(indices[t + 2])
                guard let hit = Self.intersect(origin, dir, positions[a], positions[b], positions[c]), hit.t < best,
                      uvs.count == positions.count else { continue }
                best = hit.t
                let w = SIMD3(1 - hit.u - hit.v, hit.u, hit.v)
                // `uvs` were flipped for RealityKit; image space wants the glTF (top-left) value.
                let uv = uvs[a] * w.x + uvs[b] * w.y + uvs[c] * w.z
                result = SIMD2(uv.x, 1 - uv.y)
            }
        }
        faceUVCache = .some(result)
        return result
    }

    /// The body texture with an emotion painted over the face (clamped to 512 px, as on desktop).
    func texture(emotion url: URL?) -> TextureResource? {
        guard let url else { return texture }
        if let t = emotionTextures[url.path] { return t }
        guard let base = baseImage, let uv = faceUV, let face = ImageDecoding.image(at: url),
              let ctx = CGContext(data: nil, width: base.width, height: base.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return texture }
        let w = CGFloat(base.width), h = CGFloat(base.height)
        ctx.draw(base, in: CGRect(x: 0, y: 0, width: w, height: h))
        var fw = CGFloat(face.width), fh = CGFloat(face.height)
        if fw > 512 || fh > 512 {
            if fw > fh { fh = 512 * fh / fw; fw = 512 } else { fw = 512 * fw / fh; fh = 512 }
        }
        let cx = CGFloat(uv.x) * w, cy = CGFloat(uv.y) * h
        // CoreGraphics' origin is bottom-left.
        ctx.draw(face, in: CGRect(x: cx - fw / 2, y: h - cy - fh / 2, width: fw, height: fh))
        guard let image = ctx.makeImage(),
              let t = try? TextureResource(image: image, options: .init(semantic: .color)) else { return texture }
        emotionTextures[url.path] = t
        return t
    }

    private static func intersect(_ o: SIMD3<Float>, _ d: SIMD3<Float>, _ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) -> (t: Float, u: Float, v: Float)? {
        let e1 = b - a, e2 = c - a
        let p = simd_cross(d, e2)
        let det = simd_dot(e1, p)
        guard abs(det) > 1e-9 else { return nil }
        let inv = 1 / det
        let s = o - a
        let u = simd_dot(s, p) * inv
        guard u >= 0, u <= 1 else { return nil }
        let q = simd_cross(s, e1)
        let v = simd_dot(d, q) * inv
        guard v >= 0, u + v <= 1 else { return nil }
        let t = simd_dot(e2, q) * inv
        return t > 0 ? (t, u, v) : nil
    }

    /// Model-space joint positions for a pose (for pose thumbnails).
    func jointPositions(skeleton: [String: SIMD3<Double>], hands: [String: SIMD3<Double>] = [:]) -> [SIMD3<Float>] {
        modelMatrices(localTransforms(skeleton: skeleton, hands: hands)).map { $0.columns.3.xyz }
    }

    // MARK: posing

    /// Local joint transforms for a pose: posed bones take the Euler rotation as their whole
    /// local rotation (three.js `bone.rotation.set`); the rest keep their rest pose.
    func localTransforms(skeleton: [String: SIMD3<Double>], hands: [String: SIMD3<Double>] = [:], headScale: Double = 1) -> [Transform] {
        var out = restTransforms
        for (name, e) in skeleton { if let i = jointIndex[name] { out[i].rotation = Euler.xyz(e) } }
        for (name, e) in hands { if let i = jointIndex[name] { out[i].rotation = Euler.xyz(e) } }
        if let h = jointIndex["Head"] { out[h].scale = SIMD3(repeating: Float(headScale)) }
        return out
    }

    /// Model-space joint matrices for the given local transforms.
    func modelMatrices(_ locals: [Transform]) -> [simd_float4x4] {
        var out = [simd_float4x4](repeating: matrix_identity_float4x4, count: locals.count)
        for i in locals.indices {
            let m = locals[i].matrix
            out[i] = parentIndices[i] >= 0 ? out[parentIndices[i]] * m : m
        }
        return out
    }

    /// The local Euler a bone would need to reach a model-space rotation, given its parent.
    func localEuler(forModelRotation q: simd_quatf, joint: Int, matrices: [simd_float4x4]) -> SIMD3<Double> {
        let parent = parentIndices[joint] >= 0 ? simd_quatf(matrices[parentIndices[joint]]) : simd_quatf(angle: 0, axis: [0, 1, 0])
        return Euler.xyz(from: (parent.inverse * q).normalized)
    }
}

extension simd_float4x4 {
    var upper3x3: simd_float3x3 { simd_float3x3(columns.0.xyz, columns.1.xyz, columns.2.xyz) }
}

extension SIMD4 where Scalar == Float {
    var xyz: SIMD3<Float> { SIMD3(x, y, z) }
}

extension BoundingBox {
    static var empty: BoundingBox { BoundingBox(min: SIMD3(repeating: .infinity), max: SIMD3(repeating: -.infinity)) }
    mutating func formUnion(_ p: SIMD3<Float>) { self = BoundingBox(min: simd_min(min, p), max: simd_max(max, p)) }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
