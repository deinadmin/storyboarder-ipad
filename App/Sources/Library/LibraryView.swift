import SwiftUI
import StoryboardKit

/// The lobby: projects as lit film frames in a dark screening room.
struct LibraryView: View {
    @Environment(ProjectLibrary.self) private var library
    @Environment(AppActions.self) private var actions
    var namespace: Namespace.ID
    var open: (ProjectLibrary.Entry) -> Void

    @State private var pendingDelete: ProjectLibrary.Entry?
    @State private var renaming: ProjectLibrary.Entry?
    @State private var newName = ""
    @State private var printing: ProjectLibrary.Entry?
    @State private var sharing: SharedFiles?
    /// What's being prepared (packing, rendering), shown while it runs.
    @State private var working: String?
    @State private var failure: String?
    /// The New Project page zooms out of its button.
    static let newProjectSource = "new-project"
    @State private var focusTint: Color = Theme.tally
    #if os(macOS)
    @State private var search = ""
    @State private var selected: URL?
    #endif

    private var shownEntries: [ProjectLibrary.Entry] {
        #if os(macOS)
        let q = search.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return library.entries }
        return library.entries.filter { $0.name.localizedCaseInsensitiveContains(q) || ($0.script.map { _ in "script".contains(q.lowercased()) } ?? false) }
        #else
        return library.entries
        #endif
    }

    var body: some View {
        @Bindable var actions = actions
        ZStack {
            RoomBackground(dim: RoomLevel.library, tint: focusTint)
            ScrollView {
                VStack(alignment: .leading, spacing: 36) {
                    header
                    if library.entries.isEmpty && !library.isLoading {
                        emptyState
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 300, maximum: 440), spacing: 32, alignment: .top)], spacing: 40) {
                            ForEach(shownEntries) { entry in
                                card(entry)
                                    .contextMenu { menu(for: entry) }
                                    .transition(.scale(scale: 0.9).combined(with: .opacity))
                            }
                        }
                    }
                }
                .padding(.horizontal, 44)
                .padding(.vertical, 36)
            }
            .scrollIndicators(.hidden)
        }
        .hiddenNavigationBar()
        #if os(macOS)
        .toolbar {
            ToolbarSpacer(.flexible)
            ToolbarItemGroup(placement: .automatic) {
                Button { actions.showOpen = true } label: {
                    Label("Open", systemImage: "folder")
                }
                .help("Open a Script or Project (⌘O)")
                Button { actions.showNewProject = true } label: {
                    Label("New Project", systemImage: "plus")
                }
                .help("New Project (⌘N)")
            }
        }
        .searchable(text: $search, placement: .toolbar, prompt: "Search Projects")
        .onKeyPress(.return) {
            guard let url = selected, let entry = library.entries.first(where: { $0.folderURL == url }) else { return .ignored }
            open(entry); return .handled
        }
        .onKeyPress(.delete, phases: .down) { press in
            guard press.modifiers.contains(.command), let url = selected,
                  let entry = library.entries.first(where: { $0.folderURL == url }) else { return .ignored }
            pendingDelete = entry; return .handled
        }
        .onKeyPress(.escape) { selected = nil; return .handled }
        .focusable()
        .focusEffectDisabled()
        #endif
        .task { await library.refresh() }
        .refreshable { await library.refresh() }
        .cover(isPresented: $actions.showNewProject, minWidth: 760, minHeight: 560) {
            NewProjectSheet(openScript: {
                actions.showNewProject = false
                Task { try? await Task.sleep(for: .milliseconds(550)); actions.showOpen = true }
            }) { entry in
                actions.showNewProject = false
                Task { try? await Task.sleep(for: .milliseconds(550)); open(entry) }
            }
            .zoomTransition(sourceID: Self.newProjectSource, in: namespace)
        }
        .projectImporter(isPresented: $actions.showOpen, onOpen: open)
        .sheet(isPresented: $actions.showSettings) { SettingsView() }
        .overlay(alignment: .bottom) {
            if let working {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(working).font(.callout.weight(.medium))
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .glassEffect(.regular, in: .capsule)
                .padding(.bottom, 28)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(Theme.snap, value: working)
        .alert("Rename Project", isPresented: .init(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { if let entry = renaming { rename(entry) } }
        }
        .alert("Something Went Wrong", isPresented: .init(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
        .sheet(item: $sharing) { files in
            ShareSheet(urls: files.urls).presentationDetents([.medium, .large])
        }
        .cover(item: $printing) { entry in
            PDFExportView(load: {
                await Task.detached(priority: .userInitiated) { PDFProjectSource.load(entry) }.value
            }) { printing = nil }
        }
        .confirmationDialog(deleteTitle, isPresented: .init(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }), titleVisibility: .visible) {
            if let entry = pendingDelete {
                Button(entry.isExternal ? "Remove from Library" : "Delete Project", role: .destructive) { library.delete(entry) }
            }
        } message: {
            if let entry = pendingDelete, !entry.isExternal {
                Text(Chrome.isMac ? "“\(entry.name)” and all of its drawings will be moved to the Trash."
                                  : "“\(entry.name)” and all of its drawings will be deleted from this iPad.")
            }
        }
    }

    private var deleteTitle: String {
        guard let entry = pendingDelete else { return "" }
        return entry.isExternal ? "Remove “\(entry.name)”?" : "Delete “\(entry.name)”?"
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center) {
                Text("Storyboarder")
                    .font(Theme.title(54))
                    .foregroundStyle(.primary)
                Spacer()
                #if os(iOS)
                GlassEffectContainer(spacing: 12) {
                    HStack(spacing: 12) {
                        Button { actions.showSettings = true } label: {
                            Image(systemName: "gearshape")
                                .frame(height: 22)
                        }
                        .buttonStyle(.glass)
                        .accessibilityLabel("Settings")
                        .help("Settings")
                        Button { actions.showOpen = true } label: {
                            Label("Open", systemImage: "folder")
                                .padding(.horizontal, 6)
                        }
                        .buttonStyle(.glass)
                        Button { actions.showNewProject = true } label: {
                            Label("New Project", systemImage: "plus")
                                .padding(.horizontal, 6)
                        }
                        .buttonStyle(.glassProminent)
                        .matchedTransitionSource(id: Self.newProjectSource, in: namespace)
                    }
                    .controlSize(.large)
                }
                #endif
            }
            Text(library.entries.count == 1 ? "1 PROJECT" : "\(library.entries.count) PROJECTS")
                .font(Theme.mono(12, weight: .semibold))
                .tracking(2)
                .foregroundStyle(Color.primary.opacity(0.45))
                .contentTransition(.numericText())
        }
    }

    private var emptyState: some View {
        VStack(spacing: 18) {
            Image(systemName: "film.stack")
                .font(.system(size: 64, weight: .thin))
                .symbolEffect(.breathe)
            Text("Every film starts with a first frame.")
                .font(Theme.title(26))
            Text("Create a project, open a Storyboarder project from Files, or open a Fountain screenplay to storyboard it scene by scene.")
                .multilineTextAlignment(.center)
                .foregroundStyle(Color.primary.opacity(0.55))
        }
        .foregroundStyle(.primary)
        .frame(maxWidth: .infinity)
        .padding(.top, 120)
    }

    @ViewBuilder
    private func menu(for entry: ProjectLibrary.Entry) -> some View {
        Button("Open", systemImage: "arrow.up.right.square") { open(entry) }
        Divider()
        if !entry.isExternal {
            Button("Rename…", systemImage: "pencil") {
                newName = entry.name
                renaming = entry
            }
        }
        Button("Duplicate", systemImage: "plus.square.on.square") {
            run("Duplicating…") { try ProjectActions.duplicate(entry) }
        }
        Button(Chrome.isMac ? "Show in Finder" : "Show in Files", systemImage: "folder") { ProjectActions.showInFiles(entry) }
        Divider()
        Button("Share…", systemImage: "square.and.arrow.up") {
            share("Packing “\(entry.name)”…") { [try ProjectActions.archive(entry)] }
        }
        Menu("Export", systemImage: "arrow.up.doc") {
            Button("PDF & Print…", systemImage: "printer") { printing = entry }
            Button("Board Images", systemImage: "photo.on.rectangle.angled") {
                share("Rendering boards…") { try ProjectActions.boardImages(entry) }
            }
            if let script = entry.script {
                Button("Screenplay (Fountain)", systemImage: "text.page") {
                    sharing = SharedFiles(urls: [script.scriptURL])
                }
            }
        }
        Divider()
        Button(entry.isExternal ? "Remove from Library" : "Delete", systemImage: "trash", role: .destructive) {
            pendingDelete = entry
        }
    }

    /// A project card. iPad: tap opens. Mac: click selects, double-click (or Return) opens.
    @ViewBuilder private func card(_ entry: ProjectLibrary.Entry) -> some View {
        let c = ProjectCard(entry: entry, namespace: namespace, onTint: { focusTint = $0 })
        #if os(macOS)
        c
            .background {
                // Finder's selection: a soft plate behind the whole card.
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.accentColor.opacity(selected == entry.folderURL ? 0.22 : 0))
                    .padding(-12)
                    .animation(.easeOut(duration: 0.12), value: selected)
            }
            .onTapGesture(count: 2) { open(entry) }
            .simultaneousGesture(TapGesture().onEnded { selected = entry.folderURL })
        #else
        c.onTapGesture { open(entry) }
        #endif
    }

    private func rename(_ entry: ProjectLibrary.Entry) {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != entry.name else { return }
        run(nil) { try ProjectActions.rename(entry, to: name) }
    }

    /// Runs file work off the main thread, then reloads the library.
    private func run(_ label: String?, _ work: @escaping @Sendable () throws -> Void) {
        working = label
        Task {
            do { try await Task.detached(priority: .userInitiated) { try work() }.value }
            catch { failure = error.localizedDescription }
            working = nil
            await library.refresh()
        }
    }

    /// Prepares files off the main thread, then offers them in the share sheet.
    private func share(_ label: String, _ make: @escaping @Sendable () throws -> [URL]) {
        working = label
        Task {
            do { sharing = SharedFiles(urls: try await Task.detached(priority: .userInitiated) { try make() }.value) }
            catch { failure = error.localizedDescription }
            working = nil
        }
    }
}

