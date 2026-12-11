import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import simd
import ShotKit
import StoryboardKit

enum SGInspectorTab: String, CaseIterable, Identifiable {
    case inspector = "Inspector", scene = "Scene", world = "World"
    var id: String { rawValue }
}

/// The right-hand column: what's selected, the scene outline, and the world settings.
struct SGInspector: View {
    @Environment(ShotGeneratorModel.self) private var model
    @Binding var tab: SGInspectorTab

    var body: some View {
        // The panel's content scrolls the full height, under a floating glass tab picker, so
        // scrolled rows stay visible (softly refracted) behind it.
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                switch tab {
                case .inspector: SGSelectionInspector()
                case .scene: SGOutliner()
                case .world: SGWorldInspector()
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        #if os(macOS)
        // A glass lens bar across the panel, like the mode switch in the title bar: click a tab,
        // or drag along the bar and the lens follows.
        .scrollEdgeEffectStyle(.soft, for: .top)
        .safeAreaInset(edge: .top, spacing: 12) {
            SGTabLens(tab: $tab)
                .padding(.horizontal, 12)
                .padding(.top, 12)
        }
        #else
        .scrollEdgeEffectHidden(true, for: .top)
        .safeAreaInset(edge: .top, spacing: 12) {
            Picker("Panel", selection: $tab) {
                ForEach(SGInspectorTab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(4)
            // Concentric with the panel's corners (set as the container shape by the host).
            .glassEffect(.regular.interactive(), in: ConcentricRectangle(corners: .concentric(minimum: 14), isUniform: true))
            .padding(.horizontal, 10)
            .padding(.top, 10)
        }
        #endif
    }
}

#if os(macOS)
import AppKit

/// Inspector / Scene / World as a glass bar with a sliding lens, the full width of the panel.
private struct SGTabLens: View {
    @Binding var tab: SGInspectorTab
    @State private var width: CGFloat = 0

    private static let tabs = SGInspectorTab.allCases
    private static let height: CGFloat = 34
    private static let pad: CGFloat = 4

    var body: some View {
        let slot = max(0, (width - 2 * Self.pad) / CGFloat(Self.tabs.count))
        let slots = Self.tabs.indices.map { i in
            CGRect(x: Self.pad + CGFloat(i) * slot, y: Self.pad, width: slot, height: Self.height - 2 * Self.pad)
        }
        LensBar(axis: .horizontal, shape: .capsule, slots: slots,
                selected: Self.tabs.firstIndex(of: tab) ?? 0,
                content: { _ in
                    HStack(spacing: 0) {
                        ForEach(Self.tabs) { t in
                            Text(t.rawValue)
                                .font(.system(size: 13, weight: .medium))
                                .frame(width: slot, height: Self.height - 2 * Self.pad)
                                .accessibilityElement()
                                .accessibilityLabel(t.rawValue)
                                .accessibilityAddTraits(t == tab ? [.isButton, .isSelected] : .isButton)
                                .accessibilityAction { tab = t }
                        }
                    }
                    .padding(Self.pad)
                    .frame(maxWidth: .infinity, alignment: .leading)
                },
                onEnd: { i, _ in
                    if Self.tabs.indices.contains(i), Self.tabs[i] != tab { tab = Self.tabs[i] }
                })
        .frame(maxWidth: .infinity)
        .frame(height: Self.height)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}
#endif

// MARK: - Controls

struct SGSection<Content: View>: View {
    var title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title.uppercased())
                .font(Theme.mono(10, weight: .semibold))
                .foregroundStyle(.secondary)
                .kerning(0.6)
            content
        }
    }
}


/// Position fields shared by most objects.
private struct SGPositionControls: View {
    @Environment(ShotGeneratorModel.self) private var model
    var object: SGObject
    var heightRange: ClosedRange<Double> = 0 ... 10

