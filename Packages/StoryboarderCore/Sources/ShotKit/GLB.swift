import Foundation
import simd
import StoryboardKit

/// A minimal binary glTF 2.0 reader: just what the Shot Generator's assets use
/// (triangle meshes, one skin per character, morph targets, base-colour textures).
public struct GLBDocument: Sendable {
    public struct Node: Sendable {
        public var name: String
        public var children: [Int]
        public var mesh: Int?
        public var skin: Int?
        public var translation: SIMD3<Float>
        public var rotation: simd_quatf
        public var scale: SIMD3<Float>
        public var matrix: simd_float4x4?

        public var localTransform: simd_float4x4 {
            if let matrix { return matrix }
            return Self.compose(translation, rotation, scale)
        }

        static func compose(_ t: SIMD3<Float>, _ r: simd_quatf, _ s: SIMD3<Float>) -> simd_float4x4 {
            var m = simd_float4x4(r)
            m.columns.0 *= s.x; m.columns.1 *= s.y; m.columns.2 *= s.z
            m.columns.3 = SIMD4(t, 1)
            return m
        }
    }

    public struct Primitive: Sendable {
        public var positions: [SIMD3<Float>]
        public var normals: [SIMD3<Float>]
        public var uvs: [SIMD2<Float>]
        public var joints: [SIMD4<UInt16>]
        public var weights: [SIMD4<Float>]
        public var indices: [UInt32]
        /// Morph targets: position and normal deltas per vertex.
        public var targets: [(positions: [SIMD3<Float>], normals: [SIMD3<Float>])]
        public var material: Int?
    }

    public struct Mesh: Sendable {
        public var name: String
        public var primitives: [Primitive]
        public var targetNames: [String]
    }

    public struct Skin: Sendable {
        public var joints: [Int]
        public var inverseBindMatrices: [simd_float4x4]
    }

    public struct Material: Sendable {
        public var name: String
        public var baseColor: SIMD4<Float>
        public var baseColorImage: Int?
    }

    public var nodes: [Node]
    public var roots: [Int]
    public var meshes: [Mesh]
    public var skins: [Skin]
    public var materials: [Material]
    /// Encoded image bytes (PNG/JPEG), indexed like glTF `images`.
    public var images: [Data]

    public enum ReadError: Error { case notGLB, missingJSON, badAccessor(Int) }

    public init(url: URL) throws { try self.init(data: Data(contentsOf: url, options: .mappedIfSafe)) }

