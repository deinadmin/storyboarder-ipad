import SwiftUI
import StoryboardKit

/// Name a project and pick its frame: a full-screen page that zooms out of the New Project
/// button, laid out like the screenplay setup page. The frame preview morphs with the ratio.
struct NewProjectSheet: View {
    @Environment(ProjectLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    /// Desktop starts a screenplay project by opening the script itself; offered here too.
    var openScript: () -> Void
    var created: (ProjectLibrary.Entry) -> Void

    @State private var name = ""
    @State private var ratio = 16.0 / 9.0
    @State private var error: String?
    @State private var working = false
    @FocusState private var nameFocused: Bool

    var body: some View {
        ZStack {
            RoomBackground(dim: RoomLevel.library)
            ScrollView {
                content
                    .frame(maxWidth: 900)
                    .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.hidden)
            .defaultScrollAnchor(.center)
        }
        .toolbar(.hidden, for: .navigationBar)
        .sensoryFeedback(.selection, trigger: ratio)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 26) {
            VStack(alignment: .leading, spacing: 6) {
                Text("NEW PROJECT").font(Theme.mono(11, weight: .semibold)).tracking(2).opacity(0.5)
                TextField("Untitled", text: $name)
                    .font(Theme.title(40))
                    .focused($nameFocused)
                    .submitLabel(.done)
                    .onSubmit(create)
                Text("\(ratioLabel(ratio)) frame · one storyboard, no script")
                    .font(Theme.mono(13)).opacity(0.6)
                    .contentTransition(.numericText())
            }

            preview

            Text("Choose a frame for your storyboards").font(Theme.title(20))
            AspectPicker(ratio: $ratio, onDark: scheme == .dark)

            if let error {
                Text(error).font(.footnote).foregroundStyle(.red)
            }

            HStack {
                Button("Cancel") { dismiss() }
                    .buttonStyle(.glass)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(action: openScript) {
                    Label("Storyboard a Screenplay…", systemImage: "text.page")
                }
                .buttonStyle(.glass)
                Button(action: create) {
                    Label("Create Project", systemImage: "plus").padding(.horizontal, 8)
                }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(working)
            }
            .controlSize(.large)
        }
        .foregroundStyle(.primary)
        .padding(44)
    }

    /// The first board, as it will look: a lit frame sized like the setup page's scene cards row.
    private var preview: some View {
        RoundedRectangle(cornerRadius: 6)
            .fill(.white)
            .shadow(color: .black.opacity(scheme == .dark ? 0.5 : 0.18), radius: 18, y: 10)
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
            .frame(height: 230)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func create() {
        guard !working else { return }
        working = true
        do {
            let entry = try library.create(name: name, aspectRatio: ratio)
            created(entry)
        } catch {
            self.error = error.localizedDescription
            working = false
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