    var body: some View {
        SGSection(title: "Position") {
            SGSlider(title: "X", value: object.x, range: nil, unit: .metres) { v in
                model.update(object.id, coalesce: "x") { $0.x = v }
            }
            SGSlider(title: "Y", value: object.y, range: nil, unit: .metres) { v in
                model.update(object.id, coalesce: "y") { $0.y = v }
            }
            SGSlider(title: "Height", value: object.z, range: heightRange, unit: .metres) { v in
                model.update(object.id, coalesce: "z") { $0.z = v }
            }
        }
    }
}

private struct SGColorRow: View {
    var title: String
    var hex: String
    var set: (String) -> Void

    var body: some View {
        HStack {
            Text(title)
            Spacer(minLength: 8)
            ColorPicker(title, selection: Binding(
                get: { Color(uiColor: PlatformColor(hex: hex)) },
                set: { set(PlatformColor($0).hexString) }
            ), supportsOpacity: false)
            .labelsHidden()
        }
        .font(.system(size: 13))
    }
}

private struct SGHeader: View {
    @Environment(ShotGeneratorModel.self) private var model
    var object: SGObject

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: ShotGeneratorModel.icon(object.type))
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 34, height: 34)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            TextField(model.displayName(object), text: Binding(
                get: { object.name ?? "" },
                set: { v in model.update(object.id, coalesce: "name") { $0.name = v.isEmpty ? nil : v } }
            ))
            .font(.system(size: 17, weight: .semibold))
            .textFieldStyle(.plain)
            .focusEffectDisabled()
            .disabled(object.locked)
            // The name sits on a plate as tall as the icon's, so the two read as one row and
            // the name shows it can be typed over.
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            SGVisibilityToggle(object: object)
            SGLockToggle(object: object)
        }
    }
}

// MARK: - Lock & visibility

extension View {
    /// A locked object's properties stay readable but can't be changed.
    func lockedForEditing(_ locked: Bool) -> some View {
        disabled(locked)
            .opacity(locked ? 0.45 : 1)
            .animation(.easeInOut(duration: 0.2), value: locked)
    }
}

/// The padlock: the shackle closes and opens (Magic Replace between the two fills).
struct SGLockToggle: View {
    @Environment(ShotGeneratorModel.self) private var model
    var object: SGObject

    var body: some View {
        SGIconToggle(action: { model.toggleLocked(object.id) }) {
            Image(systemName: object.locked ? "lock.fill" : "lock.open.fill")
                .contentTransition(.symbolEffect(.replace.magic(fallback: .downUp.byLayer), options: .speed(2)))
                // The open lock is wider (its shackle swings out to the right): pin the body
                // to a fixed leading edge so only the shackle moves.
                .frame(width: 22, alignment: .leading)
                .animation(.snappy(duration: 0.14), value: object.locked)
        }
        .accessibilityLabel(object.locked ? "Unlock" : "Lock")
    }
}

/// The eye: the slash draws across and away (Magic Replace).
struct SGVisibilityToggle: View {
    @Environment(ShotGeneratorModel.self) private var model
    var object: SGObject

    var body: some View {
        SGIconToggle(action: { model.toggleVisible(object.id) }) {
            Image(systemName: object.visible ? "eye" : "eye.slash")
                .contentTransition(.symbolEffect(.replace.magic(fallback: .downUp.byLayer), options: .speed(2)))
                .frame(width: 24)
                .animation(.snappy(duration: 0.14), value: object.visible)
        }
        .accessibilityLabel(object.visible ? "Hide" : "Show")
    }
}

/// A borderless icon button. On the Mac a `Button`'s label is handed to AppKit as a still
/// image, which can only cross-fade or scale a symbol; drawn here instead, it keeps Magic
/// Replace (the shackle swinging open, the slash drawing across).
struct SGIconToggle<Label: View>: View {
    var action: () -> Void
    @ViewBuilder var label: Label