/// Files handed to the share sheet.
struct SharedFiles: Identifiable {
    let id = UUID()
    var urls: [URL]
}

/// A project, presented as a lit film frame. Tilts toward the pointer.
struct ProjectCard: View {
    let entry: ProjectLibrary.Entry
    var namespace: Namespace.ID
    var onTint: (Color) -> Void
    @State private var poster: CGImage?
    @State private var tilt: CGSize = .zero
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            FilmFrame {
                ZStack {
                    Color.black
                    if poster == nil, let script = entry.script {
                        ScriptTitlePage(title: entry.name, scenes: script.sceneCount)
                    }
                    if let poster {
                        Image(decorative: poster, scale: 1)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .transition(.opacity.combined(with: .scale(scale: 1.04)))
                    }
                }
            }
            .matchedTransitionSource(id: entry.id, in: namespace) { src in
                src.clipShape(.rect(cornerRadius: 14))
            }
            .rotation3DEffect(.degrees(tilt.width), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
            .rotation3DEffect(.degrees(-tilt.height), axis: (x: 1, y: 0, z: 0), perspective: 0.6)
            .shadow(color: .white.opacity(hovering ? 0.16 : 0.06), radius: hovering ? 40 : 24)
            .onContinuousHover { phase in
                switch phase {
                case .active(let p):
                    hovering = true
                    withAnimation(.interactiveSpring) {
                        tilt = CGSize(width: (p.x / 400 - 0.5) * 8, height: (p.y / 220 - 0.5) * 6)
                    }
                case .ended:
                    hovering = false
                    withAnimation(Theme.snap) { tilt = .zero }
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                if let script = entry.script, !script.sceneColors.isEmpty {
                    SceneRibbon(colors: script.sceneColors)
                        .padding(.bottom, 4)
                }
                HStack(spacing: 8) {
                    Text(entry.name)
                        .font(Theme.title(22))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if entry.isExternal {
                        Image(systemName: "externaldrive.connected.to.line.below")
                            .font(.caption)
                            .foregroundStyle(Color.primary.opacity(0.4))
                            .help("Opened from Files")
                    }
                }
                Text(subtitle)
                    .font(Theme.mono(11))
                    .tracking(0.5)
                    .foregroundStyle(Color.primary.opacity(0.5))
            }
            .padding(.horizontal, 4)
        }
        .contentShape(.rect)
        .pointerHighlight()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(entry.name), \(subtitle)")
        .accessibilityAddTraits(.isButton)
        .task(id: entry.modified) {
            let e = entry
            let image = await Task.detached(priority: .userInitiated) { () -> CGImage? in
                guard let board = e.firstBoard else { return nil }
                return BoardRenderer.preview(board: board, store: e.store, aspectRatio: e.aspectRatio, maxPixel: 900)
            }.value
            withAnimation(.easeOut(duration: 0.4)) { poster = image }
        }
        .onChange(of: hovering) { _, isHovering in
            guard isHovering, let poster else { return }
            let avg = BoardRenderer.averageColor(of: poster)
            onTint(Color(rgb: (pow(avg.r, 3), pow(avg.g, 3), pow(avg.b, 3))))
        }
    }

