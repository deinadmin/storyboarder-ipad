import SwiftUI
import PhotosUI
import simd
import ShotKit
import StoryboardKit

/// The Shot Generator: a 3D stage seen through the board's camera, with an add rail on the
/// left, the inspector on the right, a camera strip under the frame and a plan map.
struct ShotGeneratorView: View {
    let model: ShotGeneratorModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var tab: SGInspectorTab = .inspector
    @State private var confirmingExit = false
    @State private var exploring = false
    @State private var pendingBoard: String?
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                SGTopBar(confirmExit: exit, switchBoard: { pendingBoard = $0 }, explore: { exploring = true })
                    .padding(.horizontal, 20)
                    .padding(.top, 10)
                stage
                SGCameraStrip(explore: { exploring = true })
                    .padding(.bottom, 16)
            }
            .overlay(alignment: .leading) { SGAddRail().padding(.leading, 16) }

            SGInspector(tab: $tab)
                .frame(width: 340)
                .frame(maxHeight: .infinity)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                .padding(.vertical, 12)
                .padding(.trailing, 12)
        }
        .background(stageBackground.ignoresSafeArea())
        .overlay(alignment: .top) { toast }
        .environment(model)
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onAppear { focused = true }
        .onKeyPress(phases: .down, action: key)
        .onChange(of: model.selection) { _, new in
            if !new.isEmpty { tab = .inspector }
        }
        .confirmationDialog("Save this shot before closing?", isPresented: $confirmingExit, titleVisibility: .visible) {
            Button("Save to Board \(model.board?.number ?? 0)") {
                Task { await model.saveToBoard(); dismiss() }
            }
            Button("Discard Changes", role: .destructive) { dismiss() }
            Button("Keep Editing", role: .cancel) {}
        }
        .confirmationDialog("Switch boards and discard unsaved changes?", isPresented: Binding(
            get: { pendingBoard != nil }, set: { if !$0 { pendingBoard = nil } }
        ), titleVisibility: .visible) {
            Button("Save, Then Switch") {
                let target = pendingBoard
                Task {
                    await model.saveToBoard()
                    if let target { model.switchBoard(target) }
                }
            }
            Button("Discard and Switch", role: .destructive) { if let b = pendingBoard { model.switchBoard(b) } }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(isPresented: $exploring) {
            SGShotExplorer().environment(model)
        }
        .onChange(of: pendingBoard) { _, uid in
            // Nothing to lose: switch straight away.
            if let uid, !model.dirty { model.switchBoard(uid); pendingBoard = nil }
        }
    }

    private var stageBackground: Color {
        scheme == .dark ? Color(white: 0.09) : Color(white: 0.93)
    }

    private func exit() {
        if model.dirty { confirmingExit = true } else { dismiss() }
    }

    /// The shot, letterboxed to the board's aspect ratio.
    private var stage: some View {
        GeometryReader { geo in
            let avail = CGSize(width: geo.size.width - 120, height: geo.size.height - 16)
            let ar = CGFloat(model.aspect)
            let w = min(avail.width, avail.height * ar)
            let h = w / ar
            ZStack {
                SGViewportView(model: model)
                    .frame(width: w, height: h)
                    .overlay { SGPoseHandlesView() }
                    .overlay { SGFrameGuides() }
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .shadow(color: .black.opacity(0.35), radius: 24, y: 10)
                    .overlay(alignment: .bottomLeading) {
                        if model.showPlan {
                            SGPlanView()
                                .frame(width: min(240, w * 0.3), height: min(240, w * 0.3))
                                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                                .padding(12)
                                .transition(.scale(scale: 0.8, anchor: .bottomLeading).combined(with: .opacity))
                        }
                    }
                    .overlay {
                        if model.saving {
                            ProgressView().controlSize(.large)
                                .padding(24)
                                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        }
                    }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.leading, 40)
        }
    }

    @ViewBuilder private var toast: some View {
        if let text = model.toast {
            Text(text)
                .font(.system(size: 14, weight: .semibold))
                .padding(.horizontal, 18).padding(.vertical, 10)
                .glassEffect(.regular, in: .capsule)
                .padding(.top, 70)
                .transition(.move(edge: .top).combined(with: .opacity))
                .task(id: text) {
                    try? await Task.sleep(for: .seconds(2.2))
                    withAnimation { model.toast = nil }
                }
        }
    }

    /// Hardware keyboard: WASD/QE moves the camera (as on the desktop), ⌫ deletes, Esc deselects.
    private func key(_ press: KeyPress) -> KeyPress.Result {
        let step = press.modifiers.contains(.shift) ? 0.5 : 0.1
        switch press.key {
        case .delete, .deleteForward:
            guard press.modifiers.isEmpty, !model.selection.isEmpty else { return .ignored }
            model.deleteSelection(); return .handled
        case .escape:
            if model.selectedBone != nil { model.selectedBone = nil } else { model.selection = [] }
            return .handled
        default: break
        }
        guard press.modifiers.subtracting(.shift).isEmpty else { return .ignored }
        switch press.characters.lowercased() {
        case "w": model.moveCamera(right: 0, up: 0, forward: step, coalesce: "key")
        case "s": model.moveCamera(right: 0, up: 0, forward: -step, coalesce: "key")
        case "a": model.moveCamera(right: -step, up: 0, forward: 0, coalesce: "key")
        case "d": model.moveCamera(right: step, up: 0, forward: 0, coalesce: "key")
        case "e": model.moveCamera(right: 0, up: step, forward: 0, coalesce: "key")
        case "q": model.moveCamera(right: 0, up: -step, forward: 0, coalesce: "key")
        case "j": model.look(dYaw: 0.03, dTilt: 0)
        case "l": model.look(dYaw: -0.03, dTilt: 0)
        case "i": model.look(dYaw: 0, dTilt: 0.03)
        case "k": model.look(dYaw: 0, dTilt: -0.03)
        default: return .ignored
        }
        return .handled
    }
}