    var body: some View {
        #if os(macOS)
        label
            .font(.system(size: 15))
            .foregroundStyle(.secondary)
            .frame(height: 24)
            .contentShape(.rect)
            .onTapGesture(perform: action)
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
        #else
        Button(action: action) { label }
            .buttonStyle(.borderless)
        #endif
    }
}

/// A setting that is on or off: its name on the left, a switch on the right, in line with the
/// color wells and value fields.
struct SGToggleRow: View {
    var title: String
    @Binding var isOn: Bool

    var body: some View {
        HStack {
            Text(title)
            Spacer(minLength: 8)
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(Theme.tally)
                #if os(macOS)
                .controlSize(.small)
                #endif
        }
        .font(.system(size: 13))
    }
}

// MARK: - Selection

private struct SGSelectionInspector: View {
    @Environment(ShotGeneratorModel.self) private var model

    var body: some View {
        if model.selection.count > 1 {
            VStack(alignment: .leading, spacing: 14) {
                Text("\(model.selection.count) objects").font(.system(size: 17, weight: .semibold))
                HStack {
                    Button("Group", systemImage: "square.stack.3d.up") { model.group() }
                    Button("Duplicate", systemImage: "plus.square.on.square") { model.duplicateSelection() }
                    Button("Delete", systemImage: "trash", role: .destructive) { model.deleteSelection() }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        } else if let o = model.selected {
            SGHeader(object: o)
            Group {
                switch o.type {
                case .camera: SGCameraInspector(camera: o)
                case .character: SGCharacterInspector(character: o)
                case .object: SGObjectInspector(object: o)
                case .light: SGLightInspector(light: o)
                case .volume: SGVolumeInspector(volume: o)
                case .image: SGImageInspector(image: o)
                case .attachable: SGAttachableInspector(attachable: o)
                case .group:
                    Button("Ungroup", systemImage: "square.stack.3d.up.slash") { model.ungroup() }
                        .buttonStyle(.bordered)
                }
            }
            .lockedForEditing(o.locked)
            if o.type != .camera || model.scene.cameras.count > 1 {
                HStack {
                    if o.type != .attachable {
                        Button("Duplicate", systemImage: "plus.square.on.square") { model.duplicateSelection() }
                    }
                    Spacer()
                    Button("Delete", systemImage: "trash", role: .destructive) { model.deleteSelection() }
                        .disabled(o.locked)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .padding(.top, 6)
            }
        } else if let cam = model.activeCamera {
            // Nothing selected: the shot's camera is what you're working with.
            SGHeader(object: cam)
            SGCameraInspector(camera: cam)
                .lockedForEditing(cam.locked)
        }
    }
}

// MARK: Camera

struct SGCameraInspector: View {
    @Environment(ShotGeneratorModel.self) private var model
    var camera: SGObject

    var body: some View {
        let lens = SGLens.focalLength(forFov: camera.fov, aspect: model.aspect)
        if camera.id != model.scene.activeCamera {
            Button("Look Through This Camera", systemImage: "video.badge.checkmark") { model.setActiveCamera(camera.id) }
                .buttonStyle(.borderedProminent)
                .tint(Theme.tally)
        }
        SGSection(title: "Lens") {
            SGSlider(title: "Focal Length", value: lens, range: 8 ... 300, unit: .millimetres) { v in
                let fov = SGLens.fov(forFocalLength: v, aspect: model.aspect)
                model.update(camera.id, coalesce: "lens") { $0.fov = fov }
            }
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(SGLens.presets, id: \.self) { mm in
                        Button("\(Int(mm))") {
                            let fov = SGLens.fov(forFocalLength: mm, aspect: model.aspect)
                            model.update(camera.id) { $0.fov = fov }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .tint(abs(lens - mm) < 0.5 ? Theme.tally : nil)
                    }
                }
            }
            .scrollIndicators(.hidden)
            Text(String(format: "Vertical FOV %.1f°", camera.fov)).font(Theme.mono(11)).foregroundStyle(.secondary)
        }
        SGSection(title: "Orientation") {
            SGSlider(title: "Pan", value: camera.yaw, range: -.pi * 2 ... .pi * 2, unit: .degrees) { v in
                model.update(camera.id, coalesce: "yaw") { $0.yaw = v }
            }
            SGSlider(title: "Tilt", value: camera.tilt, range: -.pi / 2 ... .pi / 2, unit: .degrees) { v in
                model.update(camera.id, coalesce: "tilt") { $0.tilt = v }
            }
            SGSlider(title: "Roll", value: camera.roll, range: -.pi / 4 ... .pi / 4, unit: .degrees) { v in
                model.update(camera.id, coalesce: "roll") { $0.roll = v }
            }
        }
        SGPositionControls(object: camera, heightRange: 0 ... 20)
    }
}

// MARK: Object

private struct SGObjectInspector: View {
    @Environment(ShotGeneratorModel.self) private var model
    var object: SGObject
    @State private var showModels = false
    @State private var uniform = true

    var body: some View {
        SGSection(title: "Model") {
            Button { showModels = true } label: {
                HStack(spacing: 12) {
                    SGFileThumbnail(url: object.model == "box" || SGLibrary.isCustom(object.model) ? nil : model.library.thumbnailURL(object.model, type: .object))
                        .frame(width: 54, height: 54)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    VStack(alignment: .leading) {
                        Text(model.displayName(object)).font(.system(size: 15, weight: .medium))
                        Text("Change Model…").font(.system(size: 12)).foregroundStyle(Theme.tally)
                    }
                    Spacer()
                }
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showModels) {
                SGObjectLibrary { id in
                    model.update(object.id) { $0.model = id }
                    showModels = false
                }
                .frame(width: 440, height: 520)
            }
        }
        SGSection(title: "Size") {
            SGToggleRow(title: "Keep Proportions", isOn: $uniform)
            if uniform {
                SGSlider(title: "Scale", value: object.height, range: 0.05 ... 10, unit: .metres) { v in
                    let k = v / max(object.height, 0.001)
                    model.update(object.id, coalesce: "size") { o in o.width *= k; o.height = v; o.depth *= k }
                }
            } else {
                SGSlider(title: "Width", value: object.width, range: 0.05 ... 10, unit: .metres) { v in model.update(object.id, coalesce: "w") { $0.width = v } }
                SGSlider(title: "Height", value: object.height, range: 0.05 ... 10, unit: .metres) { v in model.update(object.id, coalesce: "h") { $0.height = v } }
                SGSlider(title: "Depth", value: object.depth, range: 0.05 ... 10, unit: .metres) { v in model.update(object.id, coalesce: "d") { $0.depth = v } }
            }
        }
        SGRotationControls(object: object)
        SGPositionControls(object: object)
        SGSection(title: "Look") {
            SGColorRow(title: "Tint", hex: object.tintColor) { v in model.update(object.id, coalesce: "tint") { $0.tintColor = v } }
        }
    }
}

private struct SGRotationControls: View {
    @Environment(ShotGeneratorModel.self) private var model
    var object: SGObject

    var body: some View {
        let r = object.eulerRotation
        SGSection(title: "Rotation") {
            SGSlider(title: "X", value: r.x, range: -.pi ... .pi, unit: .degrees) { v in
                model.update(object.id, coalesce: "rx") { o in var e = o.eulerRotation; e.x = v; o.eulerRotation = e }
            }
            SGSlider(title: "Y", value: r.y, range: -.pi ... .pi, unit: .degrees) { v in
                model.update(object.id, coalesce: "ry") { o in var e = o.eulerRotation; e.y = v; o.eulerRotation = e }
            }
            SGSlider(title: "Z", value: r.z, range: -.pi ... .pi, unit: .degrees) { v in
                model.update(object.id, coalesce: "rz") { o in var e = o.eulerRotation; e.z = v; o.eulerRotation = e }
            }
        }
    }
}

// MARK: Light

private struct SGLightInspector: View {
    @Environment(ShotGeneratorModel.self) private var model
    var light: SGObject

    var body: some View {
        SGSection(title: "Light") {
            SGSlider(title: "Intensity", value: light.intensity, range: 0 ... 2, unit: .percent) { v in model.update(light.id, coalesce: "i") { $0.intensity = v } }
            SGSlider(title: "Angle", value: light.angle, range: 0.05 ... 1.57, unit: .degrees) { v in model.update(light.id, coalesce: "a") { $0.angle = v } }
            SGSlider(title: "Distance", value: light.distance, range: 0.1 ... 30, unit: .metres) { v in model.update(light.id, coalesce: "d") { $0.distance = v } }
            SGSlider(title: "Penumbra", value: light.penumbra, range: 0 ... 1, unit: .percent) { v in model.update(light.id, coalesce: "p") { $0.penumbra = v } }
            SGSlider(title: "Decay", value: light.decay, range: 0 ... 2, unit: .plain) { v in model.update(light.id, coalesce: "decay") { $0.decay = v } }
        }
        SGSection(title: "Aim") {
            SGSlider(title: "Pan", value: light.yaw, range: -.pi * 2 ... .pi * 2, unit: .degrees) { v in model.update(light.id, coalesce: "yaw") { $0.yaw = v } }
            SGSlider(title: "Tilt", value: light.tilt, range: -.pi ... .pi, unit: .degrees) { v in model.update(light.id, coalesce: "tilt") { $0.tilt = v } }
            SGSlider(title: "Roll", value: light.roll, range: -.pi ... .pi, unit: .degrees) { v in model.update(light.id, coalesce: "roll") { $0.roll = v } }
        }
        SGPositionControls(object: light)
    }
}

// MARK: Volume

private struct SGVolumeInspector: View {
    @Environment(ShotGeneratorModel.self) private var model
    var volume: SGObject

    var body: some View {
        SGSection(title: "Layers") {
            let chosen = volume.volumeImageAttachmentIds
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 10) {
                ForEach(SGLibrary.volumeImages, id: \.self) { id in
                    SGTile(title: id, selected: chosen.contains(id)) {
                        model.update(volume.id) { o in
                            var ids = o.volumeImageAttachmentIds
                            if ids.contains(id) { if ids.count > 1 { ids.removeAll { $0 == id } } } else { ids.append(id) }
                            o.volumeImageAttachmentIds = ids
                        }
                    } content: {
                        SGFileThumbnail(url: model.library.imageURL(id, type: .volume, projectFolder: nil), systemImage: "cloud")
                    }
                }
            }
            SGSlider(title: "Number of Layers", value: Double(volume.numberOfLayers), range: 1 ... 12, unit: .count) { v in
                model.update(volume.id, coalesce: "n") { $0.numberOfLayers = Int(v.rounded()) }
            }
            SGSlider(title: "Layer Spacing", value: volume.distanceBetweenLayers, range: 0.1 ... 5, unit: .metres) { v in
                model.update(volume.id, coalesce: "sp") { $0.distanceBetweenLayers = v }
            }
            SGSlider(title: "Opacity", value: volume.opacity, range: 0 ... 1, unit: .percent) { v in model.update(volume.id, coalesce: "o") { $0.opacity = v } }
            ColorPicker("Color", selection: Binding(
                get: { Color(uiColor: PlatformColor(rgb: volume.color)) },
                set: { c in model.update(volume.id, coalesce: "c") { $0.color = PlatformColor(c).rgbInt } }
            ), supportsOpacity: false).font(.system(size: 13))
        }
        SGSection(title: "Size") {
            SGSlider(title: "Width", value: volume.width, range: 0.1 ... 30, unit: .metres) { v in model.update(volume.id, coalesce: "w") { $0.width = v } }
            SGSlider(title: "Height", value: volume.height, range: 0.1 ... 30, unit: .metres) { v in model.update(volume.id, coalesce: "h") { $0.height = v } }
            SGSlider(title: "Depth", value: volume.depth, range: 0.1 ... 30, unit: .metres) { v in model.update(volume.id, coalesce: "d") { $0.depth = v } }
            SGSlider(title: "Rotation", value: volume.yaw, range: -.pi ... .pi, unit: .degrees) { v in model.update(volume.id, coalesce: "yaw") { $0.yaw = v } }
        }
        SGPositionControls(object: volume)
    }
}

// MARK: Image

private struct SGImageInspector: View {
    @Environment(ShotGeneratorModel.self) private var model
    var image: SGObject
    @State private var pick: PhotosPickerItem?