    private var subtitle: String {
        if let script = entry.script {
            let scenes = script.sceneCount == 1 ? "1 SCENE" : "\(script.sceneCount) SCENES"
            let boards = entry.boardCount == 1 ? "1 BOARD" : "\(entry.boardCount) BOARDS"
            return "SCRIPT · \(scenes) · \(boards) · ~\(Timing.format(ms: entry.duration))"
        }
        let boards = entry.boardCount == 1 ? "1 BOARD" : "\(entry.boardCount) BOARDS"
        let shots = entry.shotCount == 1 ? "1 SHOT" : "\(entry.shotCount) SHOTS"
        return "\(boards) · \(shots) · \(Timing.format(ms: entry.duration)) · \(ratioLabel(entry.aspectRatio))"
    }
}

func ratioLabel(_ ar: Double) -> String {
    if abs(ar - 16.0 / 9.0) < 0.01 { return "16:9" }
    if abs(ar - 9.0 / 16.0) < 0.01 { return "9:16" }
    if abs(ar - 4.0 / 3.0) < 0.01 { return "4:3" }
    if abs(ar - 1) < 0.01 { return "1:1" }
    return String(format: "%.2f:1", ar)
}

/// Film-stock framing: black stock, sprocket holes, a cinema-letterboxed picture.
struct FilmFrame<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            SprocketEdge(color: .white.opacity(0.18))
            content
                .aspectRatio(1.85, contentMode: .fit)
                .clipShape(.rect(cornerRadius: 3))
                .padding(.horizontal, 10)
            SprocketEdge(color: .white.opacity(0.18))
        }
        .padding(.vertical, 2)
        .background(Color(white: 0.06), in: .rect(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.08)))
    }
}

/// A screenplay project that has no drawings yet: its title page.
private struct ScriptTitlePage: View {
    var title: String
    var scenes: Int

    var body: some View {
        ZStack {
            Color(white: 0.97)
            VStack(spacing: 10) {
                Text(title.uppercased())
                    .font(.system(size: 17, weight: .bold, design: .monospaced))
                    .multilineTextAlignment(.center)
                Text("\(scenes) SCENES")
                    .font(.system(size: 10, design: .monospaced))
                    .opacity(0.5)
            }
            .foregroundStyle(.black.opacity(0.8))
            .padding(24)
        }
    }
}

/// One thin bar per scene in its location color: the shape of the script at a glance.
struct SceneRibbon: View {
    var colors: [Int]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(colors.prefix(80).enumerated()), id: \.offset) { _, c in
                Capsule().fill(SceneColor.color(c)).frame(height: 5)
            }
        }
        .accessibilityHidden(true)
    }
}
