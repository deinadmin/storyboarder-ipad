import SwiftUI
#if os(macOS)
import AppKit
#endif
import PhotosUI
import simd
import ShotKit
import StoryboardKit

// The Shot Generator is a workspace mode, like Draw and Boards: the board flies into the 3D
// viewport in the middle, the add rail slides in on the left, the inspector on the right and
// the camera strip along the bottom. The top bar carries its board picker and save buttons.

extension BoardLayout {
    static let sgInspectorWidth: CGFloat = 340
    /// The map under the inspector: as wide as it, a little less tall.
    static let sgMapHeight: CGFloat = 270
    /// The inspector's margins: below the top bar, off the right edge.
    static let sgInspectorInsets = EdgeInsets(top: Chrome.top(76), leading: 0, bottom: 16, trailing: 16)

    /// Room around the viewport for the add rail (left), the inspector (right), the top bar and
    /// the camera strip. `sidebar` runs from 0 (closed: as much room on the right as on the
    /// left) to 1 (open), so the layout can be sampled mid-transition.
    static func sgStageInsets(sidebar: Double) -> EdgeInsets {
        let closed: CGFloat = 112, open = sgInspectorWidth + sgInspectorInsets.trailing + 28
        return EdgeInsets(top: Chrome.top(88), leading: 112, bottom: 92, trailing: closed + (open - closed) * sidebar)
    }

    /// The 3D viewport: the board's frame, as large as the room around the chrome allows.
    static func shotGenerator(in size: CGSize, aspect: Double, sidebar: Double) -> CGRect {
        let i = sgStageInsets(sidebar: sidebar)
        return fit(CGRect(origin: .zero, size: size).inset(top: i.top, left: i.leading, bottom: i.bottom, right: i.trailing), aspect)
    }

    /// The chrome's margin off the screen edges (the joystick's corner, the inspector).
    static let sgEdge: CGFloat = 16

    /// The camera strip's room: right of the joystick in the bottom-left corner, up to the
    /// sidebar (or the screen edge once it is closed). The strip is centred in it. In portrait
    /// the joystick stands above the strip instead, so the strip takes the full width.
    static func sgStripInsets(sidebar: Bool, portrait: Bool = false) -> EdgeInsets {
        let joystick = portrait ? sgEdge : SGJoystick.width + 2 * sgEdge
        let right = sidebar ? sgInspectorWidth + sgInspectorInsets.trailing + sgEdge : sgEdge
        return EdgeInsets(top: 0, leading: joystick, bottom: sgEdge, trailing: right)
    }

    /// The size of the 3D view: large enough for the world to reach every edge of the screen
    /// with the sidebar open or closed, so the view never resizes while the sidebar moves (only
    /// its position and field of view follow the shot).
    static func sgCanvasSize(in size: CGSize, aspect: Double, safeArea: EdgeInsets) -> CGSize {
        let a = sgCanvas(around: shotGenerator(in: size, aspect: aspect, sidebar: 0), in: size, safeArea: safeArea)
        let b = sgCanvas(around: shotGenerator(in: size, aspect: aspect, sidebar: 1), in: size, safeArea: safeArea)
        return CGSize(width: max(a.width, b.width), height: max(a.height, b.height))
    }

    /// The 3D world behind the Shot Generator: centred on the shot (a camera can't shift its
    /// lens) and just large enough to reach every edge of the screen, safe areas included.
    static func sgCanvas(around shot: CGRect, in size: CGSize, safeArea s: EdgeInsets) -> CGRect {
        let screen = CGRect(x: -s.leading, y: -s.top, width: size.width + s.leading + s.trailing,
                            height: size.height + s.top + s.bottom)
        let halfW = max(shot.midX - screen.minX, screen.maxX - shot.midX)
        let halfH = max(shot.midY - screen.minY, screen.maxY - shot.midY)
        return CGRect(x: shot.midX - halfW, y: shot.midY - halfH, width: 2 * halfW, height: 2 * halfH).integral
    }
}

extension BoardShadow {
    /// The Shot Generator's viewport.
    static let viewport = BoardShadow(black: 0.3, radius: 24, y: 10)
}

