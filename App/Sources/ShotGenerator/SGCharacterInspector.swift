import SwiftUI
import UniformTypeIdentifiers
import simd
import ShotKit

/// Everything about a character: body, pose, hands, face, attachments and saved looks.
struct SGCharacterInspector: View {
    @Environment(ShotGeneratorModel.self) private var model
    var character: SGObject
    @State private var page: Page = .body

    enum Page: String, CaseIterable, Identifiable {
        case body = "Body", pose = "Pose", hands = "Hands", face = "Face", props = "Props"
        var id: String { rawValue }
        var icon: String {
            switch self {
            case .body: "figure.stand"; case .pose: "figure.dance"; case .hands: "hand.raised"
            case .face: "face.smiling"; case .props: "eyeglasses"
            }
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Page.allCases) { p in
                Button { withAnimation(Theme.snap) { page = p } } label: {
                    VStack(spacing: 3) {
                        Image(systemName: p.icon).font(.system(size: 15, weight: .medium))
                        Text(p.rawValue).font(.system(size: 10, weight: .medium))
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .foregroundStyle(page == p ? Theme.tally : .secondary)
                    .background(page == p ? Theme.tally.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(p.rawValue)
            }
        }
        switch page {
        case .body: SGBodyPage(character: character)
        case .pose: SGPosePage(character: character)
        case .hands: SGHandsPage(character: character)
        case .face: SGFacePage(character: character)
        case .props: SGPropsPage(character: character)
        }
    }
}

// MARK: Body

private struct SGBodyPage: View {
    @Environment(ShotGeneratorModel.self) private var model
    var character: SGObject
    @State private var naming = false
    @State private var presetName = ""
    @State private var importing = false

    var body: some View {
        let info = model.library.characters.first { $0.id == character.model }
        SGSection(title: "Model") {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 10) {
                ForEach(model.library.characters) { c in
                    SGTile(title: c.name, selected: c.id == character.model) {
                        model.update(character.id) { o in
                            // Keep proportions: a swap brings the new model's natural height.
                            o.model = c.id
                            o.height = c.height
                            var m = o.morphTargets
                            for k in m.keys where !c.morphTargets.contains(k) { m[k] = 0 }
                            o.morphTargets = m
                        }
                    } content: {
                        SGFileThumbnail(url: model.library.thumbnailURL(c.id, type: .character), systemImage: "figure.stand")
                    }
                }
            }
            Button("Import Character Model…", systemImage: "square.and.arrow.down") { importing = true }
                .buttonStyle(.bordered).controlSize(.small)
                .fileImporter(isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: "glb") ?? .data]) { r in
                    guard case .success(let url) = r else { return }
                    model.importCharacterModel(from: url, replacing: character.id)
                }
        }
        SGSection(title: "Proportions") {
            SGSlider(title: "Height", value: character.height, range: 0.3 ... 2.5, unit: .metres, format: { String(format: "%.0f cm · %@", $0 * 100, Self.feet($0)) }) { v in
                model.update(character.id, coalesce: "height") { $0.height = v }
            }
            SGSlider(title: "Head", value: character.headScale, range: 0.8 ... 1.2, unit: .percent) { v in
                model.update(character.id, coalesce: "head") { $0.headScale = v }
            }
            let morphs = character.morphTargets
            ForEach(info?.morphTargets ?? [], id: \.self) { key in
                SGSlider(title: Self.morphTitle(key), value: morphs[key] ?? 0, range: 0 ... 1, unit: .percent) { v in
                    model.update(character.id, coalesce: "morph.\(key)") { o in var m = o.morphTargets; m[key] = v; o.morphTargets = m }
                }
            }
            HStack {
                Text("Tint").font(.system(size: 13))
                Spacer()
                ColorPicker("Tint", selection: Binding(
                    get: { Color(uiColor: UIColor(hex: character.tintColor)) },
                    set: { c in model.update(character.id, coalesce: "tint") { $0.tintColor = UIColor(c).hexString } }
                ), supportsOpacity: false).labelsHidden()
            }
            SGSlider(title: "Rotation", value: character.yaw, range: -.pi ... .pi, unit: .degrees) { v in
                model.update(character.id, coalesce: "yaw") { $0.yaw = v }
            }
        }
        SGSection(title: "Saved Characters") {
            ForEach(model.characterPresets) { p in
                HStack {
                    Button(p.name) { model.applyCharacterPreset(p, to: character.id) }
                        .foregroundStyle(character.characterPresetId == p.id ? Theme.tally : .primary)
                    Spacer()
                    Text(model.library.characters.first { $0.id == p.model }?.name ?? "").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                .font(.system(size: 14))
                .contextMenu { Button("Delete", systemImage: "trash", role: .destructive) { model.deleteCharacterPreset(p) } }
            }
            Button("Save This Character…", systemImage: "person.crop.circle.badge.plus") { presetName = ""; naming = true }
                .buttonStyle(.bordered).controlSize(.small)
        }
        .alert("Save Character", isPresented: $naming) {
            TextField("Name", text: $presetName)
            Button("Cancel", role: .cancel) {}
            Button("Save") { model.saveCharacterPreset(of: character.id, name: presetName.isEmpty ? "Character" : presetName) }
        }
    }