    public init(data: Data) throws {
        guard data.count >= 20, data.readUInt32(0) == 0x4654_6C67 else { throw ReadError.notGLB }
        var offset = 12
        var json: JSONObject?
        var bin = Data()
        while offset + 8 <= data.count {
            let length = Int(data.readUInt32(offset))
            let type = data.readUInt32(offset + 4)
            let chunk = data.subdata(in: offset + 8 ..< min(data.count, offset + 8 + length))
            if type == 0x4E4F_534A { json = try JSON.parse(chunk).objectValue }
            else if type == 0x004E_4942 { bin = chunk }
            offset += 8 + length
        }
        guard let json else { throw ReadError.missingJSON }
        let reader = AccessorReader(json: json, bin: bin)

        nodes = (json["nodes"]?.arrayValue ?? []).map { v in
            let o = v.objectValue ?? JSONObject()
            let t = o["translation"]?.floats ?? [0, 0, 0]
            let r = o["rotation"]?.floats ?? [0, 0, 0, 1]
            let s = o["scale"]?.floats ?? [1, 1, 1]
            var matrix: simd_float4x4?
            if let m = o["matrix"]?.floats, m.count == 16 {
                matrix = simd_float4x4(SIMD4(m[0], m[1], m[2], m[3]), SIMD4(m[4], m[5], m[6], m[7]),
                                       SIMD4(m[8], m[9], m[10], m[11]), SIMD4(m[12], m[13], m[14], m[15]))
            }
            return Node(
                name: o["name"]?.stringValue ?? "",
                children: o["children"]?.arrayValue?.compactMap { $0.numberValue.map(Int.init) } ?? [],
                mesh: o["mesh"]?.numberValue.map(Int.init),
                skin: o["skin"]?.numberValue.map(Int.init),
                translation: SIMD3(t[0], t[1], t[2]),
                rotation: simd_quatf(ix: r[0], iy: r[1], iz: r[2], r: r[3]),
                scale: SIMD3(s[0], s[1], s[2]),
                matrix: matrix
            )
        }

        let sceneIndex = Int(json["scene"]?.numberValue ?? 0)
        if let scene = json["scenes"]?.arrayValue?[safe: sceneIndex]?.objectValue,
           let r = scene["nodes"]?.arrayValue?.compactMap({ $0.numberValue.map(Int.init) }) {
            roots = r
        } else {
            let childSet = Set(nodes.flatMap(\.children))
            roots = nodes.indices.filter { !childSet.contains($0) }
        }

        meshes = try (json["meshes"]?.arrayValue ?? []).map { v in
            let o = v.objectValue ?? JSONObject()
            let names = o["extras"]?.objectValue?["targetNames"]?.arrayValue?.compactMap(\.stringValue) ?? []
            let prims = try (o["primitives"]?.arrayValue ?? []).map { pv -> Primitive in
                let p = pv.objectValue ?? JSONObject()
                let a = p["attributes"]?.objectValue ?? JSONObject()
                func idx(_ k: String) -> Int? { a[k]?.numberValue.map(Int.init) }
                let positions = try idx("POSITION").map { try reader.vec3($0) } ?? []
                var indices: [UInt32]
                if let i = p["indices"]?.numberValue.map(Int.init) {
                    indices = try reader.indices(i)
                } else {
                    indices = (0 ..< UInt32(positions.count)).map { $0 }
                }
                let targets = try (p["targets"]?.arrayValue ?? []).map { tv -> ([SIMD3<Float>], [SIMD3<Float>]) in
                    let t = tv.objectValue ?? JSONObject()
                    let tp = try t["POSITION"]?.numberValue.map { try reader.vec3(Int($0)) } ?? []
                    let tn = try t["NORMAL"]?.numberValue.map { try reader.vec3(Int($0)) } ?? []
                    return (tp, tn)
                }
                return Primitive(
                    positions: positions,
                    normals: try idx("NORMAL").map { try reader.vec3($0) } ?? [],
                    uvs: try idx("TEXCOORD_0").map { try reader.vec2($0) } ?? [],
                    joints: try idx("JOINTS_0").map { try reader.joints($0) } ?? [],
                    weights: try idx("WEIGHTS_0").map { try reader.vec4($0) } ?? [],
                    indices: indices,
                    targets: targets.map { (positions: $0.0, normals: $0.1) },
                    material: p["material"]?.numberValue.map(Int.init)
                )
            }
            return Mesh(name: o["name"]?.stringValue ?? "", primitives: prims, targetNames: names)
        }

        skins = try (json["skins"]?.arrayValue ?? []).map { v in
            let o = v.objectValue ?? JSONObject()
            let joints = o["joints"]?.arrayValue?.compactMap { $0.numberValue.map(Int.init) } ?? []
            let ibm = try o["inverseBindMatrices"]?.numberValue.map { try reader.mat4(Int($0)) }
                ?? Array(repeating: matrix_identity_float4x4, count: joints.count)
            return Skin(joints: joints, inverseBindMatrices: ibm)
        }

        let textures = (json["textures"]?.arrayValue ?? []).map { $0.objectValue?["source"]?.numberValue.map(Int.init) }
        materials = (json["materials"]?.arrayValue ?? []).map { v in
            let o = v.objectValue ?? JSONObject()
            let pbr = o["pbrMetallicRoughness"]?.objectValue ?? JSONObject()
            let c = pbr["baseColorFactor"]?.floats ?? [1, 1, 1, 1]
            let tex = pbr["baseColorTexture"]?.objectValue?["index"]?.numberValue.map(Int.init)
            return Material(name: o["name"]?.stringValue ?? "", baseColor: SIMD4(c[0], c[1], c[2], c[3]),
                            baseColorImage: tex.flatMap { textures[safe: $0] ?? nil })
        }

        images = (json["images"]?.arrayValue ?? []).map { v in
            guard let view = v.objectValue?["bufferView"]?.numberValue.map(Int.init) else { return Data() }
            return reader.bufferView(view) ?? Data()
        }
    }

    /// World transform of every node (rest pose).
    public func worldTransforms() -> [simd_float4x4] {
        var out = Array(repeating: matrix_identity_float4x4, count: nodes.count)
        func walk(_ i: Int, _ parent: simd_float4x4) {
            let m = parent * nodes[i].localTransform
            out[i] = m
            for c in nodes[i].children { walk(c, m) }
        }
        for r in roots { walk(r, matrix_identity_float4x4) }
        return out
    }

    /// Parent index of each node, or nil for roots.
    public func parents() -> [Int?] {
        var p = [Int?](repeating: nil, count: nodes.count)
        for (i, n) in nodes.enumerated() { for c in n.children { p[c] = i } }
        return p
    }
}

private struct AccessorReader {
    let json: JSONObject
    let bin: Data