/// The Shot Generator's own picture: the 3D world fills the whole screen, and the active
/// camera's frame sits in it, lit, where the board lands; the world around the frame is what
/// the camera would see if its frame were larger, dimmed, and can be dragged like the shot.
/// Until the 3D view is ready (the first visit builds it, about a second), and for a moment
/// each time it comes back on screen, the board's own picture stands in for the frame, so the
/// board that flew in never blinks.
struct ShotGeneratorStage: View {
    @Environment(ProjectSession.self) private var session
    @Environment(\.colorScheme) private var scheme
    /// The Shot Generator is the mode on screen.
    var active: Bool
    /// The board is in flight: the stage stays hidden until it lands.
    var flying: Bool
    /// The 3D view is up and drawing: the stand-in picture can go.
    @State private var revealed = false

    static let radius: CGFloat = 6

    var body: some View {
        GeometryReader { geo in
            SGStageLayout(sidebar: session.sgSidebar ? 1 : 0, size: geo.size, safeArea: geo.safeAreaInsets,
                          active: active, revealed: revealed)
        }
        .opacity(flying ? 0 : 1)
        .animation(nil, value: flying)      // hand over to and from the flying picture instantly
        .task(id: active && !flying) {
            guard active, !flying else { return }
            if session.shotGenerator == nil {
                // Let the landed board and the spinner draw before RealityKit takes the main thread.
                try? await Task.sleep(for: .milliseconds(60))
                guard !Task.isCancelled else { return }
                withAnimation(.flight) { session.prepareShotGenerator() }
            }
            // A 3D view coming (back) on screen needs a frame or two before it has drawn.
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled, session.shotGenerator != nil else { return }
            withAnimation(.easeOut(duration: 0.22)) { revealed = true }
        }
    }
}

/// The stage laid out for a sidebar position. `sidebar` is animatable, so while the sidebar
/// slides the shot's frame, the 3D view's position and its field of view are all recomputed
/// each frame from the very same spring value: the picture inside the frame stays exactly the
/// shot and simply grows, and the world around it is only the extension.
private struct SGStageLayout: View, Animatable {
    @Environment(ProjectSession.self) private var session
    var sidebar: Double
    var size: CGSize
    var safeArea: EdgeInsets
    var active: Bool
    var revealed: Bool

    var animatableData: Double {
        get { sidebar }
        set { sidebar = newValue }
    }

    var body: some View {
        let rect = BoardLayout.shotGenerator(in: size, aspect: session.aspectRatio, sidebar: sidebar)
        let canvasSize = BoardLayout.sgCanvasSize(in: size, aspect: session.aspectRatio, safeArea: safeArea)
        // Centred on the shot (a camera can't shift its lens).
        let canvas = CGRect(x: rect.midX - canvasSize.width / 2, y: rect.midY - canvasSize.height / 2,
                            width: canvasSize.width, height: canvasSize.height)
        // The shot's frame in the 3D view's own coordinates.
        let shot = rect.offsetBy(dx: -canvas.minX, dy: -canvas.minY)
        let model = session.shotGenerator
        // Refit the camera before the overlays below project through it.
        let _ = model?.viewport.frameShot(shot, in: canvas.size)
        ZStack {
                if !revealed, let board = session.currentBoard {
                    BoardImage(board: board, maxPixel: 2048)
                        .frame(width: rect.width, height: rect.height)
                        .clipShape(.rect(cornerRadius: ShotGeneratorStage.radius))
                        .background {
                            // Cast by a plain shape: shadowing the picture would cost an offscreen pass.
                            let s = BoardShadow.viewport
                            RoundedRectangle(cornerRadius: ShotGeneratorStage.radius)
                                .fill(.white)
                                .shadow(color: .black.opacity(s.black), radius: s.radius, y: s.y)
                        }
                        .position(x: rect.midX, y: rect.midY)
                }
                if let model {
                    SGViewportView(model: model, shot: shot, canvas: canvas.size)
                        .overlay { SGShotFrame(shot: shot, radius: ShotGeneratorStage.radius) }
                        .overlay { SGObjectGizmo() }
                        .overlay { SGPoseHandlesView() }
                        .frame(width: canvas.width, height: canvas.height)
                        .position(x: canvas.midX, y: canvas.midY)
                        .opacity(revealed ? 1 : 0)
                        .allowsHitTesting(revealed && active)
                        .environment(model)
                }
                if model == nil || model?.saving == true {
                    ProgressView().controlSize(.large)
                        .padding(24)
                        .glassEffect(.regular, in: .circle)
                        .transition(.opacity)
                        .position(x: rect.midX, y: rect.midY)
                }
            }
        .environment(\.sgShotFrame, shot)
    }
}

