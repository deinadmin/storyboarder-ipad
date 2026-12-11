import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import StoryboardKit

/// What to bring in, asked for by the Import button or the File › Import menu.
struct ImportRequest: Equatable {
    enum Target { case newBoards, reference }
    var target: Target
    var photos: Bool
}

/// Pictures in, boards across: import images as new boards or as the reference layer.
/// Copy and paste of boards live in the Edit menu.
struct ImportMenu: View {
    @Environment(ProjectSession.self) private var session
    @Environment(ScriptSession.self) private var script: ScriptSession?
    var ink: Color = .primary

    var body: some View {
        Menu {
            Section("Import Images as New Boards") {
                Button("From Photos…", systemImage: "photo.on.rectangle") { open(.newBoards, photos: true) }
                Button("From Files…", systemImage: "folder") { open(.newBoards, photos: false) }
            }
            Section("Reference Layer") {
                Button("Replace with Photo…", systemImage: "photo") { open(.reference, photos: true) }
                Button("Replace with File…", systemImage: "doc") { open(.reference, photos: false) }
            }
            Section("Script") {
                if script == nil {
                    Button("Add Fountain Script…", systemImage: "doc.text") { session.scriptImportRequested = true }
                } else {
                    Button("Update Script…", systemImage: "arrow.triangle.2.circlepath.doc.on.clipboard") { session.scriptImportRequested = true }
                }
            }
            Section {
                Button("Copy Board", systemImage: "doc.on.doc") { Task { await session.copyCurrentBoard() } }
                Button("Paste", systemImage: "doc.on.clipboard") { Task { await session.paste() } }
            }
        } label: {
            #if os(macOS)
            ToolbarGlyph(title: "Import", symbol: "square.and.arrow.down.on.square")
            #else
            ToolbarGlyph(title: "More Options", symbol: "ellipsis", ink: ink)
            #endif
        }
        .toolbarMenuChrome()
        .accessibilityLabel("More Options")
        .help("More Options")
    }

    private func open(_ target: ImportRequest.Target, photos: Bool) {
        session.importRequest = ImportRequest(target: target, photos: photos)
    }
}

/// Presents the photo and file pickers for `session.importRequest`, from the workspace itself so
/// the menu bar can ask for them in any mode.
struct ImportPresenter: ViewModifier {
    let session: ProjectSession
    @State private var picked: [PhotosPickerItem] = []
    @State private var target = ImportRequest.Target.newBoards

    func body(content: Content) -> some View {
        let current = session.importRequest?.target ?? target
        content
            .photosPicker(isPresented: binding(photos: true), selection: $picked,
                          maxSelectionCount: current == .reference ? 1 : 50, matching: .images)
            .fileImporter(isPresented: binding(photos: false), allowedContentTypes: [.image],
                          allowsMultipleSelection: current == .newBoards) { result in
                guard case .success(let urls) = result else { return }
                let images = urls.compactMap { url -> CGImage? in
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    return ImageDecoding.image(at: url, maxPixel: 4096)
                }
                deliver(images)
            }
            .onChange(of: session.importRequest) { _, request in
                if let request { target = request.target }
            }
            .onChange(of: picked) { _, items in
                guard !items.isEmpty else { return }
                picked = []
                Task {
                    var images: [CGImage] = []
                    for item in items {
                        if let data = try? await item.loadTransferable(type: Data.self),
                           let image = ImageDecoding.image(data: data, maxPixel: 4096) { images.append(image) }
                    }
                    deliver(images)
                }
            }
    }

    private func binding(photos: Bool) -> Binding<Bool> {
        Binding(get: { session.importRequest?.photos == photos },
                set: { if !$0, session.importRequest?.photos == photos { session.importRequest = nil } })
    }

    private func deliver(_ images: [CGImage]) {
        Task {
            switch target {
            case .newBoards: await session.importImages(images)
            case .reference: if let first = images.first { await session.replaceReference(with: first) }
            }
        }
    }
}
