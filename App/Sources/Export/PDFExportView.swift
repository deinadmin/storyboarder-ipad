import SwiftUI
import UIKit
import StoryboardKit
import ExportKit

/// What the PDF needs from the open project: every scene of a script (the open one live,
/// the rest from disk), or the one storyboard.
@MainActor
enum PDFProjectSource {
    static func make(session: ProjectSession, script: ScriptSession?) -> (project: PDFProject, root: URL) {
        guard let script else {
            let scene = PDFProject.Scene(title: session.store.name, file: session.file, store: session.store)
            return (PDFProject(title: nil, scenes: [scene], baseName: session.store.name), session.store.folderURL)
        }
        var scenes: [PDFProject.Scene] = []
        for scene in script.script.scenes {
            if let open = script.scene, script.script.scenes.indices.contains(script.sceneIndex),
               script.script.scenes[script.sceneIndex].sceneID == scene.sceneID {
                scenes.append(.init(title: scene.slugline, file: open.file, store: open.store))
                continue
            }
            // Scenes nobody has storyboarded yet have no boards to print (desktop stops with an error).
            guard let folder = script.project.existingFolder(for: scene),
                  let url = ProjectStore.sceneFile(inFolder: folder),
                  let data = try? Data(contentsOf: url),
                  let file = try? ProjectFile.decode(data), !file.boards.isEmpty else { continue }
            scenes.append(.init(title: scene.slugline, file: file, store: ProjectStore(folderURL: folder, sceneURL: url)))
        }
        let scriptURL = script.project.scriptURL
        let baseName = scenes.count > 1
            ? scriptURL.deletingPathExtension().lastPathComponent
            : (scenes.first?.store.name ?? scriptURL.deletingPathExtension().lastPathComponent)
        return (PDFProject(title: script.script.title, scenes: scenes, baseName: baseName), scriptURL.deletingLastPathComponent())
    }
}

extension PDFProjectSource {
    /// A project in the library, read from disk: its one storyboard, or every storyboarded
    /// scene of its script.
    nonisolated static func load(_ entry: ProjectLibrary.Entry) -> (project: PDFProject, root: URL)? {
        guard let info = entry.script else {
            guard let data = try? Data(contentsOf: entry.sceneURL), let file = try? ProjectFile.decode(data) else { return nil }
            let store = ProjectStore(folderURL: entry.folderURL, sceneURL: entry.sceneURL)
            return (PDFProject(title: nil, scenes: [.init(title: store.name, file: file, store: store)], baseName: store.name),
                    entry.folderURL)
        }
        guard let text = try? String(contentsOf: info.scriptURL, encoding: .utf8) else { return nil }
        let project = ScriptProject(scriptURL: info.scriptURL)
        let script = Script.parse(text, fallbackTitle: info.scriptURL.deletingPathExtension().lastPathComponent)
        var scenes: [PDFProject.Scene] = []
        for scene in script.scenes {
            guard let folder = project.existingFolder(for: scene),
                  let url = ProjectStore.sceneFile(inFolder: folder),
                  let data = try? Data(contentsOf: url),
                  let file = try? ProjectFile.decode(data), !file.boards.isEmpty else { continue }
            scenes.append(.init(title: scene.slugline, file: file, store: ProjectStore(folderURL: folder, sceneURL: url)))
        }
        let baseName = scenes.count > 1
            ? info.scriptURL.deletingPathExtension().lastPathComponent
            : (scenes.first?.store.name ?? info.scriptURL.deletingPathExtension().lastPathComponent)
        return (PDFProject(title: script.title, scenes: scenes, baseName: baseName), entry.folderURL)
    }
}

/// Desktop's Print window: a live preview of one page, and Preset, Paper Size, Layout, Header
/// and Boards settings, remembered between uses. Prints, or saves into the project's
/// `exports` folder and offers to share.
struct PDFExportView: View {
    /// Gathers the project to print: from the open workspace, or from disk for the library.
    var load: @MainActor () async -> (project: PDFProject, root: URL)?
    var close: () -> Void

    @State private var config: PDFExportConfig = Self.loadConfig()
    @State private var project: PDFProject?
    @State private var root: URL?
    @State private var pageCount = 1
    /// The page the pager rests on; `nil` only mid-scroll between pages.
    @State private var page: Int? = 0
    /// Rendered pages, each tagged with the settings it was drawn with so a stale one stays
    /// on screen (dimmed) until its replacement is ready.
    @State private var previews: [Int: RenderedPage] = [:]
    @State private var renderTask: Task<Void, Never>?
    @State private var busy = false
    @State private var shareURL: URL?
    @State private var exportError: String?