extension EnvironmentValues {
    /// The shot's frame inside the 3D view. Overlays that project into the view read it, so
    /// they follow the view as it refits (e.g. while the sidebar slides).
    @Entry var sgShotFrame: CGRect = .zero
}

/// The Shot Generator's chrome around the stage: add rail, inspector, camera strip and toasts.
struct ShotGeneratorChrome: View {
    @Environment(ProjectSession.self) private var session
    /// The Shot Generator is the mode on screen: the chrome slides in.
    var visible: Bool
    @State private var tab: SGInspectorTab = .inspector
    @State private var portrait = false
    @State private var stripHeight: CGFloat = 56

    var body: some View {
        let model = session.shotGenerator
        ZStack {
            // The model is handed to each piece inside the branch, not around the ZStack, so the
            // pieces sliding out after a mode change still have it while they leave.
            if visible, let model {
                SGAddRail()
                    .environment(model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .padding(.leading, 16)
                    .transition(SlideOff(edge: .leading))

                // The camera joystick, set into the bottom-left corner; the camera strip keeps
                // to its right. In portrait there isn't the width for both side by side, so the
                // joystick stands on top of the strip.
                SGJoystick()
                    .environment(model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .padding(.leading, BoardLayout.sgEdge)
                    .padding(.bottom, BoardLayout.sgEdge + (portrait ? stripHeight + 12 : 0))
                    .transition(SlideOff(edge: .leading))
            }
            // The right column: the inspector, and under it the map, which keeps the whole
            // viewport clear. Hiding the map gives the inspector its height back. The top bar's
            // sidebar button hides the whole column, and the viewport grows into its room.
            if visible, session.sgSidebar, let model {
                let i = BoardLayout.sgInspectorInsets
                let panel = RoundedRectangle(cornerRadius: 26, style: .continuous)
                VStack(spacing: 12) {
                    SGInspector(tab: $tab)
                        // Exactly the column's width, whatever a tab's rows would like.
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .containerShape(panel)
                        .clipShape(panel)
                        .glassEffect(.regular, in: panel)
                    if model.showPlan {
                        SGPlanView()
                            .clipShape(panel)
                            .frame(height: BoardLayout.sgMapHeight)
                            .glassEffect(.regular, in: panel)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .environment(model)
                .frame(width: BoardLayout.sgInspectorWidth)
                .padding(.top, i.top).padding(.bottom, i.bottom).padding(.trailing, i.trailing)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .transition(SlideOff(edge: .trailing, distance: BoardLayout.sgInspectorWidth + 80))
            }
            if visible, let model {
                // Centred between the joystick and the sidebar (or the screen edge once the
                // sidebar is closed); it glides with the sidebar's spring.
                let s = BoardLayout.sgStripInsets(sidebar: session.sgSidebar, portrait: portrait)
                SGCameraStrip(iconsOnly: portrait)
                    .environment(model)
                    // Free to take the room it is offered: it drops its labels when that is short.
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self, of: \.size.height) { stripHeight = $0 }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.leading, s.leading).padding(.trailing, s.trailing)
                    .padding(.bottom, s.bottom)
                    .transition(SlideOff(edge: .bottom))

                SGToast()
                    .environment(model)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, Chrome.top(70))
            }
        }
        .onGeometryChange(for: Bool.self, of: { $0.size.height > $0.size.width }) { new in
            withAnimation(Theme.panel) { portrait = new }
        }
        .onChange(of: model?.selection) { _, new in
            if new?.isEmpty == false { tab = .inspector }
        }
        .sheet(isPresented: Binding(get: { model?.exploring == true }, set: { model?.exploring = $0 })) {
            if let model { SGShotExplorer().environment(model) }
        }
    }
}

private struct SGToast: View {
    @Environment(ShotGeneratorModel.self) private var model