    static func feet(_ m: Double) -> String {
        let inches = m / 0.0254
        return "\(Int(inches / 12))′\(Int(inches.truncatingRemainder(dividingBy: 12).rounded()))″"
    }

    static func morphTitle(_ key: String) -> String {
        switch key { case "mesomorphic": "Muscular"; case "ectomorphic": "Skinny"; case "endomorphic": "Heavy"; default: key.capitalized }
    }
}

// MARK: Pose

private struct SGPosePage: View {
    @Environment(ShotGeneratorModel.self) private var model
    var character: SGObject
    @State private var search = ""
    @State private var naming = false
    @State private var poseName = ""

    var body: some View {
        @Bindable var model = model
        SGSection(title: "Posing") {
            Toggle("Show Joint Handles", isOn: $model.posing).font(.system(size: 13)).tint(Theme.tally)
            Text("Drag a joint in the view to pose with IK. Tap a joint for rotation rings: drag a ring to turn the bone about that axis.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
            if let bone = model.selectedBone {
                SGBoneControls(character: character, bone: bone)
            }
            Menu {
                ForEach(Self.boneGroups, id: \.0) { group, bones in
                    Section(group) {
                        ForEach(bones, id: \.self) { b in Button(b) { model.selectedBone = b } }
                    }
                }
            } label: {
                Label(model.selectedBone.map { "Bone: \($0)" } ?? "Choose a Bone…", systemImage: "point.3.connected.trianglepath.dotted")
                    .font(.system(size: 13))
            }
        }
        SGSection(title: "Pose Library") {
            TextField("Search \(model.library.poses.count + model.userPoses.count) poses", text: $search)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 14))
            let poses = filtered
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 10) {
                ForEach(poses) { p in
                    SGTile(title: p.name, selected: character.posePresetId == p.id) {
                        model.applyPose(p, to: character.id)
                    } content: {
                        SGPoseFigure(pose: p, selected: character.posePresetId == p.id).padding(6)
                    }
                    .contextMenu {
                        if p.isUser { Button("Delete Pose", systemImage: "trash", role: .destructive) { model.deleteUserPose(p) } }
                    }
                }
            }
            Button("Save Current Pose…", systemImage: "plus") { poseName = ""; naming = true }
                .buttonStyle(.bordered).controlSize(.small)
        }
        .alert("Save Pose", isPresented: $naming) {
            TextField("Name", text: $poseName)
            Button("Cancel", role: .cancel) {}
            Button("Save") { model.savePose(of: character.id, name: poseName.isEmpty ? "My Pose" : poseName) }
        }
    }

    private var filtered: [SGPosePreset] {
        let all = model.userPoses + model.library.poses
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return Array(all.prefix(120)) }
        return all.filter { $0.name.lowercased().contains(q) || $0.keywords.lowercased().contains(q) }
    }

    static let boneGroups: [(String, [String])] = [
        ("Body", ["Hips", "Spine", "Spine1", "Spine2", "Neck", "Head"]),
        ("Left Arm", ["LeftShoulder", "LeftArm", "LeftForeArm", "LeftHand"]),
        ("Right Arm", ["RightShoulder", "RightArm", "RightForeArm", "RightHand"]),
        ("Left Leg", ["LeftUpLeg", "LeftLeg", "LeftFoot", "LeftToeBase"]),
        ("Right Leg", ["RightUpLeg", "RightLeg", "RightFoot", "RightToeBase"]),
    ]
}

