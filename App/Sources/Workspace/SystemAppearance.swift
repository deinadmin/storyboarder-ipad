import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

extension View {
    /// Calls `action` with the device's own light/dark setting now, and again the moment it
    /// changes (Control Center, Settings, a scheduled switch), even while this view forces a
    /// color scheme of its own with `preferredColorScheme`. That override reaches the window and
    /// everything in it, so the setting is read from the window's scene, which it never reaches.
    func onSystemAppearanceChange(_ action: @escaping (ColorScheme) -> Void) -> some View {
        background(SystemAppearanceObserver(action: action).allowsHitTesting(false))
    }
}

#if os(macOS)
/// On the Mac the system appearance lives on the application, which a window's
/// `preferredColorScheme` never touches: watch it there.
private struct SystemAppearanceObserver: View {
    var action: (ColorScheme) -> Void
    @State private var observer = AppearanceObserver()

    var body: some View {
        Color.clear
            .onAppear {
                observer.action = action
                observer.start()
            }
            .onDisappear { observer.stop() }
    }
}

@MainActor
private final class AppearanceObserver {
    var action: ((ColorScheme) -> Void)?
    private var token: NSKeyValueObservation?

    func start() {
        guard token == nil else { return }
        token = NSApp.observe(\.effectiveAppearance, options: [.initial, .new]) { [weak self] app, _ in
            let scheme: ColorScheme = app.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
            DispatchQueue.main.async { self?.action?(scheme) }
        }
    }

    func stop() { token = nil }
}
#else
private struct SystemAppearanceObserver: UIViewRepresentable {
    var action: (ColorScheme) -> Void

    func makeUIView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.action = action
        return view
    }

    func updateUIView(_ view: ObserverView, context: Context) {
        view.action = action
    }

    final class ObserverView: UIView {
        var action: ((ColorScheme) -> Void)?
        private weak var scene: UIWindowScene?
        private var registration: (any UITraitChangeRegistration)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let scene = window?.windowScene, scene !== self.scene else { return }
            if let registration, let old = self.scene { old.unregisterForTraitChanges(registration) }
            self.scene = scene
            registration = scene.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { [weak self] (scene: UIWindowScene, _) in
                self?.report(scene.traitCollection)
            }
            report(scene.traitCollection)
        }

        private func report(_ traits: UITraitCollection) {
            let scheme: ColorScheme = traits.userInterfaceStyle == .dark ? .dark : .light
            // Out of the current layout pass: this can arrive while SwiftUI is updating.
            DispatchQueue.main.async { [weak self] in self?.action?(scheme) }
        }
    }
}
#endif
