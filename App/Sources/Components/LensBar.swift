#if os(iOS)
import SwiftUI
import UIKit

/// A bar of choices with the system tab bar's selection: the whole bar is interactive Liquid
/// Glass, and the selection is UIKit's own liquid lens, which lifts off under the finger,
/// warps what is below it and settles back into the resting pill when the finger lets go.
///
/// The lens is `_UILiquidLensView`, the view `UITabBar` and `UISegmentedControl` use, set up
/// the way they set it up: it sits just below the bar's content, and that content is its
/// `liftedContentView`, which it carries up into itself while lifted. The content is drawn
/// twice, plain and tinted, and the tinted copy is masked to the lens, so whatever the lens
/// is over is tinted and the rest plain. If the class is ever missing, a plain pill stands in.
enum LensBarShape { case capsule, rounded(CGFloat) }

struct LensBar<Content: View>: UIViewRepresentable {
    var axis: Axis
    var shape: LensBarShape
    /// Each choice's frame in the content's coordinates: where the lens rests on it.
    var slots: [CGRect]
    var selected: Int
    /// The content, plain (`false`) or tinted (`true`). Both copies must lay out identically.
    @ViewBuilder var content: (_ tinted: Bool) -> Content
    /// The finger lifted over `index`; `moved` says whether it was dragged there.
    var onEnd: (_ index: Int, _ moved: Bool) -> Void

    func makeUIView(context: Context) -> LensBarView {
        LensBarView(plain: AnyView(content(false)), tinted: AnyView(content(true)))
    }

    func updateUIView(_ view: LensBarView, context: Context) {
        view.update(plain: AnyView(content(false)), tinted: AnyView(content(true)),
                    axis: axis, shape: shape, slots: slots, selected: selected, onEnd: onEnd)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: LensBarView, context: Context) -> CGSize? {
        uiView.fittingSize
    }
}

/// The UIKit side of `LensBar`.
final class LensBarView: UIView {
    private let glass = UIVisualEffectView()
    /// The lens and the content, inside the glass as in the floating tab bar: when the finger
    /// pulls past the bar, the interactive glass's flex drifts and stretches toward it, and the
    /// lens and the labels ride along with the same friction.
    private let overlay = UIView()
    /// The lens's `liftedContentView`: both copies of the content.
    private let contentView = UIView()
    private let plain: UIHostingController<AnyView>
    private let tinted: UIHostingController<AnyView>
    private let tintMask = UIView()
    /// The plain copy's mask: everything but the lens, so under the lens only the tinted copy
    /// shows (with both drawn there, the plain labels' edges peek out around the tinted ones).
    private let plainMask = CAShapeLayer()
    /// Keeps `plainMask`'s hole on the tint mask while that moves, springs included.
    private var maskLink: CADisplayLink?
    private let lens: UIView
    private let feedback = UISelectionFeedbackGenerator()

    private var axis: Axis = .horizontal
    private var slots: [CGRect] = []
    private var selected = 0
    private var onEnd: (Int, Bool) -> Void = { _, _ in }

    /// The finger's position along the bar while it's down.
    private var finger: CGPoint?
    private var moved = false
    private var hovered: Int?
    /// The lens has been put on a choice at least once (until then it has no frame to move from).
    private var placed = false