/// X / Y / Z rotation of one bone, like the desktop's bone inspector.
private struct SGBoneControls: View {
    @Environment(ShotGeneratorModel.self) private var model
    var character: SGObject
    var bone: String

    var body: some View {
        let r = model.boneRotation(bone, of: character)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(bone).font(.system(size: 14, weight: .semibold))
                Spacer()
                Button("Done") { model.selectedBone = nil }.font(.system(size: 13))
            }
            ForEach(0 ..< 3) { axis in
                SGSlider(title: ["X", "Y", "Z"][axis], value: r[axis], range: -.pi ... .pi, unit: .degrees) { v in
                    var next = r; next[axis] = v
                    model.setBone(bone, of: character.id, rotation: next, coalesce: "bone.\(bone).\(axis)")
                }
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: Hands

private struct SGHandsPage: View {
    @Environment(ShotGeneratorModel.self) private var model
    var character: SGObject
    @State private var side: ShotGeneratorModel.HandSide = .both
    @State private var naming = false
    @State private var name = ""

    var body: some View {
        SGSection(title: "Hand Poses") {
            Picker("Hand", selection: $side) {
                ForEach(ShotGeneratorModel.HandSide.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 10) {
                ForEach(model.userHandPoses + model.library.handPoses) { p in
                    SGTile(title: p.name, selected: character.handPosePresetId == p.id) {
                        model.applyHandPose(p, side: side, to: character.id)
                    } content: {
                        SGPoseFigure(pose: p, hand: true, selected: character.handPosePresetId == p.id).padding(8)
                    }
                    .contextMenu {
                        if p.isUser { Button("Delete", systemImage: "trash", role: .destructive) { model.deleteUserPose(p) } }
                    }
                }
            }
            HStack {
                Button("Save Hands…", systemImage: "plus") { name = ""; naming = true }
                Button("Reset Hands", systemImage: "arrow.counterclockwise") {
                    model.update(character.id) { $0.handSkeleton = [:]; $0.handPosePresetId = nil }
                }
            }
            .buttonStyle(.bordered).controlSize(.small)
        }
        .alert("Save Hand Pose", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") { model.saveHandPose(of: character.id, name: name.isEmpty ? "My Hands" : name) }
        }
    }
}

// MARK: Face

private struct SGFacePage: View {
    @Environment(ShotGeneratorModel.self) private var model
    var character: SGObject

    var body: some View {
        SGSection(title: "Emotion") {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 10) {
                SGTile(title: "None", selected: character.emotionPresetId == nil) {
                    model.update(character.id) { $0.emotionPresetId = nil }
                } content: {
                    Image(systemName: "face.dashed").font(.system(size: 26, weight: .light)).foregroundStyle(.secondary)
                }
                ForEach(model.library.emotions) { e in
                    SGTile(title: e.name, selected: character.emotionPresetId == e.id) {
                        model.update(character.id) { $0.emotionPresetId = e.id }
                    } content: {
                        SGFileThumbnail(url: model.library.emotionThumbnailURL(e.id), systemImage: "face.smiling")
                    }
                }
            }
        }
    }
}

// MARK: Props

private struct SGPropsPage: View {
    @Environment(ShotGeneratorModel.self) private var model
    var character: SGObject

    var body: some View {
        let attached = model.scene.all.filter { $0.attachToId == character.id }
        SGSection(title: "Attach") {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 10) {
                ForEach(model.library.attachables) { a in
                    SGTile(title: a.name, selected: attached.contains { $0.model == a.id }) {
                        if let existing = attached.first(where: { $0.model == a.id }) {
                            model.selection = [existing.id]; model.deleteSelection(); model.selection = [character.id]
                        } else {
                            model.addAttachable(a, to: character.id)
                            model.selection = [character.id]
                        }
                    } content: {
                        SGFileThumbnail(url: model.library.thumbnailURL(a.id, type: .attachable), systemImage: "eyeglasses")
                    }
                }
            }
        }
        if !attached.isEmpty {
            SGSection(title: "Attached") {
                ForEach(attached) { a in
                    HStack {
                        Text(model.displayName(a)).font(.system(size: 14))
                        Spacer()
                        Button("Edit") { model.selection = [a.id] }.font(.system(size: 13))
                    }
                }
            }
        }
    }
}

/// The built-in object models, plus importing your own .glb.
struct SGObjectLibrary: View {
    @Environment(ShotGeneratorModel.self) private var model
    var pick: (String) -> Void
    @State private var search = ""
    @State private var importing = false

