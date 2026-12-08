import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import StoryboardKit

/// Pictures in, boards across: import images as new boards, replace the reference image,
/// copy and paste boards (⌘C / ⌘V).
struct ImportMenu: View {
    @Environment(ProjectSession.self) private var session
    @State private var target = Target.newBoards
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var picked: [PhotosPickerItem] = []

    enum Target { case newBoards, reference }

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
            Section {
                Button("Copy Board", systemImage: "doc.on.doc") { Task { await session.copyCurrentBoard() } }
                Button("Paste", systemImage: "doc.on.clipboard") { Task { await session.paste() } }
            }
        } label: {
            Image(systemName: "photo.badge.plus")
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityLabel("Import and Paste")
        .photosPicker(isPresented: $showPhotos, selection: $picked,
                      maxSelectionCount: target == .reference ? 1 : 50, matching: .images)
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.image],
                      allowsMultipleSelection: target == .newBoards) { result in
            guard case .success(let urls) = result else { return }
            let images = urls.compactMap { url -> CGImage? in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                return ImageDecoding.image(at: url, maxPixel: 4096)
            }
            deliver(images)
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
        .background {
            // Board copy/paste shortcuts; disabled while typing so text fields keep ⌘C/⌘V.
            Group {
                Button("") { Task { await session.copyCurrentBoard() } }
                    .keyboardShortcut("c", modifiers: .command)
                Button("") { Task { await session.paste() } }
                    .keyboardShortcut("v", modifiers: .command)
            }
            .disabled(session.editingText || session.selection != nil)
            .opacity(0)
            .accessibilityHidden(true)
        }
    }

    private func open(_ target: Target, photos: Bool) {
        self.target = target
        if photos { showPhotos = true } else { showFiles = true }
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
