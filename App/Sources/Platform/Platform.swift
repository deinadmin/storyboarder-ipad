import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
public typealias PlatformImage = NSImage
public typealias PlatformColor = NSColor
public typealias PlatformEdgeInsets = NSEdgeInsets
#else
import UIKit
public typealias PlatformImage = UIImage
public typealias PlatformColor = UIColor
public typealias PlatformEdgeInsets = UIEdgeInsets
#endif

/// Where the app runs, for the few layout numbers that differ. On the Mac the window's toolbar
/// holds what the iPad's floating top bar does, so content starts below it.
enum Chrome {
    #if os(macOS)
    static let isMac = true
    #else
    static let isMac = false
    #endif

    /// A top inset that on iPad clears the floating top bar. On the Mac the bar is the
    /// window's toolbar, which the content already sits under, so only the margin is left.
    static func top(_ iPad: CGFloat) -> CGFloat { isMac ? max(14, iPad - 72) : iPad }
}

extension CGRect {
    func inset(top: CGFloat, left: CGFloat, bottom: CGFloat, right: CGFloat) -> CGRect {
        CGRect(x: minX + left, y: minY + top, width: max(0, width - left - right), height: max(0, height - top - bottom))
    }

    func inset(by i: EdgeInsets) -> CGRect { inset(top: i.top, left: i.leading, bottom: i.bottom, right: i.trailing) }
}

// MARK: Images

#if os(macOS)
extension NSImage {
    convenience init(cgImage: CGImage) {
        self.init(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    var cgImage: CGImage? {
        var rect = CGRect(origin: .zero, size: size)
        return cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }

    func pngData() -> Data? {
        guard let cg = cgImage else { return nil }
        return NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
    }

    func jpegData(compressionQuality: CGFloat) -> Data? {
        guard let cg = cgImage else { return nil }
        return NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: compressionQuality])
    }
}

extension Image {
    init(uiImage: NSImage) { self.init(nsImage: uiImage) }
}

extension Color {
    init(uiColor: NSColor) { self.init(nsColor: uiColor) }
}
#endif

// MARK: Pasteboard

/// The general pasteboard, the same calls on both platforms.
enum Clipboard {
    #if os(macOS)
    static var image: CGImage? {
        NSPasteboard.general.readObjects(forClasses: [NSImage.self])?.first.flatMap { ($0 as? NSImage)?.cgImage }
    }
    static var hasImages: Bool { NSPasteboard.general.canReadObject(forClasses: [NSImage.self]) }
    static var images: [CGImage] {
        (NSPasteboard.general.readObjects(forClasses: [NSImage.self]) as? [NSImage] ?? []).compactMap(\.cgImage)
    }
    static func contains(_ type: String) -> Bool {
        NSPasteboard.general.availableType(from: [NSPasteboard.PasteboardType(type)]) != nil
    }
    static func data(_ type: String) -> Data? { NSPasteboard.general.data(forType: NSPasteboard.PasteboardType(type)) }
    /// Replaces the pasteboard with one item carrying each type's data.
    static func set(_ item: [String: Data]) {
        let pb = NSPasteboard.general
        pb.clearContents()
        let entry = NSPasteboardItem()
        for (type, data) in item { entry.setData(data, forType: NSPasteboard.PasteboardType(type)) }
        pb.writeObjects([entry])
    }
    #else
    static var image: CGImage? { UIPasteboard.general.image?.cgImage }
    static var hasImages: Bool { UIPasteboard.general.hasImages }
    static var images: [CGImage] { (UIPasteboard.general.images ?? []).compactMap(\.cgImage) }
    static func contains(_ type: String) -> Bool { UIPasteboard.general.contains(pasteboardTypes: [type]) }
    static func data(_ type: String) -> Data? { UIPasteboard.general.data(forPasteboardType: type) }
    static func set(_ item: [String: Data]) { UIPasteboard.general.items = [item] }
    #endif
}

// MARK: System

enum PlatformSystem {
    static func open(_ url: URL) {
        #if os(macOS)
        NSWorkspace.shared.open(url)
        #else
        UIApplication.shared.open(url)
        #endif
    }

    #if os(macOS)
    nonisolated(unsafe) private static var awake: NSObjectProtocol?
    #endif