    init(plain: AnyView, tinted: AnyView) {
        self.plain = UIHostingController(rootView: plain)
        self.tinted = UIHostingController(rootView: tinted)
        lens = LiquidLens.make() ?? LiquidLens.fallback()
        super.init(frame: .zero)

        let effect = UIGlassEffect(style: .regular)
        effect.isInteractive = true
        glass.effect = effect
        addSubview(glass)
        // Touches pass through to the glass (for its interactive response) and on to us.
        overlay.isUserInteractionEnabled = false
        glass.contentView.addSubview(overlay)

        for host in [self.plain, self.tinted] {
            host.view.backgroundColor = .clear
            host.view.isUserInteractionEnabled = false
            host.sizingOptions = .intrinsicContentSize
            // Near the top of the screen the status bar's inset would push the content down.
            host.safeAreaRegions = []
            contentView.addSubview(host.view)
        }
        self.tinted.view.accessibilityElementsHidden = true
        tintMask.backgroundColor = .black
        tintMask.layer.cornerCurve = .continuous
        self.tinted.view.mask = tintMask
        plainMask.fillRule = .evenOdd
        plainMask.fillColor = UIColor.black.cgColor
        self.plain.view.layer.mask = plainMask

        // The lens below the content it lifts, as in UITabBar and UISegmentedControl.
        overlay.addSubview(lens)
        overlay.addSubview(contentView)
        LiquidLens.setLiftedContent(contentView, of: lens)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(plain: AnyView, tinted: AnyView, axis: Axis, shape: LensBarShape,
                slots: [CGRect], selected: Int, onEnd: @escaping (Int, Bool) -> Void) {
        self.plain.rootView = plain
        self.tinted.rootView = tinted
        self.axis = axis
        self.onEnd = onEnd
        switch shape {
        case .capsule: glass.cornerConfiguration = .capsule()
        case .rounded(let r): glass.cornerConfiguration = .corners(radius: .fixed(r))
        }
        let changed = slots != self.slots || selected != self.selected
        self.slots = slots
        self.selected = selected
        invalidateIntrinsicContentSize()
        if changed, finger == nil { settle(animated: placed && window != nil) }
    }

    var fittingSize: CGSize {
        plain.sizeThatFits(in: CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        glass.frame = bounds
        overlay.frame = bounds
        contentView.frame = bounds
        plain.view.frame = bounds
        tinted.view.frame = bounds
        if finger == nil { settle(animated: false) }
        updatePlainMask()
    }

    // MARK: Touch

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let p = touches.first?.location(in: self), !slots.isEmpty else { return }
        finger = p
        moved = false
        hovered = index(at: p)
        feedback.prepare()
        LiquidLens.setLifted(lens, true)
        follow(p)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let p = touches.first?.location(in: self), let start = finger else { return }
        if !moved, hypot(p.x - start.x, p.y - start.y) > 4 { moved = true }
        finger = p
        let now = index(at: p)
        if now != hovered { hovered = now; feedback.selectionChanged() }
        follow(p)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let p = touches.first?.location(in: self) else { return cancel() }
        // Wherever the finger has wandered, the choice under the lens is taken, as in the tab bar.
        let target = index(at: p)
        finish()
        if target != selected { selected = target; feedback.selectionChanged() }
        settle(animated: true)
        onEnd(target, moved)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { cancel() }

    private func cancel() {
        finish()
        settle(animated: true)
    }

    private func finish() {
        finger = nil
        hovered = nil
        LiquidLens.setLifted(lens, false)
    }

    // MARK: Placement

    /// Under the finger: centered on it along the bar, sized between the choices it is between.
    private func follow(_ p: CGPoint) {
        guard let first = slots.first, let last = slots.last else { return }
        let along = axis == .horizontal ? p.x : p.y
        let lo = axis == .horizontal ? first.midX : first.midY
        let hi = axis == .horizontal ? last.midX : last.midY
        let t = min(max(along, lo), hi)
        let size = size(at: t)
        let rest = slots[selected]
        let rect = axis == .horizontal
            ? CGRect(x: t - size.width / 2, y: rest.midY - size.height / 2, width: size.width, height: size.height)
            : CGRect(x: rest.midX - size.width / 2, y: t - size.height / 2, width: size.width, height: size.height)
        // Lifted, the lens grows 8pt on every side, past the bar: the size UITabBar gives its
        // lens (36pt items lift to 52pt), measured at runtime. It grows by bounds, not a transform.
        place(rect.insetBy(dx: -Self.lift, dy: -Self.lift), animated: true)
    }

    private static let lift: CGFloat = 8

    /// Onto the selected choice.
    private func settle(animated: Bool) {
        guard slots.indices.contains(selected) else { return }
        place(slots[selected], animated: animated && placed)
        placed = true
    }

    private func place(_ rect: CGRect, animated: Bool) {
        let apply = {
            self.lens.frame = rect
            self.tintMask.frame = rect
            self.tintMask.layer.cornerRadius = min(rect.width, rect.height) / 2
        }
        if animated {
            UIView.animate(springDuration: 0.32, bounce: 0.12, initialSpringVelocity: 0, delay: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction], animations: apply)
        } else {
            UIView.performWithoutAnimation(apply)
        }
        trackPlainMask()
    }

    /// Cut the lens's current (on-screen) shape out of the plain copy.
    private func updatePlainMask() {
        let shown = tintMask.layer.presentation() ?? tintMask.layer
        let rect = shown.frame
        let path = UIBezierPath(rect: plain.view.bounds)
        if !rect.isEmpty {
            path.append(UIBezierPath(roundedRect: rect, cornerRadius: shown.cornerRadius))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        plainMask.frame = plain.view.bounds
        plainMask.path = path.cgPath
        CATransaction.commit()
    }

    private func trackPlainMask() {
        updatePlainMask()
        guard maskLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(maskTick))
        link.add(to: .main, forMode: .common)
        maskLink = link
    }

    @objc private func maskTick() {
        updatePlainMask()
        // Stop once the tint mask has come to rest and no finger is driving it.
        if finger == nil, tintMask.layer.animationKeys()?.isEmpty ?? true {
            maskLink?.invalidate()
            maskLink = nil
        }
    }

    override func removeFromSuperview() {
        maskLink?.invalidate()
        maskLink = nil
        super.removeFromSuperview()
    }

    /// The choices' size, eased between neighbors as the lens passes from one to the next.
    private func size(at t: CGFloat) -> CGSize {
        let mids = slots.map { axis == .horizontal ? $0.midX : $0.midY }
        guard let i = mids.lastIndex(where: { $0 <= t }), i + 1 < mids.count else {
            return t <= (mids.first ?? 0) ? slots.first!.size : slots.last!.size
        }
        let f = (t - mids[i]) / max(mids[i + 1] - mids[i], 1)
        let a = slots[i].size, b = slots[i + 1].size
        return CGSize(width: a.width + (b.width - a.width) * f, height: a.height + (b.height - a.height) * f)
    }

    private func index(at p: CGPoint) -> Int {
        let along = axis == .horizontal ? p.x : p.y
        if let i = slots.firstIndex(where: { axis == .horizontal ? ($0.minX...$0.maxX).contains(along) : ($0.minY...$0.maxY).contains(along) }) {
            return i
        }
        let mids = slots.map { axis == .horizontal ? $0.midX : $0.midY }
        return mids.indices.min { abs(mids[$0] - along) < abs(mids[$1] - along) } ?? selected
    }
}

/// UIKit's private liquid lens, reached by name. Every call checks first, so a future UIKit
/// without it degrades to a plain pill instead of crashing.
@MainActor
enum LiquidLens {
    private static let viewClass = NSClassFromString("_UILiquidLensView") as? UIView.Type

