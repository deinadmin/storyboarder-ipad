import SwiftUI
import StoryboardKit

/// The screenplay beside the canvas: every scene as a colored card (by location, like desktop),
/// and the open scene's lines. Tap a line to put it on the current board; + gives it a new board.
struct ScriptPanel: View {
    @Environment(ProjectSession.self) private var session
    @Environment(ScriptSession.self) private var script
    @State private var flashed: Int?
    @State private var placed = 0
    /// The scene switch under way goes to an earlier scene: the lines move right, not left.
    @State private var back = false

    static let width: CGFloat = 350

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 18)
                .padding(.top, 18)
            sceneStrip
            Divider().opacity(0.4)
            if let scene = script.currentScene {
                // Scene switches push the lines sideways rather than fading them: the old scene's
                // lines leave one way while the new ones follow right behind them.
                ZStack {
                    lines(scene)
                        .transition(sceneTransition)
                }
                .clipped()
            }
        }
        .frame(width: Self.width)
        .glassEffect(.regular, in: .rect(cornerRadius: 30))
        // Any switch (a card, the arrows, a film strip pull, the menu) names its scene before it
        // lands. Settle the direction then, while the current scene's lines are still drawn, so
        // the leaving lines and the arriving ones both take it.
        .onChange(of: script.opening) { _, opening in
            if let opening { back = opening.index < script.sceneIndex }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: placed)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(script.script.title.uppercased())
                    .font(Theme.mono(10, weight: .semibold))
                    .tracking(1.5)
                    .lineLimit(1)
                    .opacity(0.5)
                Text("Scene \(script.sceneIndex + 1) of \(script.script.scenes.count)")
                    .font(Theme.title(19))
                    .contentTransition(.numericText())
            }
            Spacer()
            HStack(spacing: 4) {
                stepButton("chevron.left", -1, label: "Previous Scene")
                stepButton("chevron.right", 1, label: "Next Scene")
            }
        }
    }

    private func stepButton(_ symbol: String, _ delta: Int, label: String) -> some View {
        let target = script.sceneIndex + delta
        return Button {
            back = delta < 0
            withAnimation(Theme.snap) { script.step(delta) }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .bold))
                .frame(width: 32, height: 32)
                .background(Circle().fill(.primary.opacity(0.08)))
        }
        .buttonStyle(.plain)
        .disabled(!script.script.scenes.indices.contains(target) || script.isSwitching)
        .opacity(script.script.scenes.indices.contains(target) ? 1 : 0.3)
        .accessibilityLabel(label)
    }

    private var sceneStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 10) {
                    ForEach(Array(script.script.scenes.enumerated()), id: \.element.id) { i, scene in
                        Button {
                            if i != script.sceneIndex { back = i < script.sceneIndex }
                            Task { try? await script.openScene(i) }
                        } label: {
                            SceneCard(scene: scene, locationIndex: script.locationIndex(of: scene),
                                      boards: i == script.sceneIndex ? session.boards.count : script.boardCounts[scene.sceneID],
                                      current: i == script.sceneIndex)
                        }
                        .buttonStyle(.plain)
                        .id(scene.id)
                    }
                }
                .padding(.horizontal, 18)
                // Room for the selected card's glow (shadow radius 12, y 4). The ScrollView
                // clips to its frame, so the glow must fit inside it.
                .padding(.vertical, 18)
            }
            .scrollIndicators(.hidden)
            .frame(height: 148)
            .onAppear { proxy.scrollTo(script.currentScene?.id, anchor: .center) }
            .onChange(of: script.sceneIndex) { _, _ in
                withAnimation(Theme.snap) { proxy.scrollTo(script.currentScene?.id, anchor: .center) }
            }
        }
    }

    /// Next scene: the lines move off to the left and the new ones come in from the right;
    /// previous scene, the other way. The two travel exactly one panel width apart, so the gap
    /// between them is the lines' own side margins, twice over. They ride the same spring as
    /// the scene cards scrolling above them.
    private var sceneTransition: AnyTransition {
        let d = Self.width
        // `-slowFlight` slows this down with the board flights, for checking frames.
        let spring = FlightSpring.scale == 1 ? Theme.snap : Theme.snap.speed(1 / FlightSpring.scale)
        return .asymmetric(insertion: .offset(x: back ? -d : d), removal: .offset(x: back ? d : -d))
            .animation(spring)
    }

    private func lines(_ scene: Script.Scene) -> some View {
        let accent = script.color(of: scene)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(scene.lines) { line in
                    ScriptLineRow(line: line, scene: scene, accent: accent, flashed: flashed == line.id,
                                  usedBy: session.boardsUsing(line).map(\.shot)) { asNew in
                        session.place(line, from: scene, asNewBoard: asNew)
                        script.noteBoardCountChanged()
                        placed += 1
                        withAnimation(.easeOut(duration: 0.12)) { flashed = line.id }
                        Task {
                            try? await Task.sleep(for: .milliseconds(420))
                            withAnimation(.easeOut(duration: 0.5)) { if flashed == line.id { flashed = nil } }
                        }
                    }
                }
                Text("Tap a line to put it on board \(session.currentBoard?.shot ?? ""). Tap + to give it a new board.")
                    .font(.footnote)
                    .opacity(0.45)
                    .padding(.top, 14)
                    .padding(.horizontal, 6)
            }
            .padding(12)
        }
        .scrollIndicators(.hidden)
        .id(scene.id)
    }
}

