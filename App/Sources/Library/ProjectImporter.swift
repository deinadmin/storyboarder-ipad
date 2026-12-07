import SwiftUI
import UniformTypeIdentifiers

/// Opens Storyboarder projects from Files. Picking a `.storyboarder` file leads to a one-tap
/// request for its folder, because a file grant doesn't cover the sibling `images/` folder.
private struct ProjectImporter: ViewModifier {
    @Environment(ProjectLibrary.self) private var library
    @Binding var isPresented: Bool
    var onOpen: (ProjectLibrary.Entry) -> Void

    @State private var folderToGrant: URL?
    @State private var showFolderPicker = false
    @State private var error: String?

    func body(content: Content) -> some View {
        content
            .fileImporter(isPresented: $isPresented, allowedContentTypes: [.folder, .storyboarder]) { result in
                if case .success(let url) = result { handle(url) }
            }
            .background {
                // A second importer, for granting access to a project's folder.
                Color.clear
                    .fileImporter(isPresented: $showFolderPicker, allowedContentTypes: [.folder]) { result in
                        if case .success(let url) = result { handle(url) }
                    }
                    .fileDialogDefaultDirectory(folderToGrant)
                    .fileDialogMessage("Choose the “\(folderToGrant?.lastPathComponent ?? "project")” folder so Storyboarder can open its drawings.")
                    .fileDialogConfirmationLabel("Open Project")
            }
            .alert("Open the Project Folder", isPresented: .init(get: { folderToGrant != nil && !showFolderPicker }, set: { if !$0 { folderToGrant = nil } })) {
                Button("Choose Folder") { showFolderPicker = true }
                Button("Cancel", role: .cancel) { folderToGrant = nil }
            } message: {
                Text("Storyboarder keeps drawings next to the .storyboarder file. Select the “\(folderToGrant?.lastPathComponent ?? "")” folder to give access to all of it.")
            }
            .alert("Couldn’t Open Project", isPresented: .init(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(error ?? "")
            }
            .onOpenURL { url in handle(url) }
    }

    private func handle(_ url: URL) {
        switch library.addExternal(url) {
        case .added(let folder):
            folderToGrant = nil
            Task {
                await library.refresh()
                if let entry = library.entry(for: folder) { onOpen(entry) }
            }
        case .needsFolderAccess(let folder):
            folderToGrant = folder
        case .failed(let message):
            error = message
        }
    }
}

extension View {
    func projectImporter(isPresented: Binding<Bool>, onOpen: @escaping (ProjectLibrary.Entry) -> Void) -> some View {
        modifier(ProjectImporter(isPresented: isPresented, onOpen: onOpen))
    }
}
