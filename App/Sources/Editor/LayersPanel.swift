import SwiftUI
import StoryboardKit
import BrushEngine

/// The board's layers, top to bottom: visibility, reference opacity, clearing; plus flips.
struct LayersPanel: View {
    @Environment(ProjectSession.self) private var session
    @State private var confirmClearAll = false

    private var order: [LayerKey] { LayerKey.drawable.reversed() }

    var body: some View {
        @Bindable var session = session
        let present = session.presentLayers
        VStack(alignment: .leading, spacing: 14) {
            Text("LAYERS")
                .font(Theme.mono(10, weight: .semibold))
                .tracking(2)
                .opacity(0.5)

            VStack(spacing: 2) {
                ForEach(order, id: \.self) { key in
                    row(key, hasPixels: present.contains(key))
                }
            }

            Divider()

            HStack(spacing: 10) {
                Button { session.flip(horizontal: true) } label: {
                    Label("Flip H", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                        .frame(maxWidth: .infinity)
                }
                Button { session.flip(horizontal: false) } label: {
                    Label("Flip V", systemImage: "arrow.up.and.down.righttriangle.up.righttriangle.down")
                        .frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.glass)
            .lineLimit(1)

            Button(role: .destructive) { confirmClearAll = true } label: {
                Label("Clear Board", systemImage: "trash").frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass)
            .disabled(present.isEmpty)
            .confirmationDialog("Clear every layer of this board?", isPresented: $confirmClearAll, titleVisibility: .visible) {
                Button("Clear Board", role: .destructive) { session.clear(LayerKey.drawable) }
            } message: {
                Text("You can undo this.")
            }
        }
        .padding(18)
        .frame(width: 300)
    }

    private func row(_ key: LayerKey, hasPixels: Bool) -> some View {
        let hidden = session.hiddenLayers.contains(key)
        let isTarget = session.tool.targetLayer == key && !session.selecting
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Button {
                    withAnimation(Theme.snap) { session.toggleLayer(key) }
                } label: {
                    Image(systemName: hidden ? "eye.slash" : "eye")
                        .font(.system(size: 15, weight: .medium))
                        .frame(width: 30, height: 30)
                        .contentTransition(.symbolEffect(.replace))
                        .foregroundStyle(hidden ? .secondary : .primary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(hidden ? "Show \(key.displayName)" : "Hide \(key.displayName)")

                Text(key.displayName)
                    .font(.system(size: 15, weight: isTarget ? .semibold : .regular))
                    .opacity(hidden ? 0.45 : 1)
                if isTarget {
                    Image(systemName: session.tool.symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.tally)
                        .help("The current tool draws here")
                }
                Spacer()
                if hasPixels {
                    Menu {
                        Button("Clear \(key.displayName)", systemImage: "trash", role: .destructive) { session.clear([key]) }
                    } label: {
                        Image(systemName: "ellipsis")
                            .frame(width: 30, height: 30)
                            .contentShape(.rect)
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(key.displayName) options")
                } else {
                    Text("empty")
                        .font(Theme.mono(10))
                        .opacity(0.35)
                }
            }
            if key == .reference {
                HStack(spacing: 8) {
                    Image(systemName: "circle.lefthalf.filled").font(.system(size: 11)).opacity(0.5)
                    Slider(value: Binding(get: { session.referenceOpacity }, set: { session.referenceOpacity = $0 }), in: 0.05...1)
                        .tint(Theme.tally)
                    Text("\(Int(session.referenceOpacity * 100))%")
                        .font(Theme.mono(11))
                        .frame(width: 38, alignment: .trailing)
                        .opacity(0.6)
                }
                .padding(.leading, 40)
                .disabled(!hasPixels)
                .opacity(hasPixels ? 1 : 0.4)
            }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 12).fill(isTarget ? Theme.tally.opacity(0.08) : .clear))
    }
}

/// Toggles for composition guides, dialogue captions and the onion skin.
struct GuidesMenu: View {
    @Environment(ProjectSession.self) private var session
    /// The toolbar's ink (see EditorActions): a plain color, not `.primary`, which glass
    /// re-adapts while the workspace switches modes.
    var ink: Color = .primary

    var body: some View {
        Menu {
            ForEach(Guide.allCases) { guide in
                Toggle(isOn: Binding(
                    get: { session.guides.contains(guide) },
                    set: { on in if on { session.guides.insert(guide) } else { session.guides.remove(guide) } }
                )) {
                    Label(guide.title, systemImage: guide.symbol)
                }
            }
            Divider()
            Toggle(isOn: Binding(get: { session.showCaptions }, set: { session.showCaptions = $0 })) {
                Label("Dialogue Captions", systemImage: "captions.bubble")
            }
            Toggle(isOn: Binding(get: { session.onionSkin }, set: { on in withAnimation(Theme.snap) { session.onionSkin = on } })) {
                Label("Onion Skin", systemImage: "circle.lefthalf.striped.horizontal")
            }
        } label: {
            Image(systemName: "squareshape.split.3x3")
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 44, height: 44)
                .foregroundStyle(session.guides.isEmpty && !session.showCaptions && !session.onionSkin ? ink : Theme.tally)
                .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuActionDismissBehavior(.disabled)
        .accessibilityLabel("Guides")
        .help("Guides")
    }
}