    var body: some View {
        ZStack {
            if let text = model.toast {
                Text(text)
                    .font(.system(size: 14, weight: .semibold))
                    .padding(.horizontal, 18).padding(.vertical, 10)
                    .glassEffect(.regular, in: .capsule)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task(id: text) {
                        try? await Task.sleep(for: .seconds(2.2))
                        withAnimation { model.toast = nil }
                    }
            }
        }
        .animation(.smooth(duration: 0.3), value: model.toast)
    }
}

// MARK: - Top bar pieces

/// The line under the project title in the Shot Generator: which board's shot is open, as a
/// menu of every board. Picking one makes it the current board and opens its shot.
struct SGBoardPicker: View {
    @Environment(ProjectSession.self) private var session

    var body: some View {
        let unsaved = session.shotGenerator?.unsaved ?? []
        Menu {
            ForEach(Array(session.boards.enumerated()), id: \.element.uid) { index, b in
                Button {
                    withAnimation(Theme.snap) { session.select(index) }
                } label: {
                    let title = "Board \(b.number) · Shot \(b.shot)" + (unsaved.contains(b.uid) ? " · Edited" : "")
                    if index == session.currentIndex {
                        Label(title, systemImage: "checkmark")
                    } else {
                        Label(title, systemImage: b.shotGeneratorData != nil ? "cube.transparent" : "square.dashed")
                    }
                }
            }
        } label: {
            #if os(macOS)
            // The window title's second line.
            HStack(spacing: 4) {
                if let b = session.currentBoard {
                    Text("Board \(b.number) of \(session.boards.count) · Shot \(b.shot)")
                        .contentTransition(.numericText())
                    if unsaved.contains(b.uid) {
                        Circle().fill(Theme.tally).frame(width: 6, height: 6)
                            .accessibilityLabel("Unsaved changes")
                    }
                }
                Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold))
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .contentShape(.rect)
            #else
            HStack(spacing: 5) {
                if let b = session.currentBoard {
                    Text("BOARD \(b.number)/\(session.boards.count) · SHOT \(b.shot)")
                        .contentTransition(.numericText())
                }
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
                if let uid = session.currentBoard?.uid, unsaved.contains(uid) {
                    Circle().fill(Theme.tally).frame(width: 6, height: 6)
                        .padding(.leading, 2)
                        .accessibilityLabel("Unsaved changes")
                }
            }
            .contentShape(.rect)
            #endif
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        #if os(macOS)
        .menuIndicator(.hidden)
        .fixedSize()
        #endif
        .accessibilityLabel("Choose Board")
        .help("Choose Board")
    }
}

/// The Shot Generator's view options and scene commands (the top bar's ellipsis).
struct SGMoreMenu: View {
    @Environment(ProjectSession.self) private var session
    var ink: Color

