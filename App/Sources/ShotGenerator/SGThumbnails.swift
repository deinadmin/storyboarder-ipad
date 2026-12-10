import SwiftUI
import simd
import ShotKit
import StoryboardKit

/// Stick-figure previews of poses, computed from the rig (no 3D render needed).
@MainActor
final class SGPoseFigures {
    static let shared = SGPoseFigures()
    private var cache: [String: [(CGPoint, CGPoint)]] = [:]

    private static let bodyBones: Set<String> = [
        "Hips", "Spine", "Spine1", "Spine2", "Neck", "Head", "leaf",
        "LeftShoulder", "LeftArm", "LeftForeArm", "LeftHand", "RightShoulder", "RightArm", "RightForeArm", "RightHand",
        "LeftUpLeg", "LeftLeg", "LeftFoot", "LeftToeBase", "RightUpLeg", "RightLeg", "RightFoot", "RightToeBase",
    ]

    /// Line segments in a unit square for a pose (body) or a right-hand pose (hand: true).
    func segments(_ pose: SGPosePreset, hand: Bool) -> [(CGPoint, CGPoint)] {
        let key = (hand ? "h:" : "b:") + pose.id
        if let s = cache[key] { return s }
        guard let url = SGAssets.shared.library.modelURL("adult-male", type: .character, projectFolder: nil),
              let rig = SGAssets.shared.rig(url) else { return [] }
        let pts = hand
            ? rig.jointPositions(skeleton: [:], hands: pose.skeleton)
            : rig.jointPositions(skeleton: pose.skeleton)
        let include: (String) -> Bool = hand
            ? { $0.hasPrefix("RightHand") }
            : { Self.bodyBones.contains($0) }
        var raw: [(SIMD2<Float>, SIMD2<Float>)] = []
        for (i, name) in rig.jointNames.enumerated() where include(name) {
            let p = rig.parentIndices[i]
            guard p >= 0, include(rig.jointNames[p]) || (hand && rig.jointNames[p] == "RightHand") else { continue }
            // Body: seen from the front. Hand: seen from the palm side, rotated upright.
            let a = pts[p], b = pts[i]
            if hand {
                raw.append((SIMD2(-a.y, -a.z), SIMD2(-b.y, -b.z)))
            } else {
                raw.append((SIMD2(a.x, a.y), SIMD2(b.x, b.y)))
            }
        }
        guard !raw.isEmpty else { return [] }
        var lo = raw[0].0, hi = raw[0].0
        for (a, b) in raw { lo = simd_min(lo, simd_min(a, b)); hi = simd_max(hi, simd_max(a, b)) }
        let span = max(hi.x - lo.x, hi.y - lo.y, 0.001)
        let mid = (lo + hi) / 2
        func map(_ v: SIMD2<Float>) -> CGPoint {
            CGPoint(x: 0.5 + CGFloat((v.x - mid.x) / span) * 0.86, y: 0.5 - CGFloat((v.y - mid.y) / span) * 0.86)
        }
        let result = raw.map { (map($0.0), map($0.1)) }
        cache[key] = result
        return result
    }
}

struct SGPoseFigure: View {
    var pose: SGPosePreset
    var hand = false
    var selected = false

    var body: some View {
        Canvas { ctx, size in
            var path = Path()
            for (a, b) in SGPoseFigures.shared.segments(pose, hand: hand) {
                path.move(to: CGPoint(x: a.x * size.width, y: a.y * size.height))
                path.addLine(to: CGPoint(x: b.x * size.width, y: b.y * size.height))
            }
            ctx.stroke(path, with: .color(selected ? Theme.tally : .primary.opacity(0.85)),
                       style: StrokeStyle(lineWidth: hand ? 2.2 : 2.6, lineCap: .round, lineJoin: .round))
        }
    }
}

/// A file thumbnail (model jpg, emotion jpg, volume texture) loaded off the main thread.
struct SGFileThumbnail: View {
    var url: URL?
    var systemImage = "cube"
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            } else {
                Image(systemName: systemImage).font(.system(size: 22, weight: .light)).foregroundStyle(.secondary)
            }
        }
        .task(id: url) {
            guard let url else { image = nil; return }
            image = await Task.detached(priority: .utility) { ImageDecoding.image(at: url, maxPixel: 256) }.value
        }
    }
}

/// A rounded grid tile with a caption, used by every library in the Shot Generator.
struct SGTile<Content: View>: View {
    var title: String
    var selected = false
    var action: () -> Void
    @ViewBuilder var content: Content

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                content
                    .frame(maxWidth: .infinity)
                    .aspectRatio(1, contentMode: .fit)
                    .background(.quaternary.opacity(0.6))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(selected ? Theme.tally : .clear, lineWidth: 2.5)
                    }
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .foregroundStyle(selected ? Theme.tally : .secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
