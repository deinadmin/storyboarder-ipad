import SwiftUI
import StoryboardKit

/// Draw mode: the live Metal canvas on the paper desk, the tool rail, and a preview "cover" that
/// carries the board in from the overview and hides the moment a board's pixels are loading.
struct StageView: View {
    @Environment(ProjectSession.self) private var session
    var namespace: Namespace.ID
    @State private var hover = HoverState()
    @State private var coverVisible = true

    static let insets = EdgeInsets(top: 96, leading: 124, bottom: 136, trailing: 112)

    var body: some View {
        GeometryReader { geo in
            let rect = fitRect(in: geo.size, insets: insets)
            ZStack(alignment: .topLeading) {
                if session.engine != nil {
                    CanvasHost(session: session, hover: hover, insets: insets)
                        .opacity(session.canvasReady && !coverVisible ? 1 : 0.001)
                    HoverRing(hover: hover)
                } else {
                    ContentUnavailableView("Metal is unavailable", systemImage: "exclamationmark.triangle")
                }

                if let board = session.currentBoard, coverVisible || !session.canvasReady {
                    BoardImage(board: board, maxPixel: 2048)
                        .frame(width: rect.width, height: rect.height)
                        .matchedGeometryEffect(id: board.uid, in: namespace)
                        .shadow(color: .black.opacity(0.18), radius: 24, y: 14)
                        .position(x: rect.midX, y: rect.midY)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }

                ToolRail()
                    .padding(.leading, 18)
                    .padding(.top, 92)

                if session.showInspector {
                    InspectorPanel()
                        .padding(.top, 84)
                        .padding(.bottom, 128)
                        .padding(.trailing, 18)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
        }
        .task {
            try? await Task.sleep(for: .milliseconds(420))
            withAnimation(.easeOut(duration: 0.18)) { coverVisible = false }
        }
    }

    private var insets: EdgeInsets {
        var i = Self.insets
        if session.showInspector { i.trailing = 366 }
        return i
    }

    private func fitRect(in size: CGSize, insets: EdgeInsets) -> CGRect {
        let avail = CGRect(origin: .zero, size: size).inset(by: UIEdgeInsets(top: insets.top, left: insets.leading, bottom: insets.bottom, right: insets.trailing))
        let ar = session.aspectRatio
        var w = avail.width, h = w / ar
        if h > avail.height { h = avail.height; w = h * ar }
        return CGRect(x: avail.midX - w / 2, y: avail.midY - h / 2, width: w, height: h)
    }
}