    private static let prefsKey = "printProjectState"

    var body: some View {
        HStack(spacing: 0) {
            previewPane
            Divider().opacity(0.4)
            settingsPane
                .frame(width: 380)
        }
        .background { RoomBackground(dim: RoomLevel.library) }
        .task {
            guard let made = await load() else { exportError = "The project couldn’t be read."; return }
            project = made.project
            root = made.root
            scheduleRender()
        }
        .onChange(of: config) { _, new in
            Self.saveConfig(new)
            scheduleRender()
        }
        .onChange(of: page) { scheduleRender() }
        .sheet(item: $shareURL) { url in
            ShareSheet(url: url).presentationDetents([.medium, .large])
        }
        .alert("Couldn’t Export the PDF", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(exportError ?? "")
        }
    }

    // MARK: Preview

    private var previewPane: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Close", systemImage: "xmark", action: close)
                    .labelStyle(.iconOnly)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 44, height: 44)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .keyboardShortcut(.cancelAction)
                Spacer()
            }
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(0..<pageCount, id: \.self) { index in
                        pageView(index)
                            .containerRelativeFrame(.horizontal)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $page)
            .scrollIndicators(.hidden)
            pagination
        }
        .padding([.horizontal, .bottom], 24)
        .padding(.top, 13)   // level with the workspace's back button
        .frame(maxWidth: .infinity)
    }

    private func pageView(_ index: Int) -> some View {
        let rendered = previews[index]
        let stale = rendered?.config != config
        return GeometryReader { geo in
            let size = config.pageSize
            let fit = min(geo.size.width / size.width, geo.size.height / size.height)
            ZStack {
                Rectangle().fill(.white)
                if let image = rendered?.image {
                    Image(uiImage: image).resizable().interpolation(.high)
                        .transition(.opacity)
                }
            }
            .frame(width: size.width * fit, height: size.height * fit)
            .shadow(color: .black.opacity(0.18), radius: 18, y: 8)
            .opacity(stale ? 0.85 : 1)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.easeInOut(duration: 0.2), value: stale)
            .animation(.spring(duration: 0.45, bounce: 0.2), value: config.orientation)
        }
        .padding(.horizontal, 30)
        .padding(.top, 40)
        .padding(.bottom, 44)   // room for the (downward-offset) shadow inside the scroll view's clip
    }

    private var pagination: some View {
        HStack(spacing: 18) {
            Button("Previous", systemImage: "chevron.left") { step(-1) }
                .opacity(pageCount > 1 ? 1 : 0)
                .keyboardShortcut(.leftArrow, modifiers: [])
            Text("Page \((page ?? 0) + 1) / \(pageCount)")
                .font(Theme.mono(13))
                .monospacedDigit()
                .contentTransition(.numericText())
            Button("Next", systemImage: "chevron.right") { step(1) }
                .opacity(pageCount > 1 ? 1 : 0)
                .keyboardShortcut(.rightArrow, modifiers: [])
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.glass)
    }

    /// Desktop wraps around at either end.
    private func step(_ delta: Int) {
        guard pageCount > 0 else { return }
        let current = page ?? 0
        withAnimation(.smooth(duration: 0.4)) { page = (current + delta + pageCount) % pageCount }
    }

    private struct RenderedPage {
        var image: PlatformImage?
        var config: PDFExportConfig
    }

    /// Restarts rendering for the current settings: the page on screen first, then its neighbours
    /// so a swipe lands on a finished page.
    private func scheduleRender() {
        renderTask?.cancel()
        renderTask = Task { await render() }
    }

    private func render() async {
        guard let project else { return }
        let config = config
        let count = max(1, PDFExporter.pageCount(project, config: config))
        if count != pageCount {
            pageCount = count
            previews = previews.filter { $0.key < count }
        }
        if (page ?? 0) > count - 1 { page = count - 1 }
        guard let current = page else { return }
        for index in [current, current + 1, current - 1] where (0..<count).contains(index) {
            if previews[index]?.config == config { continue }
            let image = await Task.detached(priority: .userInitiated) { () -> PlatformImage? in
                let data = PDFExporter.generate(project, config: config, pages: index...index)
                return Self.image(ofFirstPage: data, scale: 2.5)
            }.value
            guard !Task.isCancelled, config == self.config else { return }   // superseded
            withAnimation(.easeOut(duration: 0.15)) { previews[index] = RenderedPage(image: image, config: config) }
        }
    }

    nonisolated private static func image(ofFirstPage data: Data, scale: CGFloat) -> PlatformImage? {
        guard let provider = CGDataProvider(data: data as CFData), let doc = CGPDFDocument(provider),
              let page = doc.page(at: 1) else { return nil }
        let box = page.getBoxRect(.mediaBox)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        return UIGraphicsImageRenderer(size: box.size, format: format).image { r in
            PlatformColor.white.setFill()
            r.fill(CGRect(origin: .zero, size: box.size))
            let ctx = r.cgContext
            ctx.translateBy(x: 0, y: box.height)
            ctx.scaleBy(x: 1, y: -1)
            ctx.drawPDFPage(page)
        }
    }

    // MARK: Settings

    private var settingsPane: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    Text("Start from a Preset, then adjust Layout, Header, and Boards settings to customize.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Picker("Preset", selection: presetBinding) {
                        Text("(Customized)").tag(String?.none)
                        ForEach(PDFExportConfig.presets) { preset in
                            Text(preset.title).tag(Optional(preset.id))
                        }
                    }
                } header: {
                    Text("Print").font(Theme.title(26)).foregroundStyle(.primary).textCase(nil)
                        .padding(.bottom, 4)
                }

                Section("Paper Size") {
                    Picker("Paper Size", selection: $config.paperSizeKey) {
                        Text("A4").tag(PDFExportConfig.PaperSize.a4)
                        Text("Letter").tag(PDFExportConfig.PaperSize.letter)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }

                Section("Layout") {
                    Picker("Orientation", selection: $config.orientation) {
                        Label("Landscape", systemImage: "rectangle").tag(PDFExportConfig.Orientation.landscape)
                        Label("Portrait", systemImage: "rectangle.portrait").tag(PDFExportConfig.Orientation.portrait)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    HStack {
                        Text("Grid")
                        Spacer()
                        Picker("Across", selection: gridBinding(0)) {
                            ForEach(Array(PDFExportConfig.gridRange), id: \.self) { Text("\($0)").tag($0) }
                        }
                        .labelsHidden()
                        Text("×").foregroundStyle(.secondary)
                        Picker("Down", selection: gridBinding(1)) {
                            ForEach(Array(PDFExportConfig.gridRange), id: \.self) { Text("\($0)").tag($0) }
                        }
                        .labelsHidden()
                    }
                }

                Section("Header") {
                    Toggle("Boards", isOn: $config.header.stats.boards)
                    Toggle("Shots", isOn: $config.header.stats.shots)
                    Toggle("Duration", isOn: $config.header.stats.sceneDuration)
                    Toggle("Aspect Ratio", isOn: $config.header.stats.aspectRatio)
                    Toggle("Date", isOn: $config.header.stats.dateExported)
                }

                Section("Boards") {
                    Toggle("Shot Number", isOn: $config.enableShotNumber)
                    Toggle("Dialogue", isOn: $config.enableDialogue)
                    Toggle("Action", isOn: $config.enableAction)
                    Toggle("Notes", isOn: $config.enableNotes)
                    Picker("Time", selection: $config.boardTimeDisplay) {
                        Text("None").tag(PDFExportConfig.TimeDisplay.none)
                        Text("Duration").tag(PDFExportConfig.TimeDisplay.duration)
                        Text("In Scene").tag(PDFExportConfig.TimeDisplay.sceneTime)
                    }
                    Picker("Place Text", selection: $config.direction) {
                        Text("Below").tag(PDFExportConfig.Direction.column)
                        Text("Right").tag(PDFExportConfig.Direction.row)
                    }
                    Picker("Text Size", selection: $config.boardTextSize) {
                        ForEach(Array(PDFExportConfig.textSizeRange), id: \.self) { Text("\($0)").tag($0) }
                    }
                    Picker("Border", selection: $config.boardBorderStyle) {
                        Text("Image & Text").tag(PDFExportConfig.BorderStyle.full)
                        Text("Image Only").tag(PDFExportConfig.BorderStyle.minimal)
                    }
                }

                Section {
                    Toggle("Hide Watermark", isOn: $config.hideWatermark)
                } footer: {
                    Text("Leaves “Storyboarder by wonder unit” off the bottom of every page.")
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .scrollEdgeEffectStyle(.soft, for: .bottom)
            .safeAreaBar(edge: .bottom) { actionButtons }
        }
    }

    /// Floats over the bottom of the settings; the bar insets the form so its last section
    /// scrolls clear, and the soft edge effect blurs what passes beneath.
    private var actionButtons: some View {
        HStack(spacing: 12) {
            Button {
                Task { await printPDF() }
            } label: {
                Label("Print…", systemImage: "printer")
                    .frame(maxWidth: .infinity, minHeight: Self.actionLabelHeight)
            }
            .buttonStyle(.glass)
            .keyboardShortcut("p", modifiers: .command)
            Button {
                Task { await exportPDF() }
            } label: {
                Label("Export PDF", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity, minHeight: Self.actionLabelHeight)
            }
            .buttonStyle(.glassProminent)
            .keyboardShortcut(.defaultAction)
        }
        .controlSize(.large)
        .disabled(project == nil || busy)
        .padding(.horizontal, 20)
        .padding(.bottom, 20)
        .padding(.top, 8)
    }

    /// Same for both buttons, whatever their symbols' heights, so the two read as one row.
    private static let actionLabelHeight: CGFloat = 30

    private var presetBinding: Binding<String?> {
        Binding(get: { config.matchingPreset?.id },
                set: { id in
                    guard let id, let preset = PDFExportConfig.presets.first(where: { $0.id == id }) else { return }
                    config.apply(preset)
                })
    }

    private func gridBinding(_ i: Int) -> Binding<Int> {
        Binding(get: { config.gridDim[i] }, set: { config.gridDim[i] = $0 })
    }

    // MARK: Output

    private func fullPDF() async -> Data? {
        guard let project else { return nil }
        let config = config
        return await Task.detached(priority: .userInitiated) { PDFExporter.generate(project, config: config) }.value
    }

    private func exportPDF() async {
        guard let project, let root else { return }
        busy = true
        defer { busy = false }
        guard let data = await fullPDF() else { return }
        let url = root.appending(path: "exports", directoryHint: .isDirectory)
            .appending(path: PDFExporter.exportFilename(project))
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            shareURL = url
        } catch {
            exportError = error.localizedDescription
        }
    }

    private func printPDF() async {
        guard let project else { return }
        busy = true
        defer { busy = false }
        guard let data = await fullPDF() else { return }
        let info = UIPrintInfo.printInfo()
        info.jobName = project.baseName
        info.outputType = .general
        info.orientation = config.orientation == .landscape ? .landscape : .portrait
        let controller = UIPrintInteractionController.shared
        controller.printInfo = info
        controller.printingItem = data
        PaperMatcher.shared.pageSize = config.pageSize
        controller.delegate = PaperMatcher.shared
        controller.present(animated: true)
    }

    // MARK: Remembered settings (desktop prefs `printProjectState`)

    private static func loadConfig() -> PDFExportConfig {
        guard let data = UserDefaults.standard.data(forKey: prefsKey),
              let config = try? JSONDecoder().decode(PDFExportConfig.self, from: data) else { return .initial }
        return config
    }

    private static func saveConfig(_ config: PDFExportConfig) {
        if let data = try? JSONEncoder().encode(config) { UserDefaults.standard.set(data, forKey: prefsKey) }
    }
}

/// Asks the printer for paper matching the PDF's pages (A4 or Letter, either way round), as
/// desktop passes its paper size to the print job.
final class PaperMatcher: NSObject, UIPrintInteractionControllerDelegate {
    static let shared = PaperMatcher()
    var pageSize = CGSize(width: 612, height: 792)

    func printInteractionController(_ controller: UIPrintInteractionController, choosePaper paperList: [UIPrintPaper]) -> UIPrintPaper {
        let portrait = CGSize(width: min(pageSize.width, pageSize.height), height: max(pageSize.width, pageSize.height))
        return UIPrintPaper.bestPaper(forPageSize: portrait, withPapersFrom: paperList)
    }
}

extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}

/// The system share sheet for saved files.
struct ShareSheet: UIViewControllerRepresentable {
    var urls: [URL]
    init(url: URL) { urls = [url] }
    init(urls: [URL]) { self.urls = urls }
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: urls, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
