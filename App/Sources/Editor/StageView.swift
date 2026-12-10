import SwiftUI
import StoryboardKit

/// Draw mode: the live Metal canvas on the paper desk, the tool rail, and a preview "cover" that
/// carries the board in from the overview and hides the moment a board's pixels are loading.
struct StageView: View {
    @Environment(ProjectSession.self) private var session
    @Environment(ScriptSession.self) private var script: ScriptSession?
    /// Draw is the mode on screen (its chrome is in).
    var active: Bool
    /// The board is in flight: the live canvas stays hidden and untouched until it lands.
    var flying: Bool
    @State private var hover = HoverState()

    var body: some View {
        GeometryReader { geo in
            let rect = BoardLayout.stage(in: geo.size, aspect: session.aspectRatio,
                                         inspector: session.showInspector, script: showScript)
            ZStack(alignment: .topLeading) {
                if let engine = session.engine {
                    let canvasSize = CGSize(width: engine.workingSize.width, height: engine.workingSize.height)
                    // Shown while a picture is on the canvas, even the previous board's while the
                    // current one decodes; editable only once the current board is on it.
                    let shown = session.canvasShowing && !flying && active
                    let live = session.canvasReady && shown
                    // A new scene brings its own canvas. It fades in over the old one, which stays
                    // fully opaque underneath until it's covered, so the sheet never thins and only
                    // the drawing crossfades.
                    CanvasHost(session: session, hover: hover, insets: insets, selecting: session.selecting)
                        .id(session.store.sceneURL)
                        .transition(.asymmetric(insertion: .opacity,
                                                removal: .modifier(active: Underlay(active: true), identity: Underlay(active: false))))
                        .opacity(shown ? 1 : 0.001)
                        .animation(nil, value: shown)   // hand over to the flying picture instantly
                        .allowsHitTesting(live)
                    Group {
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
                    // Kept in place while the board flies, and faded in once the canvas has
                    // taken over, so the guides don't pop on the instant it lands. (Leaving is
                    // instant: the flying picture carries no guides.)
                    .opacity(live ? 1 : 0)
                    .allowsHitTesting(live)
                    .transaction(value: live) { t in
                        t.disablesAnimations = false
                        t.animation = live ? .easeOut(duration: 0.25) : nil
                    }
                    HoverRing(hover: hover)
                } else {
                    ContentUnavailableView("Metal is unavailable", systemImage: "exclamationmark.triangle")
                }

                // Stands in for the canvas while nothing is on it yet (never during a flight, where
                // the flying picture is on top). A picture already up stays up while a board loads.
                if let board = session.currentBoard, !session.canvasReady, !flying, !(active && session.canvasShowing) {
                    BoardImage(board: board, maxPixel: 2048)
                        .frame(width: rect.width, height: rect.height)
                        .shadow(color: .black.opacity(BoardShadow.sheet.black), radius: BoardShadow.sheet.radius, y: BoardShadow.sheet.y)
                        .position(x: rect.midX, y: rect.midY)
                        .allowsHitTesting(false)
                }

                if active {
                    ToolRail()
                        .padding(.leading, 18)
                        .padding(.top, 92)
                        .padding(.bottom, 128)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .transition(SlideOff(edge: .leading))
                }

                if active, session.selecting, let selection = session.selection, !session.isStroking {
                    SelectionActionBar(hover: hover, selection: selection, bounds: geo.size)
                        .transition(.scale(scale: 0.85).combined(with: .opacity))
                }

                if active, showScript {
                    ScriptPanel()
                        .padding(.top, 84)
                        .padding(.bottom, 128)
                        .padding(.trailing, 18)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .transition(SlideOff(edge: .trailing, distance: 420))
                }

                if active, session.showInspector {
                    InspectorPanel()
                        .padding(.top, 84)
                        .padding(.bottom, 128)
                        .padding(.trailing, 18)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .transition(SlideOff(edge: .trailing, distance: 420))
                }
            }
        }
        .animation(Theme.snap, value: session.selection == nil)
        .animation(.easeInOut(duration: 0.25), value: session.guides)
    }

    private var insets: EdgeInsets {
        BoardLayout.stageInsets(inspector: session.showInspector, script: showScript)
    }

    private var showScript: Bool { script?.showPanel == true && !session.showInspector }
}

/// A view on its way out that stays put underneath whatever replaces it. The opacity barely
/// changes, but it is animatable, so the view is kept until the transition ends.
private struct Underlay: ViewModifier {
    var active: Bool

    func body(content: Content) -> some View {
        content
            .opacity(active ? 0.999 : 1)
            .zIndex(active ? -1 : 0)
    }
}
