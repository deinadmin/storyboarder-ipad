import Foundation
import Testing
import simd
@testable import ShotKit

/// Uses the app's bundled copy of the desktop's Shot Generator data.
private let data = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
    .appending(path: "App/Resources/ShotGenerator")

@Test func readsCharacterGLB() throws {
    let doc = try GLBDocument(url: data.appending(path: "dummies/gltf/adult-female.glb"))
    #expect(doc.skins.count >= 1)
    #expect(doc.skins[0].joints.count == 67)
    let names = doc.skins[0].joints.map { doc.nodes[$0].name }
    #expect(names.contains("Hips") && names.contains("LeftHand") && names.contains("leaf"))
    let mesh = doc.meshes[0]
    #expect(mesh.targetNames == ["Skinny", "Muscular", "Obese"])
    let p = mesh.primitives[0]
    #expect(!p.positions.isEmpty && p.joints.count == p.positions.count && p.weights.count == p.positions.count)
    #expect(p.indices.count % 3 == 0)
    #expect(p.targets.count == 3)
    #expect(!doc.images.isEmpty && doc.images[0].count > 1000)
}

@Test func readsObjects() throws {
    let lib = SGLibrary(root: data)
    #expect(lib.poses.count > 300)
    #expect(lib.defaultPose?.name == "Default Pose")
    #expect(lib.handPoses.count > 20)
    #expect(lib.objects.count == 47)
    for o in lib.objects where o.id != "box" {
        let url = try #require(lib.modelURL(o.id, type: .object, projectFolder: nil))
        let doc = try GLBDocument(url: url)
        #expect(!doc.meshes.isEmpty, "\(o.id)")
    }
}

@Test func eulerRoundTrip() {
    let e = SIMD3<Double>(0.3, -1.1, 0.7)
    let back = Euler.xyz(from: Euler.xyz(e))
    #expect(abs(back.x - e.x) < 1e-4 && abs(back.y - e.y) < 1e-4 && abs(back.z - e.z) < 1e-4)
    var cam = SGScene.makeCamera(yaw: 0.8)
    cam.tilt = -0.3; cam.roll = 0.1
    let r = Euler.yxz(from: cam.orientation)
    #expect(abs(r.yaw - 0.8) < 1e-4 && abs(r.tilt + 0.3) < 1e-4 && abs(r.roll - 0.1) < 1e-4)
}

@Test func sceneRoundTrip() {
    var scene = SGScene.empty()
    let c = SGScene.makeCharacter(x: 1, y: 2)
    scene[c.id] = c
    let again = SGScene(data: scene.data)
    #expect(again.all.count == 2)
    #expect(again[c.id]?.position == SIMD3<Float>(1, 0, 2))
}
