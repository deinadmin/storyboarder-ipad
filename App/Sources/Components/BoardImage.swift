import SwiftUI
import StoryboardKit

/// A board's flattened preview at a given pixel size. Keeps showing the previous image while a
/// newer revision loads, so edits never flash white.
struct BoardImage: View {
    @Environment(ProjectSession.self) private var session
    let board: Board
    var maxPixel: Int = 512
    @State private var image: CGImage?

    var body: some View {
        let key = "\(board.uid)#\(session.revision(of: board))#\(maxPixel)"
        ZStack {
            Color.white
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .transition(.opacity)
            }
        }
        .aspectRatio(session.aspectRatio, contentMode: .fit)
        .task(id: key) {
            let loaded = await session.preview(for: board, maxPixel: maxPixel)
            withAnimation(.easeOut(duration: 0.2)) { image = loaded }
        }
    }
}

/// A frame with sprocket holes along its top and bottom edges, like a strip of film.
struct SprocketEdge: View {
    var holeSize = CGSize(width: 9, height: 6)
    var spacing: CGFloat = 16
    var color: Color = .white.opacity(0.22)

    var body: some View {
        Canvas { ctx, size in
            let count = Int(size.width / spacing)
            let offset = (size.width - CGFloat(count) * spacing) / 2 + (spacing - holeSize.width) / 2
            for i in 0..<count {
                let x = offset + CGFloat(i) * spacing
                let rect = CGRect(x: x, y: (size.height - holeSize.height) / 2, width: holeSize.width, height: holeSize.height)
                ctx.fill(Path(roundedRect: rect, cornerRadius: 1.6), with: .color(color))
            }
        }
        .frame(height: holeSize.height + 6)
        .allowsHitTesting(false)
    }
}
