import SwiftUI
import StoryboardKit
import BrushEngine

/// Composition guides drawn over the canvas (never saved into the board).
enum Guide: String, CaseIterable, Identifiable {
    case grid, center, thirds, perspective
    var id: String { rawValue }

    var title: String {
        switch self {
        case .grid: "Grid"
        case .center: "Center"
        case .thirds: "Rule of Thirds"
        case .perspective: "Perspective"
        }
    }

    var symbol: String {
        switch self {
        case .grid: "grid"
        case .center: "plus"
        case .thirds: "squareshape.split.3x3"
        case .perspective: "perspective"
        }
    }
}

/// What the overlay needs to draw a selection: its outline and where it currently sits.
struct SelectionState: Equatable {
    var polygon: [CGPoint]
    var transform: CGAffineTransform
    var floating: Bool
}

/// Selection, flip, clear and layer controls.
extension ProjectSession {
    func setSelecting(_ on: Bool) {
        guard on != selecting else { return }
        if !on { engine?.deselect() }
        selecting = on
        refreshSelection()
    }

    func refreshSelection() {
        guard let engine, let s = engine.selection else {
            if selection != nil { selection = nil }
            return
        }
        let state = SelectionState(polygon: s.polygon, transform: engine.floatingTransform, floating: engine.isFloating)
        if selection != state { selection = state }
    }

    func fillSelection() { engine?.fillSelection(); refreshSelection() }
    func eraseSelection() { engine?.eraseSelection(); refreshSelection() }

    /// Commits a moved selection and drops it.
    func finishSelection() {
        engine?.deselect()
        refreshSelection()
    }

    /// Puts lifted pixels back and drops the selection.
    func cancelSelection() {
        engine?.cancelFloating()
        engine?.deselect()
        refreshSelection()
    }

    func flip(horizontal: Bool) {
        engine?.flip(horizontal: horizontal)
        refreshSelection()
    }

    func clear(_ layers: [LayerKey]) {
        engine?.clear(layers: layers)
        refreshSelection()
    }

    func toggleLayer(_ key: LayerKey) {
        if hiddenLayers.contains(key) { hiddenLayers.remove(key) } else { hiddenLayers.insert(key) }
    }

    var referenceOpacity: Double {
        get { currentBoard?.referenceOpacity ?? LayerKey.defaultReferenceOpacity }
        set {
            engine?.setReferenceOpacity(newValue)
            updateBoard { $0.setReferenceOpacity(newValue) }
        }
    }

    /// Layers the current board has pixels in.
    var presentLayers: Set<LayerKey> {
        guard let engine, let uid = currentBoard?.uid, let canvas = engine.canvas(for: uid) else { return [] }
        return canvas.presentLayers
    }
}