    /// Set up as `UITabBar` and `UISegmentedControl` set theirs up: style 1, warping what's below.
    static func make() -> UIView? {
        guard let cls = viewClass else { return nil }
        let lens = cls.init(frame: .zero)
        set(lens, "style", 1)
        set(lens, "warpsContentBelow", true)
        set(lens, "restingBackgroundColor", restingColor)
        return lens
    }

    /// The resting pill: a soft warm-ink wash on the light paper glass, the label's 12% wash
    /// in the dark room.
    private static let restingColor = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor.label.resolvedColor(with: traits).withAlphaComponent(0.12)
            : UIColor(red: 0.13, green: 0.12, blue: 0.11, alpha: 0.06)
    }

    /// A stand-in resting pill for when the lens isn't there.
    static func fallback() -> UIView {
        let pill = UIView()
        pill.backgroundColor = restingColor
        pill.cornerConfiguration = .capsule()
        return pill
    }

    static func setLiftedContent(_ content: UIView, of lens: UIView) {
        set(lens, "liftedContentView", content)
    }

    static func setLifted(_ lens: UIView, _ lifted: Bool) {
        let selector = NSSelectorFromString("setLifted:animated:alongsideAnimations:completion:")
        guard lens.responds(to: selector) else { return }
        typealias SetLifted = @convention(c) (AnyObject, Selector, Bool, Bool, AnyObject?, AnyObject?) -> Void
        unsafeBitCast(lens.method(for: selector), to: SetLifted.self)(lens, selector, lifted, true, nil, nil)
    }

    private static func set(_ lens: UIView, _ key: String, _ value: Any) {
        guard lens.responds(to: NSSelectorFromString("set" + key.prefix(1).uppercased() + key.dropFirst() + ":")) else { return }
        lens.setValue(value, forKey: key)
    }
}
#endif
