import SwiftUI
import StoryboardKit

/// The Boards tab's position line as a scene switcher: tap it for every scene as a card (the
/// script panel's cards), tap a card to open that scene at its first board.
struct ScenePickerButton: View {
    @Environment(ScriptSession.self) private var script
    var title: String
    @State private var showing = false

    var body: some View {
        Button { showing = true } label: {
            HStack(spacing: 5) {
                Text(title)
                    .contentTransition(.numericText())
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Choose Scene")
        .accessibilityValue(title)
        .help("Choose Scene")
        .sheet(isPresented: $showing) {
            SceneGridSheet()
                .environment(script)
        }
    }
}

/// Every scene of the script in a grid of `SceneCard`s, the current one lit.
private struct SceneGridSheet: View {
    @Environment(ScriptSession.self) private var script
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 3), spacing: 18) {
                        ForEach(Array(script.script.scenes.enumerated()), id: \.element.id) { i, scene in
                            let current = i == script.sceneIndex
                            Button {
                                dismiss()
                                guard !current else { return }
                                Task { try? await script.openScene(i) }
                            } label: {
                                SceneCard(scene: scene, locationIndex: script.locationIndex(of: scene),
                                          boards: current ? script.scene?.boards.count : script.boardCounts[scene.sceneID],
                                          current: current, fills: true)
                            }
                            .buttonStyle(.plain)
                            .disabled(script.isSwitching)
                            .id(scene.id)
                        }
                    }
                    // Room for the current card's glow.
                    .padding(24)
                }
                .onAppear { proxy.scrollTo(script.currentScene?.id, anchor: .center) }
            }
            .navigationTitle("Scenes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationSizing(.form)
    }
}