    var body: some View {
        let model = session.shotGenerator
        Menu {
            if let model {
                @Bindable var model = model
                Picker("Shading", selection: Binding(get: { model.scene.world.shadingMode }, set: { v in model.updateWorld { $0.shadingMode = v } })) {
                    ForEach(SGShading.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Divider()
                Toggle("Map", systemImage: "map", isOn: Binding(get: { model.showPlan }, set: { v in withAnimation(Theme.snap) { model.showPlan = v } }))
                Toggle("Joint Handles", systemImage: "figure.walk", isOn: $model.posing)
                Divider()
                Button("Shot Explorer…", systemImage: "sparkles.rectangle.stack") { model.exploring = true }
                Divider()
                Button("Duplicate", systemImage: "plus.square.on.square") { model.duplicateSelection() }
                    .keyboardShortcut("d", modifiers: .command).disabled(model.selection.isEmpty)
                Button("Group", systemImage: "square.stack.3d.up") { model.group() }
                    .keyboardShortcut("g", modifiers: .command).disabled(model.selection.count < 2)
                Button("Select None") { model.selection = [] }
                Divider()
                Button("Revert to Saved Shot", systemImage: "arrow.counterclockwise", role: .destructive) { model.revertToSaved() }
                    .disabled(!model.dirty)
            }
        } label: {
            ToolbarGlyph(title: "Shot Options", symbol: "ellipsis", ink: ink)
        }
        .toolbarMenuChrome()
        .disabled(model == nil)
        .accessibilityLabel("Shot Options")
        .help("Shot Options")
    }
}

/// The camera keys held down, and the loop that glides the camera while any is.
final class SGHeldKeys {
    var keys: [Character: Bool] = [:]        // key → Shift held when it went down
    var task: Task<Void, Never>?
}

extension ShotGeneratorModel {
    /// Hardware keyboard: WASD/QE moves the camera (as on the desktop), IJKL looks, ⌫ deletes,
    /// Esc deselects. A press nudges once; held, the camera keeps gliding until it is let go
    /// (Shift: faster). Several keys combine, so W and D together move diagonally.
    func handleKey(_ press: KeyPress) -> KeyPress.Result {
        let key = press.characters.lowercased().first
        let isCameraKey = key.map { "wasdeqjlik".contains($0) } ?? false

        if press.phase == .up {
            guard let key, isCameraKey else { return .ignored }
            heldKeys.keys[key] = nil
            if heldKeys.keys.isEmpty { stopKeyMotion() }
            return .handled
        }
        if press.phase == .repeat { return isCameraKey ? .handled : .ignored }

        switch press.key {
        case .delete, .deleteForward:
            guard press.modifiers.isEmpty, !selection.isEmpty else { return .ignored }
            deleteSelection(); return .handled
        case .escape:
            if selectedBone != nil { selectedBone = nil; return .handled }
            if !selection.isEmpty { selection = []; return .handled }
            return .ignored
        default: break
        }
        guard press.modifiers.subtracting(.shift).isEmpty, let key, isCameraKey else { return .ignored }
        let fast = press.modifiers.contains(.shift)
        // The first nudge at once, so a tap still moves exactly one step.
        let step = fast ? 0.5 : 0.1
        let turn = 0.03
        apply(key, move: step, turn: turn)
        heldKeys.keys[key] = fast
        startKeyMotion()
        return .handled
    }

    /// Stops gliding (keys released, or the window or mode left while they were down).
    func stopKeyMotion() {
        heldKeys.keys = [:]
        heldKeys.task?.cancel()
        heldKeys.task = nil
    }

    private func apply(_ key: Character, move: Double, turn: Double) {
        switch key {
        case "w": moveCamera(right: 0, up: 0, forward: move, coalesce: "key")
        case "s": moveCamera(right: 0, up: 0, forward: -move, coalesce: "key")
        case "a": moveCamera(right: -move, up: 0, forward: 0, coalesce: "key")
        case "d": moveCamera(right: move, up: 0, forward: 0, coalesce: "key")
        case "e": moveCamera(right: 0, up: move, forward: 0, coalesce: "key")
        case "q": moveCamera(right: 0, up: -move, forward: 0, coalesce: "key")
        case "j": look(dYaw: turn, dTilt: 0)
        case "l": look(dYaw: -turn, dTilt: 0)
        case "i": look(dYaw: 0, dTilt: turn)
        case "k": look(dYaw: 0, dTilt: -turn)
        default: break
        }
    }

    private func startKeyMotion() {
        guard heldKeys.task == nil else { return }
        heldKeys.task = Task { @MainActor [weak self] in
            // A short pause first, so a tap stays a single step; then a steady glide,
            // frame-rate independent: 1.5 m/s (5 with Shift), 70°/s turning.
            try? await Task.sleep(for: .milliseconds(220))
            let clock = ContinuousClock()
            var last = clock.now
            while !Task.isCancelled, let self, !self.heldKeys.keys.isEmpty {
                #if os(macOS)
                // A key let go while the window was in the background never reports its release.
                if NSApp.keyWindow == nil { self.stopKeyMotion(); return }
                #endif
                let now = clock.now
                let dt = min(Double((now - last) / .seconds(1)), 0.05)
                last = now
                for (key, fast) in self.heldKeys.keys {
                    self.apply(key, move: (fast ? 5 : 1.5) * dt, turn: 1.2 * dt)
                }
                try? await Task.sleep(for: .milliseconds(8))
            }
        }
    }
}

// MARK: - Add rail

private struct SGAddRail: View {
    @Environment(ShotGeneratorModel.self) private var model
    @State private var showObjects = false
    @State private var showCharacters = false
    @State private var photo: PhotosPickerItem?

    var body: some View {
        VStack(spacing: 4) {
            railButton("Character", "figure.stand") { showCharacters = true }
                // The rail hugs the left edge: open to the right, into the viewport.
                .popover(isPresented: $showCharacters, arrowEdge: .leading) {
                    SGCharacterLibrary { showCharacters = false }.environment(model)
                        .frame(width: 400, height: 460)
                        .presentationCompactAdaptation(.popover)
                }
            railButton("Object", "cube") { showObjects = true }
                .popover(isPresented: $showObjects, arrowEdge: .leading) {
                    SGObjectLibrary { id in model.addObject(model: id); showObjects = false }
                        .environment(model).frame(width: 460, height: 540)
                        .presentationCompactAdaptation(.popover)
                }
            railButton("Light", "lightbulb") { model.addLight() }
            railButton("Volume", "cloud.rain") { model.addVolume() }
            PhotosPicker(selection: $photo, matching: .images) {
                VStack(spacing: 3) {
                    Image(systemName: "photo").font(.system(size: 18, weight: .medium))
                    Text("Image").font(.system(size: 9.5, weight: .medium))
                }
                .frame(width: 58, height: 52)
                .contentShape(Rectangle())
                .modifier(SGRailHover())
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button("Placeholder Image", systemImage: "photo") { model.addImage() }
            }
            .onChange(of: photo) { _, item in
                guard let item else { return }
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self), let cg = ImageDecoding.image(data: data, maxPixel: 2048) {
                        model.selection = []
                        model.importImage(cg)
                    }
                    photo = nil
                }
            }
            Divider().frame(width: 28).padding(.vertical, 4)
            railButton("Camera", "video.badge.plus") { model.addCamera() }
        }
        // One inset all round, so the hover plate can sit concentric in every corner.
        .padding(SGRailHover.inset)
        .containerShape(RoundedRectangle(cornerRadius: SGRailHover.railRadius, style: .continuous))
        .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: SGRailHover.railRadius, style: .continuous))
    }

    private func railButton(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { railLabel(title, icon) }
            .buttonStyle(.plain)
            .accessibilityLabel("Add \(title)")
    }

    private func railLabel(_ title: String, _ icon: String) -> some View {
        VStack(spacing: 3) {
            Image(systemName: icon).font(.system(size: 18, weight: .medium))
            Text(title).font(.system(size: 9.5, weight: .medium))
        }
        .frame(width: 58, height: 52)
        .contentShape(Rectangle())
        .modifier(SGRailHover())
    }
}