    func bufferView(_ index: Int) -> Data? {
        guard let v = json["bufferViews"]?.arrayValue?[safe: index]?.objectValue else { return nil }
        let off = Int(v["byteOffset"]?.numberValue ?? 0)
        let len = Int(v["byteLength"]?.numberValue ?? 0)
        guard off + len <= bin.count else { return nil }
        return bin.subdata(in: off ..< off + len)
    }

    /// Reads an accessor as rows of `width` floats (normalised integer types are converted).
    func floats(_ index: Int, width: Int) throws -> [Float] {
        guard let a = json["accessors"]?.arrayValue?[safe: index]?.objectValue,
              let viewIndex = a["bufferView"]?.numberValue.map(Int.init),
              let view = json["bufferViews"]?.arrayValue?[safe: viewIndex]?.objectValue
        else { throw GLBDocument.ReadError.badAccessor(index) }
        let count = Int(a["count"]?.numberValue ?? 0)
        let component = Int(a["componentType"]?.numberValue ?? 5126)
        let normalized = a["normalized"]?.boolValue ?? false
        let size: Int = switch component { case 5120, 5121: 1; case 5122, 5123: 2; default: 4 }
        let base = Int(view["byteOffset"]?.numberValue ?? 0) + Int(a["byteOffset"]?.numberValue ?? 0)
        let stride = Int(view["byteStride"]?.numberValue ?? Double(size * width))
        var out = [Float](repeating: 0, count: count * width)
        try bin.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard base + max(0, count - 1) * stride + size * width <= raw.count else {
                throw GLBDocument.ReadError.badAccessor(index)
            }
            for i in 0 ..< count {
                for c in 0 ..< width {
                    let o = base + i * stride + c * size
                    let v: Float
                    switch component {
                    case 5126: v = raw.loadUnaligned(fromByteOffset: o, as: Float.self)
                    case 5123:
                        let u = raw.loadUnaligned(fromByteOffset: o, as: UInt16.self)
                        v = normalized ? Float(u) / 65535 : Float(u)
                    case 5121:
                        let u = raw.loadUnaligned(fromByteOffset: o, as: UInt8.self)
                        v = normalized ? Float(u) / 255 : Float(u)
                    case 5122:
                        let u = raw.loadUnaligned(fromByteOffset: o, as: Int16.self)
                        v = normalized ? max(Float(u) / 32767, -1) : Float(u)
                    case 5120:
                        let u = raw.loadUnaligned(fromByteOffset: o, as: Int8.self)
                        v = normalized ? max(Float(u) / 127, -1) : Float(u)
                    default:
                        v = Float(raw.loadUnaligned(fromByteOffset: o, as: UInt32.self))
                    }
                    out[i * width + c] = v
                }
            }
        }
        return out
    }

    func vec2(_ i: Int) throws -> [SIMD2<Float>] {
        let f = try floats(i, width: 2); return stride(from: 0, to: f.count, by: 2).map { SIMD2(f[$0], f[$0 + 1]) }
    }
    func vec3(_ i: Int) throws -> [SIMD3<Float>] {
        let f = try floats(i, width: 3); return stride(from: 0, to: f.count, by: 3).map { SIMD3(f[$0], f[$0 + 1], f[$0 + 2]) }
    }
    func vec4(_ i: Int) throws -> [SIMD4<Float>] {
        let f = try floats(i, width: 4); return stride(from: 0, to: f.count, by: 4).map { SIMD4(f[$0], f[$0 + 1], f[$0 + 2], f[$0 + 3]) }
    }
    func joints(_ i: Int) throws -> [SIMD4<UInt16>] {
        try vec4(i).map { SIMD4(UInt16($0.x), UInt16($0.y), UInt16($0.z), UInt16($0.w)) }
    }
    func indices(_ i: Int) throws -> [UInt32] { try floats(i, width: 1).map { UInt32($0) } }
    func mat4(_ i: Int) throws -> [simd_float4x4] {
        let f = try floats(i, width: 16)
        return stride(from: 0, to: f.count, by: 16).map { b in
            simd_float4x4(SIMD4(f[b], f[b + 1], f[b + 2], f[b + 3]), SIMD4(f[b + 4], f[b + 5], f[b + 6], f[b + 7]),
                          SIMD4(f[b + 8], f[b + 9], f[b + 10], f[b + 11]), SIMD4(f[b + 12], f[b + 13], f[b + 14], f[b + 15]))
        }
    }
}

private extension Data {
    func readUInt32(_ offset: Int) -> UInt32 {
        withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }
    }
}

private extension JSONValue {
    var floats: [Float]? { arrayValue?.compactMap { $0.numberValue.map(Float.init) } }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
