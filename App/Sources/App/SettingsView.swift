import SwiftUI

/// The app's settings, laid out like the system Settings app: the app at the top, categories
/// that open their own pages, then support links.
struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var confirmReset = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SettingsAppHeader()
                }
                .listRowBackground(Color.clear)

                Section {
                    NavigationLink { ShotGeneratorSettings() } label: {
                        SettingsLabel("Shot Generator", systemImage: "video.fill", color: .purple)
                    }
                    NavigationLink { DrawingSettings() } label: {
                        SettingsLabel("Drawing", systemImage: "pencil.tip", color: .orange)
                    }
                    NavigationLink { AppearanceSettings() } label: {
                        SettingsLabel("Appearance", systemImage: "sparkles", color: .blue)
                    }
                }

                Section("Support") {
                    SettingsLink("Learn More About Storyboarder", systemImage: "globe", color: .teal,
                                 url: "https://wonderunit.com/storyboarder")
                    SettingsLink("Getting Started", systemImage: "book.fill", color: .green,
                                 url: "https://wonderunit.com/storyboarder/faq/#How-do-I-get-started")
                    SettingsLink("Frequently Asked Questions", systemImage: "questionmark", color: .indigo,
                                 url: "https://wonderunit.com/storyboarder/faq")
                    SettingsLink("Report a Problem", systemImage: "exclamationmark.bubble.fill", color: .red,
                                 url: "https://github.com/wonderunit/storyboarder/issues/new")
                }

                Section {
                    NavigationLink { AcknowledgementsView() } label: {
                        SettingsLabel("Acknowledgements", systemImage: "heart.fill", color: .pink)
                    }
                }

                Section {
                    Button("Reset All Settings", role: .destructive) { confirmReset = true }
                        .frame(maxWidth: .infinity)
                }
            }
            .navigationTitle("Settings")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmationDialog("Reset all settings to their defaults?", isPresented: $confirmReset, titleVisibility: .visible) {
                Button("Reset All Settings", role: .destructive) { AppSettings.shared.reset() }
            } message: {
                Text("Your projects aren’t affected.")
            }
        }
    }
}

// MARK: - Pages

private struct ShotGeneratorSettings: View {
    @Bindable private var settings = AppSettings.shared

    var body: some View {
        Form {
            Section {
                Toggle(isOn: proMotionBinding($settings.sgProMotion)) {
                    SettingsLabel("ProMotion (120 Hz)", systemImage: "gauge.with.dots.needle.67percent", color: .purple)
                }
                .disabled(!AppSettings.supportsProMotion)
                Toggle(isOn: $settings.sgIdlePowerSaving) {
                    SettingsLabel("Save Power When Still", systemImage: "leaf.fill", color: .green)
                }
            } footer: {
                if AppSettings.supportsProMotion {
                    Text("ProMotion draws the 3D view at up to 120 frames per second while you move the camera or objects. It looks smoother, but the iPad runs warmer. When saving power, a scene you aren’t touching is redrawn less often.")
                } else {
                    Text("This iPad’s display refreshes at up to \(AppSettings.maximumFrameRate) Hz, so ProMotion isn’t available. When saving power, a scene you aren’t touching is redrawn less often.")
                }
            }

            Section {
                ForEach(AppSettings.RenderQuality.allCases) { quality in
                    Button {
                        settings.sgRenderQuality = quality
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(quality.title).foregroundStyle(.primary)
                                Text(quality.detail).font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if settings.sgRenderQuality == quality {
                                Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                Text("Render Resolution")
            } footer: {
                Text("How sharp the live 3D view is. Saved shots always render at full resolution.")
            }
        }
        .navigationTitle("Shot Generator")
    }
}

private struct DrawingSettings: View {
    @Bindable private var settings = AppSettings.shared

    var body: some View {
        Form {
            Section {
                Toggle(isOn: proMotionBinding($settings.drawingProMotion)) {
                    SettingsLabel("ProMotion (120 Hz)", systemImage: "gauge.with.dots.needle.67percent", color: .orange)
                }
                .disabled(!AppSettings.supportsProMotion)
            } footer: {
                if AppSettings.supportsProMotion {
                    Text("Strokes follow the Pencil at up to 120 frames per second. Turn it off to save battery; the canvas then refreshes at 60.")
                } else {
                    Text("This iPad’s display refreshes at up to \(AppSettings.maximumFrameRate) Hz, so ProMotion isn’t available.")
                }
            }
        }
        .navigationTitle("Drawing")
    }
}

private struct AppearanceSettings: View {
    @Bindable private var settings = AppSettings.shared

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $settings.animatedBackground) {
                    SettingsLabel("Animated Background", systemImage: "sparkles", color: .blue)
                }
            } footer: {
                Text("The slow, drifting glow behind your projects and boards. It is also off whenever Reduce Motion is on.")
            }
        }
        .navigationTitle("Appearance")
    }
}

private struct AcknowledgementsView: View {
    var body: some View {
        Form {
            Section {
                Text("Storyboarder for iPad is a native rewrite of the core Storyboarder experience by Wonder Unit, and reads and writes the desktop app’s project format.")
                Link(destination: URL(string: "https://github.com/wonderunit/storyboarder")!) {
                    HStack {
                        Text("Storyboarder on GitHub")
                        Spacer()
                        Image(systemName: "arrow.up.right").font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("Acknowledgements")
    }
}

// MARK: - Pieces

/// A ProMotion switch reads as off on displays that can't refresh at 120 Hz, whatever is stored.
private func proMotionBinding(_ value: Binding<Bool>) -> Binding<Bool> {
    Binding(get: { AppSettings.supportsProMotion && value.wrappedValue },
            set: { value.wrappedValue = $0 })
}

/// The app's icon, name and version, centred like the top of an app's page in Settings.
private struct SettingsAppHeader: View {
    var body: some View {
        VStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(LinearGradient(colors: [Theme.tally, Theme.tally.opacity(0.7)], startPoint: .top, endPoint: .bottom))
                .frame(width: 76, height: 76)
                .overlay {
                    Image(systemName: "film.stack")
                        .font(.system(size: 36, weight: .medium))
                        .foregroundStyle(.white)
                }
                .shadow(color: .black.opacity(0.15), radius: 6, y: 3)
                .accessibilityHidden(true)
            Text(AppSettings.appName)
                .font(.title2.weight(.semibold))
            Text(AppSettings.version)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
    }
}

/// A row title with a white symbol on a coloured rounded square, as in the Settings app.
struct SettingsLabel: View {
    var title: String
    var systemImage: String
    var color: Color
    @Environment(\.isEnabled) private var isEnabled

    init(_ title: String, systemImage: String, color: Color) {
        self.title = title
        self.systemImage = systemImage
        self.color = color
    }

    var body: some View {
        Label {
            Text(title).foregroundStyle(isEnabled ? .primary : .secondary)
        } icon: {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isEnabled ? color : .gray)
                .frame(width: 29, height: 29)
                .overlay {
                    Image(systemName: systemImage)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                }
        }
    }
}

/// A row that opens a web page.
private struct SettingsLink: View {
    var title: String
    var systemImage: String
    var color: Color
    var url: String

    init(_ title: String, systemImage: String, color: Color, url: String) {
        self.title = title
        self.systemImage = systemImage
        self.color = color
        self.url = url
    }

    var body: some View {
        if let destination = URL(string: url) {
            Link(destination: destination) {
                HStack {
                    SettingsLabel(title, systemImage: systemImage, color: color)
                        .foregroundStyle(.primary)
                    Spacer()
                    Image(systemName: "arrow.up.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .foregroundStyle(.primary)
        }
    }
}