/// A soft grey plate behind the rail item under the pointer, rounded to sit concentric in the
/// rail's corners (the rail's radius less its inset), like the hover in the Draw tool rail.
private struct SGRailHover: ViewModifier {
    static let railRadius: CGFloat = 24
    static let inset: CGFloat = 6
    @State private var hovering = false
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: Self.railRadius - Self.inset, style: .continuous)
                    .fill((scheme == .dark ? Color.white : Color.black).opacity(hovering ? 0.08 : 0))
            }
            .animation(.easeOut(duration: 0.12), value: hovering)
            .onHover { hovering = $0 }
    }
}

// MARK: - Camera strip

private struct SGCameraStrip: View {
    @Environment(ShotGeneratorModel.self) private var model
    /// Icons only, whatever the room (portrait, where the joystick stands over the strip).
    var iconsOnly = false

    /// The strip's width with its labels, measured whenever it shows them.
    @State private var fullWidth: CGFloat?
    /// The room the chrome gives the strip.
    @State private var available: CGFloat = .infinity

    private static let inset: CGFloat = 20

    var body: some View {
        // The full strip where it fits; where it doesn't (a smaller iPad with the sidebar open),
        // Shot Size, Angle and Explore show only their icons. Decided from two measurements
        // rather than ViewThatFits: that built and sized a second strip, and the two system
        // sliders kept re-laying each other out, which hung the main thread. The full width is
        // only taken while the labels show, so it never depends on the choice it drives.
        let compact = iconsOnly || (fullWidth ?? 0) + 2 * Self.inset > available
        content(compact: compact)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { w in
                if !compact { fullWidth = w }
            }
            .padding(.horizontal, Self.inset)
            .frame(height: 50)
            .glassEffect(.regular.interactive(), in: .capsule)
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { available = $0 }
    }