    var body: some View {
        SGSection(title: "Picture") {
            PhotosPicker(selection: $pick, matching: .images) {
                Label("Choose Picture…", systemImage: "photo.on.rectangle")
            }
            .buttonStyle(.bordered)
            .onChange(of: pick) { _, item in
                guard let item else { return }
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self), let cg = ImageDecoding.image(data: data, maxPixel: 2048) {
                        model.importImage(cg)
                    }
                    pick = nil
                }
            }
            SGSlider(title: "Size", value: image.height, range: 0.1 ... 10, unit: .metres) { v in model.update(image.id, coalesce: "h") { $0.height = v } }
            SGSlider(title: "Opacity", value: image.opacity, range: 0 ... 1, unit: .percent) { v in model.update(image.id, coalesce: "o") { $0.opacity = v } }
            SGToggleRow(title: "Visible to Camera", isOn: Binding(get: { image.visibleToCam }, set: { v in model.update(image.id) { $0.visibleToCam = v } }))
        }
        SGRotationControls(object: image)
        SGPositionControls(object: image)
    }
}

// MARK: Attachable

private struct SGAttachableInspector: View {
    @Environment(ShotGeneratorModel.self) private var model
    var attachable: SGObject

    var body: some View {
        SGSection(title: "Attachment") {
            Picker("Bone", selection: Binding(get: { attachable.bindBone ?? "Head" }, set: { v in model.update(attachable.id) { $0.bindBone = v } })) {
                ForEach(["Head", "Neck", "Spine2", "Spine1", "Hips", "LeftHand", "RightHand", "LeftForeArm", "RightForeArm", "LeftFoot", "RightFoot"], id: \.self) { Text($0).tag($0) }
            }
            .font(.system(size: 13))
            SGSlider(title: "Size", value: attachable.size, range: 0.1 ... 3, unit: .percent) { v in model.update(attachable.id, coalesce: "s") { $0.size = v } }
            SGSlider(title: "Offset X", value: attachable.x, range: -0.5 ... 0.5, unit: .metres) { v in model.update(attachable.id, coalesce: "x") { $0.x = v } }
            SGSlider(title: "Offset Y", value: attachable.y, range: -0.5 ... 0.5, unit: .metres) { v in model.update(attachable.id, coalesce: "y") { $0.y = v } }
            SGSlider(title: "Offset Z", value: attachable.z, range: -0.5 ... 0.5, unit: .metres) { v in model.update(attachable.id, coalesce: "z") { $0.z = v } }
        }
        SGRotationControls(object: attachable)
    }
}