/// A scene as a card in its location's color: number, estimated length, slugline, and how many
/// boards it has.
struct SceneCard: View {
    var scene: Script.Scene
    var locationIndex: Int
    /// nil: not storyboarded yet.
    var boards: Int?
    var current: Bool
    /// Fill the offered width (a grid cell) at the card's proportions, rather than its fixed size.
    var fills = false

    private static let size = CGSize(width: 164, height: 112)

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("SCENE \(scene.number)")
                Spacer()
                Text(Timing.format(ms: scene.duration))
            }
            .font(Theme.mono(10, weight: .semibold))
            .opacity(0.8)
            Text(scene.slugline)
                .font(.system(size: 13, weight: .bold, design: .monospaced))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let synopsis = scene.synopsis {
                Text(synopsis).font(.system(size: 11, design: .serif)).italic().lineLimit(1).opacity(0.85)
            }
            Spacer(minLength: 0)
            Text(boardsLabel)
                .font(Theme.mono(9, weight: .bold))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Capsule().fill(.black.opacity(boards == nil ? 0.12 : 0.22)))
        }
        .foregroundStyle(.white)
        .padding(11)
        .frame(width: fills ? nil : Self.size.width, height: fills ? nil : Self.size.height, alignment: .topLeading)
        .frame(maxWidth: fills ? .infinity : nil, maxHeight: fills ? .infinity : nil, alignment: .topLeading)
        .aspectRatio(fills ? Self.size.width / Self.size.height : nil, contentMode: .fit)
        .background(SceneColor.gradient(locationIndex), in: .rect(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(.white, lineWidth: current ? 3 : 0)
        }
        .shadow(color: SceneColor.color(locationIndex).opacity(current ? 0.55 : 0.2), radius: current ? 12 : 5, y: 4)
        .scaleEffect(current ? 1 : 0.94)
        .animation(Theme.snap, value: current)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(current ? [.isButton, .isSelected] : .isButton)
    }

    private var boardsLabel: String {
        guard let boards else { return "NOT BOARDED" }
        return boards == 1 ? "1 BOARD" : "\(boards) BOARDS"
    }
}

/// One script line, formatted like a screenplay. Lines already on a board show its shot.
private struct ScriptLineRow: View {
    var line: Script.Line
    var scene: Script.Scene
    var accent: Color
    var flashed: Bool
    var usedBy: [String]
    var place: (_ asNewBoard: Bool) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Capsule()
                .fill(accent)
                .frame(width: 3)
                .opacity(usedBy.isEmpty ? 0 : 1)
            content
                .frame(maxWidth: .infinity, alignment: alignment)
            VStack(spacing: 6) {
                Button { place(true) } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .bold))
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(.primary.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("New board with this line")
                ForEach(usedBy.prefix(3), id: \.self) { shot in
                    Text(shot)
                        .font(Theme.mono(9, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(accent))
                }
            }
        }
        .padding(.vertical, 8)
        .padding(.leading, 4)
        .padding(.trailing, 6)
        .background {
            RoundedRectangle(cornerRadius: 12)
                .fill(flashed ? accent.opacity(0.45) : (usedBy.isEmpty ? Color.clear : accent.opacity(0.1)))
        }
        .contentShape(.rect(cornerRadius: 12))
        .onTapGesture { place(false) }
        .hoverEffect(.highlight)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Puts this line on the current board")
        .accessibilityAction(named: "New board with this line") { place(true) }
    }

    private var alignment: Alignment {
        switch line.kind {
        case .dialogue, .parenthetical: .center
        case .transition: .trailing
        default: .leading
        }
    }

    @ViewBuilder
    private var content: some View {
        switch line.kind {
        case .heading:
            VStack(alignment: .leading, spacing: 3) {
                Text(line.text).font(.system(size: 13, weight: .bold, design: .monospaced))
                if let synopsis = scene.synopsis {
                    Text(synopsis).font(.system(size: 13, design: .serif)).italic().opacity(0.7)
                }
            }
        case .action:
            Text(line.text).font(.system(size: 14, design: .serif))
        case .dialogue:
            VStack(spacing: 3) {
                Text(line.character ?? "")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .tracking(1)
                    .foregroundStyle(accent)
                    .brightness(-0.15)
                Text(line.text)
                    .font(.system(size: 13, design: .monospaced))
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 10)
        case .parenthetical:
            Text(line.text).font(.system(size: 12, design: .monospaced)).italic().opacity(0.7)
        case .transition:
            Text(line.text).font(.system(size: 12, weight: .bold, design: .monospaced))
        case .section:
            Text(line.text).font(Theme.title(15)).opacity(0.7)
        }
    }
}
