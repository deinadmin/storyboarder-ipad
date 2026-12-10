import SwiftUI
import StoryboardKit

/// A board's flattened preview at a given pixel size. Keeps showing the previous image while a
/// newer revision loads, so edits never flash white.
struct BoardImage: View {
    @Environment(ProjectSession.self) private var session
    let board: Board
    var maxPixel: Int = 512
    /// Wait this long before rendering a board that isn't cached yet (a scrub racing past
    /// hundreds of boards renders only the ones it stops on); meanwhile any cached size shows.
    var settle: Duration = .zero
    /// The last image loaded, and whose it is: kept across revisions of the same board, but
    /// never shown for another board (when the board changes faster than images load).
    @State private var loaded: (uid: String, image: CGImage)?

    var body: some View {
        let key = "\(board.uid)#\(session.revision(of: board))#\(maxPixel)"
        let own = loaded?.uid == board.uid ? loaded?.image : nil
        ZStack {
            Color.white
            if let shown = own ?? session.cachedPreview(for: board, maxPixel: maxPixel) {
                Image(decorative: shown, scale: 1)
                    .resizable()
                    .interpolation(.high)
            }
        }
        .aspectRatio(session.aspectRatio, contentMode: .fit)
        .task(id: key) {
            if settle > .zero {
                try? await Task.sleep(for: settle)
                if Task.isCancelled { return }
            }
            let uid = board.uid
            if let image = await session.preview(for: board, maxPixel: maxPixel) { loaded = (uid, image) }
        }
    }
}

/// A frame with sprocket holes along its top and bottom edges, like a strip of film.
struct SprocketEdge: View {
    var holeSize = CGSize(width: 9, height: 6)
    var spacing: CGFloat = 16
    var color: Color = .white.opacity(0.22)
    /// When set, the holes run edge to edge as an endless tape shifted left by this many points
    /// (pass a scroll view's content offset to lock them to its content). When nil, a centred row.
    var phase: CGFloat? = nil

    var body: some View {
        Canvas { ctx, size in
            let y = (size.height - holeSize.height) / 2
            var xs: [CGFloat] = []
            if let phase {
                let shift = phase.truncatingRemainder(dividingBy: spacing)
                var x = -shift - spacing + (spacing - holeSize.width) / 2
                if shift < 0 { x -= spacing }
                while x < size.width {
                    xs.append(x)
                    x += spacing
                }
            } else {
                let count = Int(size.width / spacing)
                let offset = (size.width - CGFloat(count) * spacing) / 2 + (spacing - holeSize.width) / 2
                xs = (0..<count).map { offset + CGFloat($0) * spacing }
            }
            for x in xs {
                let rect = CGRect(x: x, y: y, width: holeSize.width, height: holeSize.height)
                ctx.fill(Path(roundedRect: rect, cornerRadius: 1.6), with: .color(color))
            }
        }
        .frame(height: holeSize.height + 6)
        .allowsHitTesting(false)
    }
}