// MARK: - Top bar

private struct SGTopBar: View {
    @Environment(ShotGeneratorModel.self) private var model
    var confirmExit: () -> Void
    var switchBoard: (String) -> Void
    var explore: () -> Void

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 14) {
            Button(action: confirmExit) {
                Image(systemName: "xmark").font(.system(size: 16, weight: .semibold)).frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("Close Shot Generator")

            Menu {
                ForEach(model.session.boards) { b in
                    Button {
                        switchBoard(b.uid)
                    } label: {
                        Label("Board \(b.number) · Shot \(b.shot)", systemImage: b.shotGeneratorData != nil ? "cube.transparent" : "square")
                    }
                }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Shot Generator").font(Theme.title(19))
                    HStack(spacing: 4) {
                        Text("BOARD \(model.board?.number ?? 0) · SHOT \(model.board?.shot ?? "")")
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                        if model.dirty { Circle().fill(Theme.tally).frame(width: 6, height: 6).padding(.leading, 4) }
                    }
                    .font(Theme.mono(11)).foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Choose Board")

            Spacer(minLength: 12)

            HStack(spacing: 0) {
                Button { model.undo() } label: { Image(systemName: "arrow.uturn.backward").frame(width: 44, height: 40) }
                    .disabled(!model.canUndo).keyboardShortcut("z", modifiers: .command).accessibilityLabel("Undo")
                Button { model.redo() } label: { Image(systemName: "arrow.uturn.forward").frame(width: 44, height: 40) }
                    .disabled(!model.canRedo).keyboardShortcut("z", modifiers: [.command, .shift]).accessibilityLabel("Redo")
            }
            .buttonStyle(.plain)
            .font(.system(size: 15, weight: .semibold))
            .glassEffect(.regular.interactive(), in: .capsule)

            Menu {
                Picker("Shading", selection: Binding(get: { model.scene.world.shadingMode }, set: { v in model.updateWorld { $0.shadingMode = v } })) {
                    ForEach(SGShading.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Divider()
                Toggle("Map", systemImage: "map", isOn: Binding(get: { model.showPlan }, set: { v in withAnimation(Theme.snap) { model.showPlan = v } }))
                Toggle("Joint Handles", systemImage: "figure.walk", isOn: $model.posing)
                Divider()
                Button("Shot Explorer…", systemImage: "sparkles.rectangle.stack", action: explore)
                Divider()
                Button("Duplicate", systemImage: "plus.square.on.square") { model.duplicateSelection() }
                    .keyboardShortcut("d", modifiers: .command).disabled(model.selection.isEmpty)
                Button("Group", systemImage: "square.stack.3d.up") { model.group() }
                    .keyboardShortcut("g", modifiers: .command).disabled(model.selection.count < 2)
                Button("Select None") { model.selection = [] }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 16, weight: .semibold)).frame(width: 44, height: 40)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .capsule)
            .accessibilityLabel("View Options")

            Button {
                Task { await model.insertAsNewBoard() }
            } label: {
                Label("Insert as New Board", systemImage: "rectangle.stack.badge.plus").font(.system(size: 14, weight: .semibold))
            }
            .buttonStyle(.glass)
            .controlSize(.large)
            .disabled(model.saving)
            .keyboardShortcut("s", modifiers: [.command, .shift])

            Button {
                Task { await model.saveToBoard() }
            } label: {
                Label("Save to Board", systemImage: "square.and.arrow.down").font(.system(size: 14, weight: .semibold))
            }
            .buttonStyle(.glassProminent)
            .tint(Theme.tally)
            .controlSize(.large)
            .disabled(model.saving)
            .keyboardShortcut("s", modifiers: .command)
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
        .padding(.vertical, 8)
        .padding(.horizontal, 6)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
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
    }
}

// MARK: - Camera strip

private struct SGCameraStrip: View {
    @Environment(ShotGeneratorModel.self) private var model
    var explore: () -> Void

    var body: some View {
        @Bindable var model = model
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
                Label("Shot Size", systemImage: "person.crop.rectangle").font(.system(size: 14, weight: .medium))
            }
            .buttonStyle(.plain)

            Menu {
                Section("Camera Angle") {
                    ForEach(SGShotAngle.allCases) { a in Button(a.title) { model.frame(size: nil, angle: a) } }
                }
            } label: {
                Label("Angle", systemImage: "angle").font(.system(size: 14, weight: .medium))
            }
            .buttonStyle(.plain)

            Divider().frame(height: 22)

            Button(action: explore) {
                Label("Explore", systemImage: "sparkles.rectangle.stack").font(.system(size: 14, weight: .medium))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 20)
        .frame(height: 50)
        .glassEffect(.regular, in: .capsule)
        .padding(.leading, 40)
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
            .navigationBarTitleDisplayMode(.inline)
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
