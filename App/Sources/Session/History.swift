import Foundation
import StoryboardKit
import BrushEngine

/// One undo stack for the whole project: strokes and board-list edits, in the order they happened.
@Observable
final class History {
    struct BoardsSnapshot {
        var boards: [Board]
        var currentIndex: Int
    }

    enum Item {
        case pixels(PixelEdit)
        case boards(before: BoardsSnapshot, after: BoardsSnapshot)

        var cost: Int {
            switch self {
            case .pixels(let e): e.byteCost
            case .boards: 4096
            }
        }
    }

    private(set) var undoStack: [Item] = []
    private(set) var redoStack: [Item] = []

    private let maxItems = 80
    private let maxBytes = 320 * 1024 * 1024

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    func push(_ item: Item) {
        undoStack.append(item)
        redoStack.removeAll()
        trim()
    }

    func popUndo() -> Item? {
        guard let item = undoStack.popLast() else { return nil }
        redoStack.append(item)
        return item
    }

    func popRedo() -> Item? {
        guard let item = redoStack.popLast() else { return nil }
        undoStack.append(item)
        return item
    }

    private func trim() {
        var total = undoStack.reduce(0) { $0 + $1.cost }
        while (undoStack.count > maxItems || total > maxBytes), !undoStack.isEmpty {
            total -= undoStack.removeFirst().cost
        }
    }
}
