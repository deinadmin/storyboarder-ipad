import SwiftUI
import StoryboardKit

/// Board-list operations. Each is undoable and keeps numbering, timing and files consistent
/// with desktop Storyboarder.
extension ProjectSession {
    private var existingUIDs: Set<String> { Set(file.boards.map(\.uid)) }

    func newBoard(before: Bool = false) {
        withAnimation(Theme.morph) {
            recordBoards {
                let insertAt = before ? currentIndex : min(currentIndex + 1, file.boards.count)
                let board = Board.make(index: insertAt, uid: UID.make(avoiding: existingUIDs))
                file.boards.insert(board, at: insertAt)
                currentIndex = insertAt
            }
        }
    }

    /// Appends an empty board after the last one and selects it.
    func appendBoard() {
        withAnimation(Theme.morph) {
            recordBoards {
                let insertAt = file.boards.count
                let board = Board.make(index: insertAt, uid: UID.make(avoiding: existingUIDs))
                file.boards.append(board)
                currentIndex = insertAt
            }
        }
    }

    /// Duplicates the current board, copying its layer files (desktop clears dialogue and notes).
    func duplicateBoard() async {
        guard let source = currentBoard else { return }
        await save() // make sure the source's pixels are on disk
        let insertAt = currentIndex + 1
        let uid = UID.make(avoiding: existingUIDs)
        var copy = Board(raw: source.raw)
        copy.uid = uid
        copy.url = "board-\(insertAt + 1)-\(uid).png"
        copy.newShot = false
        copy.raw["dialogue"] = nil
        copy.raw["notes"] = nil
        copy.raw["audio"] = nil
        copy.raw["link"] = nil
        copy.lastEdited = (Date.now.timeIntervalSince1970 * 1000).rounded()
        var layers = JSONObject()
        for (key, ref) in source.layers.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            var newRef = ref
            newRef.url = Filenames.layer(boardURL: copy.url, key)
            newRef.raw["thumbnail"] = nil
            try? await store.copyIntoImages(from: store.imageURL(ref.url), as: newRef.url)
            layers[key.rawValue] = .object(newRef.raw)
        }
        copy.raw["layers"] = .object(layers)
        for name in [Filenames.posterframe(boardURL: source.url), Filenames.thumbnail(boardURL: source.url)] where store.exists(name) {
            let target = name.replacingOccurrences(of: source.url.replacingOccurrences(of: ".png", with: ""), with: copy.url.replacingOccurrences(of: ".png", with: ""))
            try? await store.copyIntoImages(from: store.imageURL(name), as: target)
        }
        withAnimation(Theme.morph) {
            recordBoards {
                file.boards.insert(copy, at: insertAt)
                currentIndex = insertAt
            }
        }
    }

    /// Removes boards from the scene. Their files stay on disk, so undo can bring them back.
    func deleteBoards(_ indices: IndexSet) {
        guard file.boards.count > indices.count else { return } // keep at least one board
        withAnimation(Theme.morph) {
            recordBoards {
                file.boards.remove(atOffsets: indices)
                currentIndex = min(currentIndex, file.boards.count - 1)
            }
        }
    }

    func deleteCurrentBoard() { deleteBoards([currentIndex]) }

    func toggleNewShot(_ index: Int? = nil) {
        let i = index ?? currentIndex
        guard file.boards.indices.contains(i) else { return }
        withAnimation(Theme.snap) {
            recordBoards { file.boards[i].newShot.toggle() }
        }
    }

    func moveCurrent(by delta: Int) {
        let target = currentIndex + delta
        guard file.boards.indices.contains(target) else { return }
        withAnimation(Theme.morph) {
            recordBoards {
                file.boards.swapAt(currentIndex, target)
                currentIndex = target
            }
        }
    }

    // MARK: Live drag reordering

    func beginReorder() {
        if reorderSnapshot == nil {
            reorderSnapshot = History.BoardsSnapshot(boards: file.boards, currentIndex: currentIndex)
        }
    }

    func liveMove(uid: String, toIndexOf targetUID: String) {
        guard let from = index(of: uid), let to = index(of: targetUID), from != to else { return }
        let currentUID = currentBoard?.uid
        withAnimation(Theme.snap) {
            file.boards.move(fromOffsets: [from], toOffset: to > from ? to + 1 : to)
            if let currentUID, let i = index(of: currentUID) { currentIndex = i }
        }
    }

    func endReorder() {
        guard let before = reorderSnapshot else { return }
        reorderSnapshot = nil
        Timing.renumber(&file)
        pushHistory(before: before)
        metadataChanged()
    }

    // MARK: Metadata

    func updateBoard(_ index: Int? = nil, _ change: (inout Board) -> Void) {
        let i = index ?? currentIndex
        guard file.boards.indices.contains(i) else { return }
        change(&file.boards[i])
        Timing.renumber(&file)
        metadataChanged()
    }

    func binding(_ keyPath: WritableKeyPath<Board, String>) -> Binding<String> {
        Binding(
            get: { self.currentBoard?[keyPath: keyPath] ?? "" },
            set: { value in self.updateBoard { $0[keyPath: keyPath] = value } }
        )
    }
}