    /// Keeps the display on while boards play.
    static func keepAwake(_ on: Bool) {
        #if os(macOS)
        if on, awake == nil {
            awake = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled, .userInitiated],
                                                          reason: "Playing boards")
        } else if !on, let a = awake {
            ProcessInfo.processInfo.endActivity(a)
            awake = nil
        }
        #else
        UIApplication.shared.isIdleTimerDisabled = on
        #endif
    }

    /// The device's own appearance, untouched by a window's color-scheme override.
    static var systemScheme: ColorScheme {
        #if os(macOS)
        let name = NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
            ?? UserDefaults.standard.string(forKey: "AppleInterfaceStyle").map { _ in .darkAqua }
        return name == .darkAqua ? .dark : .light
        #else
        UIScreen.main.traitCollection.userInterfaceStyle == .dark ? .dark : .light
        #endif
    }

    /// The display's refresh ceiling (120 on ProMotion).
    static var maximumFramesPerSecond: Int {
        #if os(macOS)
        NSScreen.screens.map(\.maximumFramesPerSecond).max() ?? 60
        #else
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first?.maximumFramesPerSecond ?? 60
        #endif
    }
}

// MARK: View modifiers that only one platform has

extension View {
    /// iPad's pointer lift; on the Mac, a gentle raise under the pointer.
    @ViewBuilder func pointerLift() -> some View {
        #if os(macOS)
        modifier(MacHoverLift(scale: 1.025))
        #else
        hoverEffect(.lift)
        #endif
    }

    /// iPad's pointer highlight; on the Mac, the pointer stays an arrow and nothing moves.
    @ViewBuilder func pointerHighlight() -> some View {
        #if os(macOS)
        self
        #else
        hoverEffect(.highlight)
        #endif
    }

    @ViewBuilder func inlineNavigationTitle() -> some View {
        #if os(macOS)
        self
        #else
        navigationBarTitleDisplayMode(.inline)
        #endif
    }

    @ViewBuilder func hiddenNavigationBar() -> some View {
        #if os(macOS)
        self
        #else
        toolbar(.hidden, for: .navigationBar)
        #endif
    }

    @ViewBuilder func zoomTransition(sourceID: some Hashable, in namespace: Namespace.ID) -> some View {
        #if os(macOS)
        self
        #else
        navigationTransition(.zoom(sourceID: sourceID, in: namespace))
        #endif
    }

    /// Keeps a menu open after a toggle in it is chosen (iPad); Mac menus close as they should.
    @ViewBuilder func menuStaysOpen() -> some View {
        #if os(macOS)
        self
        #else
        menuActionDismissBehavior(.disabled)
        #endif
    }

    @ViewBuilder func numericKeyboard() -> some View {
        #if os(macOS)
        self
        #else
        keyboardType(.numbersAndPunctuation)
        #endif
    }

    @ViewBuilder func noAutocapitalization() -> some View {
        #if os(macOS)
        self
        #else
        textInputAutocapitalization(.never)
        #endif
    }

    /// A full-screen cover on iPad. On the Mac a modal takes over the window as a sheet, sized
    /// to be worked in.
    @ViewBuilder func cover<C: View>(isPresented: Binding<Bool>, onDismiss: (() -> Void)? = nil,
                                     minWidth: CGFloat = 900, minHeight: CGFloat = 640,
                                     @ViewBuilder content: @escaping () -> C) -> some View {
        #if os(macOS)
        sheet(isPresented: isPresented, onDismiss: onDismiss) {
            content().frame(minWidth: minWidth, idealWidth: minWidth + 200, minHeight: minHeight, idealHeight: minHeight + 160)
        }
        #else
        fullScreenCover(isPresented: isPresented, onDismiss: onDismiss, content: content)
        #endif
    }

    @ViewBuilder func cover<Item: Identifiable, C: View>(item: Binding<Item?>, minWidth: CGFloat = 900, minHeight: CGFloat = 640,
                                                         @ViewBuilder content: @escaping (Item) -> C) -> some View {
        #if os(macOS)
        sheet(item: item) { value in
            content(value).frame(minWidth: minWidth, idealWidth: minWidth + 200, minHeight: minHeight, idealHeight: minHeight + 160)
        }
        #else
        fullScreenCover(item: item, content: content)
        #endif
    }
}

#if os(macOS)
private struct MacHoverLift: ViewModifier {
    var scale: CGFloat
    @State private var hovering = false
    func body(content: Content) -> some View {
        content
            .scaleEffect(hovering ? scale : 1)
            .animation(.smooth(duration: 0.18), value: hovering)
            .onHover { hovering = $0 }
    }
}
#endif