// MARK: - Outliner

private struct SGOutliner: View {
    @Environment(ShotGeneratorModel.self) private var model
    /// The row under the pointer (trackpad or mouse).
    @State private var hoveredRow: String?

    var body: some View {
        let top = model.scene.all.filter { $0.group == nil && $0.type != .attachable }
        VStack(spacing: 2) {
            ForEach(top) { o in
                row(o, depth: 0)
                if o.type == .group {
                    ForEach(o.children.compactMap { model.scene[$0] }) { row($0, depth: 1) }
                }
                ForEach(model.scene.all.filter { $0.attachToId == o.id }) { row($0, depth: 1) }
            }
        }
        // Rows reach out to the tab picker's edges (10pt in, against the panel's 16pt).
        .padding(.horizontal, -6)
    }

    private func row(_ o: SGObject, depth: Int) -> some View {
        let selected = model.selection.contains(o.id)
        let active = o.id == model.scene.activeCamera
        return HStack(spacing: 10) {
            Image(systemName: ShotGeneratorModel.icon(o.type))
                .frame(width: 22)
                .foregroundStyle(active ? Theme.tally : .secondary)
            Text(model.displayName(o)).lineLimit(1)
                .opacity(o.visible ? 1 : 0.45)
            if active {
                Text("LIVE").font(Theme.mono(9, weight: .bold)).foregroundStyle(Theme.tally)
            }
            Spacer()
            SGLockToggle(object: o)
            SGVisibilityToggle(object: o)
        }
        .font(.system(size: 14))
        .padding(.leading, CGFloat(depth) * 22 + 14)
        .padding(.trailing, 14)
        .frame(height: 38)
        .background(selected ? Color.primary.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        // The row under the pointer: a lighter plate than the selection's, fading in and out.
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.primary.opacity(hoveredRow == o.id && !selected ? 0.06 : 0))
                .animation(.easeOut(duration: 0.12), value: hoveredRow)
        }
        .onHover { inside in
            if inside { hoveredRow = o.id } else if hoveredRow == o.id { hoveredRow = nil }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if model.selection.contains(o.id), model.selection.count == 1 { model.selection = [] } else { model.selection = [o.id] }
        }
        .contextMenu {
            if o.type == .camera {
                Button("Look Through Camera", systemImage: "video") { model.setActiveCamera(o.id) }
            }
            Button(o.visible ? "Hide" : "Show", systemImage: o.visible ? "eye.slash" : "eye") { model.toggleVisible(o.id) }
            Button(o.locked ? "Unlock" : "Lock", systemImage: o.locked ? "lock.open" : "lock") { model.toggleLocked(o.id) }
            Divider()
            Button("Delete", systemImage: "trash", role: .destructive) {
                model.selection = [o.id]; model.deleteSelection()
            }
        }
    }
}

