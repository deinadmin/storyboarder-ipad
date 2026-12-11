import SwiftUI
import UIKit

/// App-wide preferences, kept in `UserDefaults`. Read them anywhere through `AppSettings.shared`;
/// views observe changes as with any `@Observable`.
@Observable
final class AppSettings {
    static let shared = AppSettings()

    /// How sharp the Shot Generator's live 3D view is drawn. Saved shots always render at full
    /// resolution, whatever is picked here.
    enum RenderQuality: String, CaseIterable, Identifiable {
        case performance, balanced, quality

        var id: String { rawValue }

        var title: String {
            switch self {
            case .performance: "Performance"
            case .balanced: "Balanced"
            case .quality: "Quality"
            }
        }

        var detail: String {
            switch self {
            case .performance: "Lowest heat and battery use. Edges look softer."
            case .balanced: "Close to full sharpness with roughly half the GPU work."
            case .quality: "Full Retina sharpness. Runs warmest."
            }
        }

        /// Pixels per point of the live view.
        var scale: CGFloat {
            switch self {
            case .performance: 1
            case .balanced: 1.5
            case .quality: 2
            }
        }
    }

    // MARK: Shot Generator

    /// Draw the 3D view at up to 120 fps while you work (ProMotion displays only).
    var sgProMotion: Bool { didSet { store(sgProMotion, Keys.sgProMotion) } }
    var sgRenderQuality: RenderQuality { didSet { store(sgRenderQuality.rawValue, Keys.sgRenderQuality) } }
    /// Redraw a still scene at a low rate.
    var sgIdlePowerSaving: Bool { didSet { store(sgIdlePowerSaving, Keys.sgIdlePowerSaving) } }

    // MARK: Drawing

    /// Let the drawing canvas refresh at up to 120 Hz (ProMotion displays only).
    var drawingProMotion: Bool { didSet { store(drawingProMotion, Keys.drawingProMotion) } }

    // MARK: Appearance

    /// The slow, drifting glow behind the library and boards.
    var animatedBackground: Bool { didSet { store(animatedBackground, Keys.animatedBackground) } }

    private enum Keys {
        static let sgProMotion = "settings.sg.proMotion"
        static let sgRenderQuality = "settings.sg.renderQuality"
        static let sgIdlePowerSaving = "settings.sg.idlePowerSaving"
        static let drawingProMotion = "settings.drawing.proMotion"
        static let animatedBackground = "settings.appearance.animatedBackground"
        static let all = [sgProMotion, sgRenderQuality, sgIdlePowerSaving, drawingProMotion, animatedBackground]
    }

    private init() {
        let d = UserDefaults.standard
        sgProMotion = d.object(forKey: Keys.sgProMotion) as? Bool ?? false
        sgRenderQuality = d.string(forKey: Keys.sgRenderQuality).flatMap(RenderQuality.init(rawValue:)) ?? .quality
        sgIdlePowerSaving = d.object(forKey: Keys.sgIdlePowerSaving) as? Bool ?? true
        drawingProMotion = d.object(forKey: Keys.drawingProMotion) as? Bool ?? true
        animatedBackground = d.object(forKey: Keys.animatedBackground) as? Bool ?? true
    }

    private func store(_ value: Any, _ key: String) {
        UserDefaults.standard.set(value, forKey: key)
    }

    /// Puts every setting back to its default.
    func reset() {
        Keys.all.forEach(UserDefaults.standard.removeObject(forKey:))
        let fresh = AppSettings()
        sgProMotion = fresh.sgProMotion
        sgRenderQuality = fresh.sgRenderQuality
        sgIdlePowerSaving = fresh.sgIdlePowerSaving
        drawingProMotion = fresh.drawingProMotion
        animatedBackground = fresh.animatedBackground
    }

    // MARK: Device

    /// The display can refresh at 120 Hz.
    static var supportsProMotion: Bool { maximumFrameRate >= 120 }

    static var maximumFrameRate: Int {
        let screen = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first
        return screen?.maximumFramesPerSecond ?? 60
    }

    /// The fastest rate the Shot Generator may draw at while you interact.
    var sgActiveFrameRate: Int { sgProMotion && Self.supportsProMotion ? 120 : 60 }

    /// The fastest rate the drawing canvas may refresh at.
    var drawingActiveFrameRate: Float { drawingProMotion && Self.supportsProMotion ? 120 : 60 }

    // MARK: About

    static var appName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Storyboarder"
    }

    static var version: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–"
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "–"
        return "Version \(v) (\(b))"
    }
}
