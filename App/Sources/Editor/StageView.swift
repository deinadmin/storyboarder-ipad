import SwiftUI
import StoryboardKit

/// Draw mode: the live Metal canvas on the paper desk, the tool rail, and a preview "cover" that
/// carries the board in from the overview and hides the moment a board's pixels are loading.
struct StageView: View {
    @Environment(ProjectSession.self) private var session
    @Environment(ScriptSession.self) private var script: ScriptSession?
    var namespace: Namespace.ID
    @State private var hover = HoverState()
    @State private var coverVisible = true

    static let insets = EdgeInsets(top: 96, leading: 124, bottom: 136, trailing: 112)

    var body: some View {
        GeometryReader { geo in
            let rect = fitRect(in: geo.size, insets: insets)
            ZStack(alignment: .topLeading) {
                if let engine = session.engine {
                    let canvasSize = CGSize(width: engine.workingSize.width, height: engine.workingSize.height)
                    let live = session.canvasReady && !coverVisible
                    CanvasHost(session: session, hover: hover, insets: insets, selecting: session.selecting)
                        .opacity(live ? 1 : 0.001)
                    if live {
                        if !session.guides.isEmpty {
                            GuidesOverlay(hover: hover, guides: session.guides, canvasSize: canvasSize)
                        }
                        if session.showCaptions, let board = session.currentBoard {
                            CaptionOverlay(hover: hover, text: board.dialogue, canvasSize: canvasSize)
                        }
                        if session.selecting {
                            SelectionOverlay(hover: hover, selection: session.selection)
                        }
                    }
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
                    .padding(.bottom, 128)
                    .frame(maxHeight: .infinity, alignment: .top)

                if session.selecting, let selection = session.selection, !session.isStroking {
                    SelectionActionBar(hover: hover, selection: selection, bounds: geo.size)
                        .transition(.scale(scale: 0.85).combined(with: .opacity))
                }

                if showScript {
                    ScriptPanel()
                        .padding(.top, 84)
                        .padding(.bottom, 128)
                        .padding(.trailing, 18)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }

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
        .animation(Theme.snap, value: session.selection == nil)
        .animation(.easeInOut(duration: 0.25), value: session.guides)
        .task {
            try? await Task.sleep(for: .milliseconds(420))
            withAnimation(.easeOut(duration: 0.18)) { coverVisible = false }
        }
    }

    private var insets: EdgeInsets {
        var i = Self.insets
        if session.showInspector { i.trailing = 366 }
        if showScript { i.trailing = 386 }
        return i
    }

    private var showScript: Bool { script?.showPanel == true && !session.showInspector }

    private func fitRect(in size: CGSize, insets: EdgeInsets) -> CGRect {
        let avail = CGRect(origin: .zero, size: size).inset(by: UIEdgeInsets(top: insets.top, left: insets.leading, bottom: insets.bottom, right: insets.trailing))
        let ar = session.aspectRatio
        var w = avail.width, h = w / ar
        if h > avail.height { h = avail.height; w = h * ar }
        return CGRect(x: avail.midX - w / 2, y: avail.midY - h / 2, width: w, height: h)
    }
}
