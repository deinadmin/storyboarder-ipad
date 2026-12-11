import SwiftUI
import StoryboardKit

/// The board's script side: shot, timing, dialogue, action and notes — a glass sidebar that
/// slides in from the right.
struct InspectorPanel: View {
    @Environment(ProjectSession.self) private var session
    @FocusState private var focus: Field?
    @State private var confirmDelete = false

    enum Field { case dialogue, action, notes }

    var body: some View {
        if let board = session.currentBoard {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    header(board)
                    DurationScrubber()
                    field("Dialogue", text: session.binding(\.dialogue), field: .dialogue,
                          font: .system(size: Chrome.isMac ? 12.5 : 16, weight: .regular, design: .monospaced), prompt: "CHARACTER\nWhat they say…")
                    field("Action", text: session.binding(\.action), field: .action,
                          font: .system(size: Chrome.isMac ? 13.5 : 15, design: .serif), prompt: "What happens in the frame")
                    field("Notes", text: session.binding(\.notes), field: .notes,
                          font: .system(size: Chrome.isMac ? 12.5 : 14), prompt: "Camera, lens, sound, reminders…")
                    BoardAudioSection()
                    footer(board)
                }
                .padding(20)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: focus) { _, f in session.editingText = f != nil }
            .onChange(of: session.isStroking) { _, s in if s { focus = nil } }
            .onDisappear { session.editingText = false }
            .frame(width: 330)
            .glassEffect(.regular, in: .rect(cornerRadius: 30))
            .confirmationDialog("Delete board \(board.shot)?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete Board", role: .destructive) { session.deleteCurrentBoard() }
            } message: {
                Text("You can undo this.")
            }
        }
    }

    private func header(_ board: Board) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("SHOT")
                    .font(Theme.mono(10, weight: .semibold))
                    .tracking(2)
                    .opacity(0.5)
                Text(board.shot)
                    .font(.system(size: 40, weight: .bold, design: .monospaced))
                    .contentTransition(.numericText())
            }
            Spacer()
            Button {
                session.toggleNewShot()
            } label: {
                Label("New Shot", systemImage: "scissors")
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .foregroundStyle(board.newShot ? Color.white : .primary)
                    .background(Capsule().fill(board.newShot ? Theme.tally : Color.primary.opacity(0.08)))
                    // Only the fill changes: a short fade, not the toggle's spring, so the label
                    // and icon stay put as "New Shot" throughout.
                    .animation(.easeOut(duration: 0.15), value: board.newShot)
            }
            .buttonStyle(.plain)
            .help("Start a new shot at this board")
        }
    }

    private func field(_ title: String, text: Binding<String>, field: Field, font: Font, prompt: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
                .font(Theme.mono(10, weight: .semibold))
                .tracking(2)
                .opacity(0.5)
            editor(title, text: text, field: field, font: font, prompt: prompt)
                .focused($focus, equals: field)
                .focusEffectDisabled()
                // The Mac's text view keeps 5 pt of its own on each side.
                .padding(.horizontal, Chrome.isMac ? 5 : 12)
                .padding(.vertical, Chrome.isMac ? 8 : 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: Chrome.isMac ? 10 : 14, style: .continuous)
                    .fill(.primary.opacity(focus == field ? 0.07 : 0.04)))
                // The outline sits on the plate's own edge.
                .overlay(RoundedRectangle(cornerRadius: Chrome.isMac ? 10 : 14, style: .continuous)
                    .strokeBorder(focus == field ? Theme.tally.opacity(0.6) : .clear, lineWidth: Chrome.isMac ? 1 : 1.5))
                .contentShape(.rect)
                .onTapGesture { focus = field }
                .animation(Theme.snap, value: focus)
        }
    }

    /// The text itself. On the Mac a text field ends editing on Return, so the boxes are text
    /// views there, growing with their text (two to eight lines, then scrolling): Return starts
    /// a new line. The iPad's vertical text field already does.
    @ViewBuilder
    private func editor(_ title: String, text: Binding<String>, field: Field, font: Font, prompt: String) -> some View {
        let value = text.wrappedValue
        #if os(macOS)
        // Hidden text sizes the box (a text view would take all the height offered): the text
        // or placeholder, never under two lines, up to eight. The editor lies over it.
        ZStack(alignment: .topLeading) {
            Text(value.isEmpty ? prompt : value + (value.hasSuffix("\n") ? " " : ""))
                .lineLimit(8)
            Text(" \n ")
        }
        .font(font)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 5)
        .hidden()
        .accessibilityHidden(true)
        .overlay(alignment: .topLeading) {
            if value.isEmpty {
                placeholder(prompt, font: font).padding(.horizontal, 5)
            }
        }
        .overlay {
            TextEditor(text: text)
                .textEditorStyle(.plain)
                .scrollContentBackground(.hidden)
                .scrollIndicators(.never)
                .font(font)
                .accessibilityLabel(title)
        }
        #else
        // The placeholder is drawn here rather than as the field's prompt, to keep it faint.
        TextField(title, text: text, prompt: Text(""), axis: .vertical)
            .overlay(alignment: .topLeading) {
                if value.isEmpty { placeholder(prompt, font: font) }
            }
            .textFieldStyle(.plain)
            .font(font)
            .lineLimit(2...8)
        #endif
    }

    private func placeholder(_ prompt: String, font: Font) -> some View {
        Text(prompt)
            .font(font)
            .foregroundStyle(.primary.opacity(0.28))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func footer(_ board: Board) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label {
                    Text(String(format: "%.2f mi", board.lineMileage / 5280))
                        .contentTransition(.numericText(value: board.lineMileage))
                } icon: {
                    Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                }
                .help("Line mileage: how far your pencil has travelled on this board")
                Spacer()
                if board.lastEdited > 0 {
                    Text(Date(timeIntervalSince1970: board.lastEdited / 1000), style: .relative)
                        + Text(" ago")
                }
            }
            .font(Theme.mono(11))
            .opacity(0.55)

            HStack(spacing: 10) {
                Button {
                    Task { await session.duplicateBoard() }
                } label: {
                    Label("Duplicate", systemImage: "plus.square.on.square").frame(maxWidth: .infinity)
                }
                Button(role: .destructive) {
                    confirmDelete = true
                } label: {
                    Label("Delete", systemImage: "trash").frame(maxWidth: .infinity)
                }
                .disabled(session.boards.count < 2)
            }
            .buttonStyle(.glass)
            .controlSize(.large)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        }
    }
}