    var body: some View {
        // The grid fills the whole popover and scrolls under a floating glass header, so the
        // models stay visible (softly refracted) behind the search field and Import button.
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 12) {
                ForEach(objects) { o in
                    SGTile(title: o.name) { pick(o.id) } content: {
                        if o.id == "box" {
                            Image(systemName: "cube").font(.system(size: 28, weight: .light)).foregroundStyle(.secondary)
                        } else {
                            SGFileThumbnail(url: model.library.thumbnailURL(o.id, type: .object))
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
        .scrollEdgeEffectHidden(true, for: .top)
        .safeAreaInset(edge: .top, spacing: 12) { header }
        .fileImporter(isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: "glb") ?? .data]) { r in
            guard case .success(let url) = r else { return }
            if let rel = model.copyIntoProject(url, folder: "models/objects") { pick(rel) }
        }
    }

    /// Search field and Import button as glass pills. Their corners are concentric with the
    /// popover's: each pill's radius is the popover's corner radius minus the inset to it.
    private var header: some View {
        let pill = ConcentricRectangle(corners: .concentric(minimum: 22), isUniform: true)
        return GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search objects", text: $search)
                        .textFieldStyle(.plain)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    if !search.isEmpty {
                        Button { search = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .font(.system(size: 16))
                .padding(.horizontal, 16)
                .frame(height: 44)
                .glassEffect(.regular.interactive(), in: pill)

                Button { importing = true } label: {
                    Label("Import", systemImage: "square.and.arrow.down")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.tally)
                        .padding(.horizontal, 16)
                        .frame(height: 44)
                        .contentShape(pill)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: pill)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 12)
    }

    private var objects: [SGModelInfo] {
        let q = search.lowercased()
        return q.isEmpty ? model.library.objects : model.library.objects.filter { $0.name.lowercased().contains(q) || $0.id.contains(q) }
    }
}

/// The character models and saved characters, for adding one.
struct SGCharacterLibrary: View {
    @Environment(ShotGeneratorModel.self) private var model
    var done: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 12) {
                    ForEach(model.library.characters) { c in
                        SGTile(title: c.name) { model.addCharacter(model: c.id); done() } content: {
                            SGFileThumbnail(url: model.library.thumbnailURL(c.id, type: .character), systemImage: "figure.stand")
                        }
                    }
                }
                if !model.characterPresets.isEmpty {
                    SGSection(title: "Saved Characters") {
                        ForEach(model.characterPresets) { p in
                            Button { model.addCharacter(preset: p); done() } label: {
                                Label(p.name, systemImage: "person.crop.circle").font(.system(size: 14))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(16)
        }
    }
}
