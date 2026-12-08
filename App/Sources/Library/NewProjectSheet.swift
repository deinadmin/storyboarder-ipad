import SwiftUI
import StoryboardKit

/// Name a project and pick its frame. The frame preview morphs as you choose an aspect ratio.
struct NewProjectSheet: View {
    @Environment(ProjectLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    var created: (ProjectLibrary.Entry) -> Void

    @State private var name = ""
    @State private var ratio = 16.0 / 9.0
    @State private var error: String?
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(spacing: 28) {
            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Text("New Project").font(Theme.title(22))
                Spacer()
                Button("Create") { create() }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
            }

            ZStack {
                RoundedRectangle(cornerRadius: 6)
                    .fill(.white)
                    .shadow(color: .black.opacity(0.18), radius: 18, y: 10)
                    .overlay {
                        Text(name.isEmpty ? "Untitled" : name)
                            .font(Theme.title(24))
                            .foregroundStyle(.black.opacity(0.18))
                            .lineLimit(1)
                            .padding()
                    }
                    .overlay(alignment: .bottomTrailing) {
                        Text(ratioLabel(ratio))
                            .font(Theme.mono(11, weight: .semibold))
                            .foregroundStyle(.black.opacity(0.35))
                            .padding(10)
                            .contentTransition(.numericText())
                    }
                    .aspectRatio(ratio, contentMode: .fit)
            }
            .frame(height: 230)
            .frame(maxWidth: .infinity)

            TextField("Title", text: $name)
                .font(Theme.title(20))
                .multilineTextAlignment(.center)
                .padding(.vertical, 12)
                .glassEffect(.regular, in: .capsule)
                .focused($nameFocused)
                .submitLabel(.done)
                .onSubmit(create)

            AspectPicker(ratio: $ratio)

            if let error {
                Text(error).font(.footnote).foregroundStyle(.red)
            }
        }
        .padding(28)
        .presentationDetents([.height(560)])
        .presentationBackground(Theme.paper)
        .foregroundStyle(Theme.ink)
        .sensoryFeedback(.selection, trigger: ratio)

    }

    private func create() {
        do {
            let entry = try library.create(name: name, aspectRatio: ratio)
            created(entry)
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// The frame presets as chips with little frame shapes.
struct AspectPicker: View {
    @Binding var ratio: Double
    var onDark = false

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
            ForEach(Geometry.presetAspectRatios, id: \.value) { preset in
                AspectChip(name: preset.name, ratio: preset.value, selected: abs(preset.value - ratio) < 0.001, onDark: onDark) {
                    withAnimation(Theme.morph) { ratio = preset.value }
                }
            }
        }
        .sensoryFeedback(.selection, trigger: ratio)
    }
}

private struct AspectChip: View {
    var name: String
    var ratio: Double
    var selected: Bool
    var onDark: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 2)
                    .strokeBorder(lineWidth: 1.5)
                    .aspectRatio(ratio, contentMode: .fit)
                    .frame(width: 36, height: 26)
                Text(name).font(.caption.weight(.semibold))
                Text(ratioLabel(ratio)).font(Theme.mono(9)).opacity(0.6)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .foregroundStyle(onDark ? (selected ? Theme.ink : .white) : (selected ? Color.white : Theme.ink))
            .background {
                RoundedRectangle(cornerRadius: 14)
                    .fill(onDark ? (selected ? Color.white : Color.white.opacity(0.08)) : (selected ? Theme.ink : Color.black.opacity(0.05)))
            }
        }
        .buttonStyle(.plain)
        .hoverEffect(.lift)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