    private func label(_ title: String, _ icon: String, compact: Bool) -> some View {
        Label(title, systemImage: icon)
            .font(.system(size: compact ? 16 : 14, weight: .medium))
            .labelStyle(StripLabelStyle(compact: compact))
            .help(title)
            .accessibilityLabel(title)
    }

    private func content(compact: Bool) -> some View {
        HStack(spacing: 14) {
            Menu {
                ForEach(model.scene.cameras) { c in
                    Button { model.setActiveCamera(c.id) } label: {
                        if c.id == model.scene.activeCamera { Label(model.displayName(c), systemImage: "checkmark") } else { Text(model.displayName(c)) }
                    }
                }
                Divider()
                Button("New Camera from This View", systemImage: "video.badge.plus") { model.addCamera() }
            } label: {
                HStack(spacing: 6) {
                    Circle().fill(Theme.tally).frame(width: 7, height: 7)
                    Text(model.activeCamera.map(model.displayName) ?? "Camera").font(.system(size: 14, weight: .semibold))
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)

            Divider().frame(height: 22)

            HStack(spacing: 8) {
                Image(systemName: "camera.aperture").foregroundStyle(.secondary)
                Slider(value: Binding(get: { log(model.focalLength) }, set: { model.focalLength = exp($0) }), in: log(8) ... log(300))
                    .frame(width: 150)
                    .tint(Theme.tally)
                    .accessibilityLabel("Focal Length")
                Menu {
                    ForEach(SGLens.presets, id: \.self) { mm in Button("\(Int(mm)) mm") { model.focalLength = mm } }
                } label: {
                    Text(String(format: "%.0f mm", model.focalLength))
                        .font(Theme.mono(13, weight: .semibold)).monospacedDigit()
                        .frame(width: 62, alignment: .leading)
                }
                .buttonStyle(.plain)
            }

            Divider().frame(height: 22)

            Menu {
                Section("Shot Size") {
                    ForEach(SGShotSize.allCases) { s in Button(s.rawValue) { model.frame(size: s, angle: nil) } }
                }
            } label: {
                label("Shot Size", "person.crop.rectangle", compact: compact)
            }
            .buttonStyle(.plain)

            Menu {
                Section("Camera Angle") {
                    ForEach(SGShotAngle.allCases) { a in Button(a.title) { model.frame(size: nil, angle: a) } }
                }
            } label: {
                label("Angle", "angle", compact: compact)
            }
            .buttonStyle(.plain)

            // Exploring frames shots around a character: offered only once a visible one is in
            // the scene, as `exploreShots` needs.
            if model.scene.characters.contains(where: \.visible) {
                Divider().frame(height: 22)

                Button { model.exploring = true } label: {
                    label("Explore", "sparkles.rectangle.stack", compact: compact)
                }
                .buttonStyle(.plain)
                .transition(.opacity.combined(with: .scale(scale: 0.8)))
            }
        }
        .fixedSize()
        .animation(.snappy(duration: 0.25), value: model.scene.characters.contains(where: \.visible))
    }
}

/// Title and icon, or the icon alone when the camera strip is short of room.
private struct StripLabelStyle: LabelStyle {
    var compact: Bool

