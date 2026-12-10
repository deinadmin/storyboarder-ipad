import SwiftUI
import UniformTypeIdentifiers

/// Opens Storyboarder projects from Files. Picking a `.storyboarder` file leads to a one-tap
/// request for its folder, because a file grant doesn't cover the sibling `images/` folder.
private struct ProjectImporter: ViewModifier {
    @Environment(ProjectLibrary.self) private var library
    @Environment(AppActions.self) private var actions
    @Binding var isPresented: Bool
    var onOpen: (ProjectLibrary.Entry) -> Void

    @State private var folderToGrant: URL?
    @State private var scriptToCopy: URL?
    @State private var showFolderPicker = false
    @State private var error: String?

    func body(content: Content) -> some View {
        content
            .fileImporter(isPresented: $isPresented, allowedContentTypes: [.folder, .storyboarder] + UTType.screenplays) { result in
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
                if let script = scriptToCopy {
                    Button("Copy Script to iPad") { copy(script) }
                }
                Button("Cancel", role: .cancel) { folderToGrant = nil; scriptToCopy = nil }
            } message: {
                if scriptToCopy != nil {
                    Text("Storyboards for a script live in a “storyboards” folder next to it, like on desktop. Choose the “\(folderToGrant?.lastPathComponent ?? "")” folder to work there, or copy the script into Storyboarder on this iPad.")
                } else {
                    Text("Storyboarder keeps drawings next to the .storyboarder file. Select the “\(folderToGrant?.lastPathComponent ?? "")” folder to give access to all of it.")
                }
            }
            .alert("Couldn’t Open Project", isPresented: .init(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(error ?? "")
            }
            // Opened from Files ("Open in Storyboarder", a tap on a .fountain or .storyboarder
            // file): like desktop, it replaces the project in this window.
            .onOpenURL { url in actions.withLibrary { handle(url) } }
            .dropDestination(for: URL.self) { urls, _ in
                guard let url = urls.first(where: { ["fountain", "storyboarder"].contains($0.pathExtension.lowercased()) || $0.hasDirectoryPath })
                else { return false }
                handle(url)
                return true
            }
    }

    private func copy(_ script: URL) {
        folderToGrant = nil
        scriptToCopy = nil
        do {
            let folder = try library.importScript(script)
            Task {
                await library.refresh()
                if let entry = library.entry(for: folder) { onOpen(entry) }
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func handle(_ url: URL) {
        switch library.addExternal(url) {
        case .added(let folder):
            folderToGrant = nil
            scriptToCopy = nil
            Task {
                await library.refresh()
                if let entry = library.entry(for: folder) { onOpen(entry) }
            }
        case .needsFolderAccess(let folder, let script):
            scriptToCopy = script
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
