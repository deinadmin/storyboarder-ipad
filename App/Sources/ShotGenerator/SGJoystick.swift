import SwiftUI

/// A Liquid Glass joystick for flying the shot's camera: push the thumb to truck left/right
/// and dolly in/out, and the camera keeps moving while it is held. The response is curved, so
/// a small push creeps for fine framing and a full push travels. The capsule beside it raises
/// and lowers the camera (pedestal) the same way.
struct SGJoystick: View {
    @Environment(ShotGeneratorModel.self) private var model
    /// Thumb offset from the centre, in points, while held.
    @State private var stick: CGSize = .zero
    @State private var lift: CGFloat = 0
    @State private var stickHeld = false
    @State private var liftHeld = false

    static let size: CGFloat = 132
    static let thumb: CGFloat = 54
    static let liftHeight: CGFloat = 132
    static let spacing: CGFloat = 12
    /// The pad and the lift capsule side by side.
    static let width: CGFloat = size + spacing + (thumb - 4)
    /// Full-push speeds.
    static let travel = 2.2         // m/s
    static let climb = 1.2          // m/s

    private var reach: CGFloat { (Self.size - Self.thumb) / 2 }
    private var liftReach: CGFloat { (Self.liftHeight - Self.thumb) / 2 }

    var body: some View {
        GlassEffectContainer(spacing: Self.spacing) {
            HStack(alignment: .bottom, spacing: Self.spacing) {
                pad
                pedestal
            }
        }
        // Drive the camera while either control is held.
        .task(id: stickHeld || liftHeld) {
            guard stickHeld || liftHeld else { return }
            var last = Date()
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(16))
                let now = Date()
                let dt = min(now.timeIntervalSince(last), 0.05)
                last = now
                tick(dt)
            }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: stickHeld) { _, new in new }
        .sensoryFeedback(.impact(weight: .light), trigger: liftHeld) { _, new in new }
    }

    // MARK: pieces

    private var pad: some View {
        ZStack {
            // Direction marks on the base.
            ForEach(0 ..< 4) { i in
                Image(systemName: "chevron.up")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.secondary)
                    .offset(y: -Self.size / 2 + 14)
                    .rotationEffect(.degrees(Double(i) * 90))
            }
            Circle()
                .fill(.clear)
                .frame(width: Self.thumb, height: Self.thumb)
                .glassEffect(.regular.tint(stickHeld ? Theme.tally.opacity(0.35) : .clear).interactive(), in: .circle)
                .overlay {
                    Image(systemName: "video.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(stickHeld ? Theme.tally : .primary)
                }
                .offset(stick)
        }
        .frame(width: Self.size, height: Self.size)
        .glassEffect(.regular, in: .circle)
        .contentShape(.circle)
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { v in
                    stickHeld = true
                    stick = clamp(v.translation, radius: reach)
                }
                .onEnded { _ in
                    stickHeld = false
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.6)) { stick = .zero }
                    model.endCoalescing()
                }
        )
        .accessibilityElement()
        .accessibilityLabel("Move Camera")
        .accessibilityHint("Drag to truck and dolly the camera")
    }

    private var pedestal: some View {
        ZStack {
            VStack {
                Image(systemName: "chevron.up")
                Spacer()
                Image(systemName: "chevron.down")
            }
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.secondary)
            .padding(.vertical, 12)
            Circle()
                .fill(.clear)
                .frame(width: Self.thumb - 14, height: Self.thumb - 14)
                .glassEffect(.regular.tint(liftHeld ? Theme.tally.opacity(0.35) : .clear).interactive(), in: .circle)
                .overlay {
                    Image(systemName: "arrow.up.and.down")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(liftHeld ? Theme.tally : .primary)
                }
                .offset(y: lift)
        }
        .frame(width: Self.thumb - 4, height: Self.liftHeight)
        .glassEffect(.regular, in: .capsule)
        .contentShape(.capsule)
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { v in
                    liftHeld = true
                    lift = max(-liftReach, min(liftReach, v.translation.height))
                }
                .onEnded { _ in
                    liftHeld = false
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.6)) { lift = 0 }
                    model.endCoalescing()
                }
        )
        .accessibilityElement()
        .accessibilityLabel("Raise or Lower Camera")
    }

    // MARK: motion

    private func clamp(_ t: CGSize, radius: CGFloat) -> CGSize {
        let d = hypot(t.width, t.height)
        guard d > radius else { return t }
        return CGSize(width: t.width / d * radius, height: t.height / d * radius)
    }

    /// A small dead zone, then a curve that stays slow for most of the throw.
    private static func response(_ x: Double) -> Double {
        let dead = 0.06
        let a = abs(x)
        guard a > dead else { return 0 }
        let n = (a - dead) / (1 - dead)
        return (x < 0 ? -1 : 1) * pow(n, 2.2)
    }

    private func tick(_ dt: Double) {
        let right = Self.response(Double(stick.width / reach)) * Self.travel * dt
        let forward = -Self.response(Double(stick.height / reach)) * Self.travel * dt
        let up = -Self.response(Double(lift / liftReach)) * Self.climb * dt
        guard right != 0 || forward != 0 || up != 0 else { return }
        model.moveCamera(right: right, up: up, forward: forward, coalesce: "joystick")
    }
}