/// Drag left/right to set a board's duration; snaps to whole frames, ticks every quarter second.
struct DurationScrubber: View {
    @Environment(ProjectSession.self) private var session
    @State private var dragStart: Double?

    var body: some View {
        let board = session.currentBoard
        let ms = board.map { session.file.duration(of: $0) } ?? 0
        let explicit = board?.duration != nil
        let frames = Int((ms / 1000 * session.file.fps).rounded())

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("DURATION")
                    .font(Theme.mono(10, weight: .semibold))
                    .tracking(2)
                    .opacity(0.5)
                Spacer()
                if explicit {
                    Button("Default") { session.updateBoard { $0.duration = nil } }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.tally)
                }
            }
            HStack(alignment: .lastTextBaseline, spacing: 8) {
                Text(String(format: "%.2fs", ms / 1000))
                    .font(.system(size: 30, weight: .semibold, design: .monospaced))
                    .contentTransition(.numericText(value: ms))
                Text("\(frames) fr")
                    .font(Theme.mono(12))
                    .opacity(0.5)
            }
            Canvas { ctx, size in
                // A tape-measure: ticks every 250 ms, scrolling with the value.
                let pxPerSecond: CGFloat = 80
                let offset = CGFloat(ms / 1000) * pxPerSecond
                let start = Int(((offset - size.width / 2) / (pxPerSecond / 4)).rounded(.down))
                let end = Int(((offset + size.width / 2) / (pxPerSecond / 4)).rounded(.up))
                for i in max(0, start)...max(0, end) {
                    let x = CGFloat(i) * pxPerSecond / 4 - offset + size.width / 2
                    let major = i % 4 == 0
                    let h: CGFloat = major ? 18 : 9
                    ctx.fill(Path(CGRect(x: x - 0.75, y: size.height - h, width: 1.5, height: h)),
                             with: .color(.primary.opacity(major ? 0.5 : 0.25)))
                    if major {
                        ctx.draw(Text("\(i / 4)s").font(Theme.mono(9)).foregroundStyle(.secondary),
                                 at: CGPoint(x: x, y: 6))
                    }
                }
                ctx.fill(Path(roundedRect: CGRect(x: size.width / 2 - 1.5, y: 0, width: 3, height: size.height), cornerRadius: 1.5),
                         with: .color(Theme.tally))
            }
            .frame(height: 40)
            .background(RoundedRectangle(cornerRadius: 10).fill(.primary.opacity(0.04)))
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { g in
                        if dragStart == nil { dragStart = ms }
                        let frameMs = 1000 / session.file.fps
                        let raw = (dragStart ?? ms) - Double(g.translation.width) / 80 * 1000
                        let snapped = max(frameMs, (raw / frameMs).rounded() * frameMs)
                        session.updateBoard { $0.duration = snapped }
                    }
                    .onEnded { _ in dragStart = nil }
            )
            .sensoryFeedback(.selection, trigger: Int(ms / 250))
            .accessibilityElement()
            .accessibilityLabel("Duration")
            .accessibilityValue(String(format: "%.2f seconds", ms / 1000))
            .accessibilityAdjustableAction { dir in
                session.updateBoard { $0.duration = max(100, ms + (dir == .increment ? 250 : -250)) }
            }
        }
    }
}