    func makeBody(configuration: Configuration) -> some View {
        if compact {
            configuration.icon.frame(minWidth: 28, minHeight: 28).contentShape(.rect)
        } else {
            Label(configuration)
        }
    }
}

/// The camera's frame in the full-screen 3D world. The world outside it is washed with the
/// room's own colour (light paper in light mode, so the glass panels sit on a light ground; the
/// dark stage in dark mode), and the frame casts the board's shadow onto that wash, so it reads
/// as the board lying over the world it was cut from. Inside: the monitor's guides.
struct SGShotFrame: View {
    /// The frame, in this view's coordinates.
    var shot: CGRect
    var radius: CGFloat
    @Environment(\.colorScheme) private var scheme

    /// How strongly the world outside the frame is washed: enough to keep the top bar's title
    /// and the glass panels readable over it.
    static func wash(_ scheme: ColorScheme) -> (color: Color, opacity: Double) {
        scheme == .dark ? (Theme.stage, 0.6) : (Theme.paper, 0.62)
    }

    var body: some View {
        let w = Self.wash(scheme)
        Canvas { ctx, size in
            let frame = Path(roundedRect: shot, cornerRadius: radius)
            var outside = Path(CGRect(origin: .zero, size: size))
            outside.addPath(frame)
            ctx.fill(outside, with: .color(w.color.opacity(w.opacity)), style: FillStyle(eoFill: true))
            // The board's own shadow, cast outward only: draw it under a filled frame, then
            // cut the frame back out so the shot itself stays untouched.
            let s = BoardShadow.viewport
            ctx.drawLayer { layer in
                layer.addFilter(.shadow(color: .black.opacity(scheme == .dark ? 0.6 : s.black), radius: s.radius, y: s.y))
                layer.fill(frame, with: .color(.black))
            }
            ctx.blendMode = .clear
            ctx.fill(frame, with: .color(.black))
            ctx.blendMode = .normal
            ctx.stroke(Path(roundedRect: shot.insetBy(dx: -0.5, dy: -0.5), cornerRadius: radius + 0.5),
                       with: .color(scheme == .dark ? .white.opacity(0.25) : .black.opacity(0.12)), lineWidth: 1)
        }
        .overlay(alignment: .topLeading) {
            SGFrameGuides()
                .frame(width: shot.width, height: shot.height)
                .offset(x: shot.minX, y: shot.minY)
        }
        .allowsHitTesting(false)
    }
}

/// Rule-of-thirds guides and the centre mark, like a camera's monitor.
private struct SGFrameGuides: View {
    var body: some View {
        Canvas { ctx, size in
            var p = Path()
            for i in 1 ... 2 {
                let x = size.width * CGFloat(i) / 3, y = size.height * CGFloat(i) / 3
                p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: size.height))
                p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: size.width, y: y))
            }
            ctx.stroke(p, with: .color(.white.opacity(0.18)), lineWidth: 0.75)
            var c = Path()
            let m = CGPoint(x: size.width / 2, y: size.height / 2)
            c.move(to: CGPoint(x: m.x - 8, y: m.y)); c.addLine(to: CGPoint(x: m.x + 8, y: m.y))
            c.move(to: CGPoint(x: m.x, y: m.y - 8)); c.addLine(to: CGPoint(x: m.x, y: m.y + 8))
            ctx.stroke(c, with: .color(.white.opacity(0.4)), lineWidth: 1)
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Shot Explorer

/// A contact sheet of generated framings around a character; tap one to use it.
struct SGShotExplorer: View {
    @Environment(ShotGeneratorModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var shots: [ShotGeneratorModel.ExploredShot] = []
    @State private var loading = true

    var body: some View {
        NavigationStack {
            ScrollView {
                if loading && shots.isEmpty {
                    ProgressView("Composing shots…").padding(.top, 120)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 16)], spacing: 18) {
                    ForEach(shots) { shot in
                        Button {
                            model.adopt(shot)
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Image(uiImage: shot.image)
                                    .resizable()
                                    .aspectRatio(CGFloat(model.aspect), contentMode: .fit)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                Text(shot.label).font(Theme.mono(11)).foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(20)
            }
            .navigationTitle("Shot Explorer")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button("Shuffle", systemImage: "shuffle") { Task { await generate() } }.disabled(loading)
                }
            }
        }
        .task { await generate() }
    }

    private func generate() async {
        loading = true
        shots = await model.exploreShots()
        loading = false
        if shots.isEmpty { dismiss() }
    }
}
