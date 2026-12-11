#if os(macOS)
import SwiftUI
import AppKit

/// The Mac's version of the iPad back button's question: closing a project window (the close
/// button, ⌘W, File › Close) or quitting with Shot Generator changes not yet saved to their
/// boards asks first, as a sheet on that window.
extension View {
    func confirmsCloseWithUnsavedShots(_ isDirty: @escaping () -> Bool) -> some View {
        background(UnsavedShotsGuard(isDirty: isDirty).frame(width: 0, height: 0))
    }
}

private struct UnsavedShotsGuard: NSViewRepresentable {
    var isDirty: () -> Bool

    func makeNSView(context: Context) -> GuardView {
        let view = GuardView()
        view.isDirty = isDirty
        return view
    }

    func updateNSView(_ view: GuardView, context: Context) {
        view.isDirty = isDirty
        view.install()
    }

    static func dismantleNSView(_ view: GuardView, coordinator: ()) { view.uninstall() }
}

final class GuardView: NSView {
    var isDirty: () -> Bool = { false }
    private var proxy: CloseDelegateProxy?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { uninstall() } else { install() }
    }

    /// Sits in front of SwiftUI's own window delegate, answering only `windowShouldClose(_:)`
    /// and passing everything else straight through. Re-checked on every update, in case
    /// SwiftUI has set its delegate again.
    func install() {
        guard let window else { return }
        if let proxy, window.delegate === proxy { return }
        let p = CloseDelegateProxy(original: window.delegate, guardView: self)
        proxy = p
        window.delegate = p
        UnsavedShots.register(self)
    }

    func uninstall() {
        UnsavedShots.unregister(self)
        guard let proxy else { return }
        if let window, window.delegate === proxy { window.delegate = proxy.original }
        self.proxy = nil
    }

    /// Asks on this window's sheet; `answer(true)` means go ahead and lose the changes.
    func confirm(_ answer: @escaping (Bool) -> Void) {
        guard let window else { answer(true); return }
        let alert = UnsavedShots.alert()
        alert.beginSheetModal(for: window) { response in
            answer(response == .alertFirstButtonReturn)
        }
    }
}

private final class CloseDelegateProxy: NSObject, NSWindowDelegate {
    /// Read by the Objective-C runtime's forwarding, which AppKit only does on the main thread.
    nonisolated(unsafe) weak var original: NSWindowDelegate?
    weak var guardView: GuardView?
    private var confirmed = false

    init(original: NSWindowDelegate?, guardView: GuardView) {
        self.original = original
        self.guardView = guardView
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if !confirmed, let guardView, guardView.isDirty() {
            guardView.confirm { [weak self, weak sender] close in
                guard close, let self, let sender else { return }
                self.confirmed = true
                sender.performClose(nil)
            }
            return false
        }
        return original?.windowShouldClose?(sender) ?? true
    }

    nonisolated override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || (original?.responds(to: selector) ?? false)
    }

    nonisolated override func forwardingTarget(for selector: Selector!) -> Any? {
        original?.responds(to: selector) == true ? original : super.forwardingTarget(for: selector)
    }
}

/// Every open project window with a guard, for the question at quit.
@MainActor
enum UnsavedShots {
    private static var guards: [ObjectIdentifier: () -> GuardView?] = [:]

    static func register(_ view: GuardView) {
        guards[ObjectIdentifier(view)] = { [weak view] in view }
    }

    static func unregister(_ view: GuardView) {
        guards[ObjectIdentifier(view)] = nil
    }

    static var dirtyWindows: [GuardView] {
        guards.values.compactMap { $0() }.filter { $0.window != nil && $0.isDirty() }
    }

    static func alert(windows: Int = 1) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = windows > 1 ? "Quit without saving your shots?" : "Close without saving your shots?"
        alert.informativeText = windows > 1
            ? "Boards in \(windows) projects have Shot Generator changes that weren’t saved to the board."
            : "Some boards have Shot Generator changes that weren’t saved to the board."
        alert.addButton(withTitle: windows > 1 ? "Quit Without Saving" : "Close Without Saving")
            .hasDestructiveAction = true
        alert.addButton(withTitle: "Keep Editing").keyEquivalent = "\r"
        alert.buttons.first?.keyEquivalent = ""
        return alert
    }
}

/// Asks before quitting with unsaved shots: on the one window that has them, or once for all.
final class StoryboarderAppDelegate: NSObject, NSApplicationDelegate {
    private var typingMonitor: Any?

    /// While a text box has focus, every key without ⌘ or ⌃ is its own: it goes straight to
    /// the text, before the menus' single-key shortcuts (tools, N, D, [ ], …), the window's
    /// key handlers (Space, arrows, WASD) or any button's shortcut can take it. ⌘ shortcuts
    /// (copy, paste, undo, select all) still work as usual.
    func applicationDidFinishLaunching(_ notification: Notification) {
        typingMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
            guard event.modifierFlags.intersection([.command, .control]).isEmpty,
                  let text = event.window?.firstResponder as? NSTextView,
                  text.isEditable
            else { return event }
            text.keyDown(with: event)
            return nil
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let dirty = UnsavedShots.dirtyWindows
        guard !dirty.isEmpty else { return .terminateNow }
        if dirty.count == 1, let view = dirty.first {
            view.window?.makeKeyAndOrderFront(nil)
            view.confirm { quit in sender.reply(toApplicationShouldTerminate: quit) }
            return .terminateLater
        }
        let quit = UnsavedShots.alert(windows: dirty.count).runModal() == .alertFirstButtonReturn
        return quit ? .terminateNow : .terminateCancel
    }

    /// Projects live in their own windows; closing the last one leaves the app running, as
    /// with every Mac document app, and the browser comes back from the Dock.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
#endif