// MARK: - World

private struct SGWorldInspector: View {
    @Environment(ShotGeneratorModel.self) private var model
    @State private var importingEnvironment = false

    var body: some View {
        let w = model.scene.world
        SGSection(title: "Stage") {
            // Four modes read better as a menu than squeezed into a segmented row.
            HStack {
                Text("Shading")
                Spacer(minLength: 8)
                Picker("Shading", selection: Binding(get: { w.shadingMode }, set: { v in model.updateWorld { $0.shadingMode = v } })) {
                    ForEach(SGShading.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
            }
            .font(.system(size: 13))
            SGToggleRow(title: "Ground", isOn: Binding(get: { w.ground }, set: { v in model.updateWorld { $0.ground = v } }))
            HStack {
                Text("Background")
                Spacer(minLength: 8)
                ColorPicker("Background", selection: Binding(
                    get: { Color(uiColor: PlatformColor(rgb: w.backgroundColor)) },
                    set: { c in model.updateWorld(coalesce: "bg") { $0.backgroundColor = PlatformColor(c).rgbInt } }
                ), supportsOpacity: false)
                .labelsHidden()
            }
            .font(.system(size: 13))
            SGToggleRow(title: "Room", isOn: Binding(get: { w.roomVisible }, set: { v in model.updateWorld { $0.roomVisible = v } }))
            if w.roomVisible {
                SGSlider(title: "Room Width", value: w.roomWidth, range: 1 ... 50, unit: .metres) { v in model.updateWorld(coalesce: "rw") { $0.roomWidth = v } }
                SGSlider(title: "Room Length", value: w.roomLength, range: 1 ... 50, unit: .metres) { v in model.updateWorld(coalesce: "rl") { $0.roomLength = v } }
                SGSlider(title: "Room Height", value: w.roomHeight, range: 1 ... 20, unit: .metres) { v in model.updateWorld(coalesce: "rh") { $0.roomHeight = v } }
            }
        }
        SGSection(title: "Lighting") {
            SGSlider(title: "Ambient", value: w.ambientIntensity, range: 0 ... 1, unit: .percent) { v in model.updateWorld(coalesce: "amb") { $0.ambientIntensity = v } }
            SGSlider(title: "Sun", value: w.directionalIntensity, range: 0 ... 1, unit: .percent) { v in model.updateWorld(coalesce: "sun") { $0.directionalIntensity = v } }
            SGSlider(title: "Sun Direction", value: w.directionalRotation, range: -.pi ... .pi, unit: .degrees) { v in model.updateWorld(coalesce: "sunr") { $0.directionalRotation = v } }
            SGSlider(title: "Sun Height", value: w.directionalTilt, range: -.pi ... .pi, unit: .degrees) { v in model.updateWorld(coalesce: "sunt") { $0.directionalTilt = v } }
        }
        SGSection(title: "Fog") {
            SGToggleRow(title: "Fog", isOn: Binding(get: { w.fogVisible }, set: { v in model.updateWorld { $0.fogVisible = v } }))
            if w.fogVisible {
                SGSlider(title: "Distance", value: w.fogFar, range: 5 ... 200, unit: .metres) { v in model.updateWorld(coalesce: "fog") { $0.fogFar = v } }
            }
        }
        SGSection(title: "Environment") {
            if let file = w.environmentFile, !file.isEmpty {
                Text(URL(fileURLWithPath: file).lastPathComponent).font(.system(size: 13, weight: .medium))
                SGToggleRow(title: "Visible", isOn: Binding(get: { w.environmentVisible }, set: { v in model.updateWorld { $0.environmentVisible = v } }))
                SGToggleRow(title: "Grayscale", isOn: Binding(get: { w.environmentGrayscale }, set: { v in model.updateWorld { $0.environmentGrayscale = v } }))
                SGSlider(title: "Scale", value: w.environmentScale, range: 0.05 ... 10) { v in model.updateWorld(coalesce: "es") { $0.environmentScale = v } }
                SGSlider(title: "Rotation", value: w.environmentRotation, range: -.pi ... .pi, unit: .degrees) { v in model.updateWorld(coalesce: "er") { $0.environmentRotation = v } }
                SGSlider(title: "X", value: w.environmentPosition.x, range: -20 ... 20, unit: .metres) { v in model.updateWorld(coalesce: "ex") { $0.environmentPosition.x = v } }
                SGSlider(title: "Y", value: w.environmentPosition.y, range: -20 ... 20, unit: .metres) { v in model.updateWorld(coalesce: "ey") { $0.environmentPosition.y = v } }
                SGSlider(title: "Height", value: w.environmentPosition.z, range: -10 ... 10, unit: .metres) { v in model.updateWorld(coalesce: "ez") { $0.environmentPosition.z = v } }
                Button("Remove Environment", role: .destructive) { model.updateWorld { $0.environmentFile = nil } }
                    .buttonStyle(.bordered).controlSize(.small)
            }
            Button("Import Environment Model…", systemImage: "square.and.arrow.down") { importingEnvironment = true }
                .buttonStyle(.bordered).controlSize(.small)
        }
        .font(.system(size: 13))
        .fileImporter(isPresented: $importingEnvironment, allowedContentTypes: [UTType(filenameExtension: "glb") ?? .data]) { result in
            guard case .success(let url) = result else { return }
            model.importEnvironment(from: url)
        }
    }
}
