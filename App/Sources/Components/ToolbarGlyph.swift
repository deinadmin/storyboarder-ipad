import SwiftUI

/// A toolbar control's face. On iPad, an icon sized to the 44-pt glass circle the caller puts it
/// in, in the room's fixed ink. On the Mac, a `Label`: the window toolbar shows its icon, and
/// uses its title for the overflow menu, tooltips and VoiceOver, in the system's own style.
struct ToolbarGlyph: View {
    var title: String
    var symbol: String
    var ink: Color = .primary
    var active = false

    var body: some View {
        #if os(macOS)
        Label(title, systemImage: symbol)
            .foregroundStyle(active ? AnyShapeStyle(Theme.tally) : AnyShapeStyle(.primary))
        #else
        Image(systemName: symbol)
            .font(.system(size: 16, weight: .semibold))
            .frame(width: 44, height: 44)
            .foregroundStyle(active ? Theme.tally : ink)
            .contentShape(.rect)
        #endif
    }
}

extension View {
    /// A toolbar menu's button: plain on iPad (the caller adds the glass); the toolbar's own on
    /// the Mac, without the disclosure chevron, as in Finder and Pages.
    @ViewBuilder func toolbarMenuChrome() -> some View {
        #if os(macOS)
        menuIndicator(.hidden)
        #else
        menuStyle(.button).buttonStyle(.plain)
        #endif
    }
}
