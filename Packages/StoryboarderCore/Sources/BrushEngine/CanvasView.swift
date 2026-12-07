#if canImport(UIKit)
import UIKit
import Metal
import QuartzCore
import simd

/// The drawing surface. Pencil (or one finger, until a Pencil is seen) draws; two fingers pan,
/// pinch and rotate; two-finger tap undoes, three-finger tap redoes.
public final class CanvasView: UIView, UIGestureRecognizerDelegate, UIPencilInteractionDelegate {
    public override class var layerClass: AnyClass { CAMetalLayer.self }
    private var metalLayer: CAMetalLayer { layer as! CAMetalLayer }

    public var engine: CanvasEngine? {
        didSet {
            engine?.displayRequest = { [weak self] in self?.setNeedsRender() }
            resetViewport(animated: false)
        }
    }

    /// Space kept clear around the fitted canvas (for floating chrome).
    public var fitInsets: UIEdgeInsets = UIEdgeInsets(top: 96, left: 112, bottom: 136, right: 112) {
        didSet { if !userMovedViewport { resetViewport(animated: window != nil) } }
    }

    // Callbacks to the app.
    public var onUndo: (() -> Void)?
    public var onRedo: (() -> Void)?
    public var onPencilDoubleTap: (() -> Void)?
    public var onPencilSqueeze: ((CGPoint) -> Void)?
    public var onHover: ((CGPoint?, CGFloat) -> Void)?
    /// Pinching well below "fit" asks to show the board overview.
    public var onPinchOut: (() -> Void)?
    public var onStrokeActive: ((Bool) -> Void)?
    public var onViewportChange: ((CGAffineTransform) -> Void)?

    /// Once a Pencil touches the screen, fingers stop drawing (like Notes and Procreate).
    public private(set) var pencilOnly = false
    public var allowFingerDrawing = true

    // Viewport: canvas (working px) → view points.
    private(set) var viewScale: CGFloat = 1
    private(set) var viewCenter: CGPoint = .zero
    private(set) var viewRotation: CGFloat = 0
    private var userMovedViewport = false
    private var gestureStart: (scale: CGFloat, center: CGPoint, rotation: CGFloat, anchor: CGPoint)?

    private var drawingTouch: UITouch?
    private var displayLink: CADisplayLink?
    private var needsRender = true
    private var viewportAnimation: (from: (CGFloat, CGPoint, CGFloat), to: (CGFloat, CGPoint, CGFloat), start: CFTimeInterval, duration: CFTimeInterval)?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        isMultipleTouchEnabled = true
        backgroundColor = .clear
        isOpaque = false
        metalLayer.device = GPU.shared?.device
        metalLayer.pixelFormat = GPU.displayFormat
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = false
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metalLayer.maximumDrawableCount = 3
        metalLayer.presentsWithTransaction = false

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handleTransform(_:)))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleTransform(_:)))
        pan.minimumNumberOfTouches = 2
        pan.maximumNumberOfTouches = 2
        let rotate = UIRotationGestureRecognizer(target: self, action: #selector(handleTransform(_:)))
        for g in [pinch, pan, rotate] as [UIGestureRecognizer] {
            g.delegate = self
            g.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            g.cancelsTouchesInView = false
            addGestureRecognizer(g)
        }
        let undoTap = UITapGestureRecognizer(target: self, action: #selector(handleUndoTap))
        undoTap.numberOfTouchesRequired = 2
        undoTap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        undoTap.cancelsTouchesInView = false
        addGestureRecognizer(undoTap)
        let redoTap = UITapGestureRecognizer(target: self, action: #selector(handleRedoTap))
        redoTap.numberOfTouchesRequired = 3
        redoTap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        redoTap.cancelsTouchesInView = false
        addGestureRecognizer(redoTap)
        let doubleTwo = UITapGestureRecognizer(target: self, action: #selector(handleFitTap))
        doubleTwo.numberOfTouchesRequired = 2
        doubleTwo.numberOfTapsRequired = 2
        doubleTwo.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        addGestureRecognizer(doubleTwo)
        undoTap.require(toFail: doubleTwo)

        let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
        addGestureRecognizer(hover)

        let pencil = UIPencilInteraction(delegate: self)
        addInteraction(pencil)
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        displayLink?.invalidate()
        displayLink = nil
        guard let window else { return }
        metalLayer.contentsScale = window.screen.scale
        let link = CADisplayLink(target: DisplayLinkProxy(self), selector: #selector(DisplayLinkProxy.tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        displayLink = link
        setNeedsRender()
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        let s = metalLayer.contentsScale
        metalLayer.drawableSize = CGSize(width: bounds.width * s, height: bounds.height * s)
        if !userMovedViewport { resetViewport(animated: false) }
        setNeedsRender()
    }

    func setNeedsRender() { needsRender = true }

    // MARK: Viewport

    private var canvasSize: CGSize {
        guard let e = engine else { return CGSize(width: 1, height: 1) }
        return CGSize(width: e.workingSize.width, height: e.workingSize.height)
    }

    private var fitScale: CGFloat {
        let avail = bounds.inset(by: fitInsets)
        return max(0.01, min(avail.width / canvasSize.width, avail.height / canvasSize.height))
    }

    private var fitCenter: CGPoint {
        let avail = bounds.inset(by: fitInsets)
        return CGPoint(x: avail.midX, y: avail.midY)
    }

    public func resetViewport(animated: Bool) {
        userMovedViewport = false
        setViewport(scale: fitScale, center: fitCenter, rotation: 0, animated: animated)
    }

    private func setViewport(scale s: CGFloat, center c: CGPoint, rotation r: CGFloat, animated: Bool) {
        if animated {
            viewportAnimation = ((viewScale, viewCenter, viewRotation), (s, c, r), CACurrentMediaTime(), 0.42)
        } else {
            viewportAnimation = nil
            viewScale = s; viewCenter = c; viewRotation = r
            onViewportChange?(canvasToView)
        }
        setNeedsRender()
    }

    /// Canvas working px → view points.
    public var canvasToView: CGAffineTransform {
        CGAffineTransform(translationX: viewCenter.x, y: viewCenter.y)
            .rotated(by: viewRotation)
            .scaledBy(x: viewScale, y: viewScale)
            .translatedBy(x: -canvasSize.width / 2, y: -canvasSize.height / 2)
    }

    public func viewToCanvas(_ p: CGPoint) -> CGPoint { p.applying(canvasToView.inverted()) }

    @objc private func handleTransform(_ g: UIGestureRecognizer) {
        guard engine != nil else { return }
        switch g.state {
        case .began:
            engine?.cancelStroke()
            drawingTouch = nil
            onStrokeActive?(false)
            if gestureStart == nil {
                gestureStart = (viewScale, viewCenter, viewRotation, g.location(in: self))
            }
            userMovedViewport = true
        case .changed:
            guard let start = gestureStart else { return }
            let pinch = gestureRecognizers?.compactMap { $0 as? UIPinchGestureRecognizer }.first
            let rot = gestureRecognizers?.compactMap { $0 as? UIRotationGestureRecognizer }.first
            let pinchScale = pinch?.state == .changed || pinch?.state == .began ? pinch!.scale : 1
            var rotationDelta = rot?.state == .changed || rot?.state == .began ? rot!.rotation : 0
            if abs(rotationDelta) < 0.12 { rotationDelta = 0 } // resist accidental rotation
            let newScale = min(max(start.scale * pinchScale, fitScale * 0.25), fitScale * 12)
            let location = g.location(in: self)
            // Keep the canvas point under the initial anchor under the fingers.
            let anchorOffset = CGPoint(x: start.anchor.x - start.center.x, y: start.anchor.y - start.center.y)
            let k = newScale / start.scale
            let rotated = anchorOffset.applying(CGAffineTransform(rotationAngle: rotationDelta))
            let newCenter = CGPoint(x: location.x - rotated.x * k, y: location.y - rotated.y * k)
            setViewport(scale: newScale, center: newCenter, rotation: start.rotation + rotationDelta, animated: false)
        case .ended, .cancelled, .failed:
            let active = gestureRecognizers?.contains { ($0 is UIPinchGestureRecognizer || $0 is UIRotationGestureRecognizer || ($0 as? UIPanGestureRecognizer)?.minimumNumberOfTouches == 2) && ($0.state == .changed || $0.state == .began) } ?? false
            guard !active else { return }
            gestureStart = nil
            if viewScale < fitScale * 0.62 {
                onPinchOut?()
                resetViewport(animated: true)
            } else if viewScale < fitScale * 1.08 && abs(viewRotation) < 0.2 {
                // Snap back to fit when close to it.
                resetViewport(animated: true)
            } else {
                // Snap rotation to right angles when close.
                let quarter = CGFloat.pi / 2
                let snapped = (viewRotation / quarter).rounded() * quarter
                if abs(snapped - viewRotation) < 0.09 { setViewport(scale: viewScale, center: viewCenter, rotation: snapped, animated: true) }
            }
        default: break
        }
    }

    public func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    @objc private func handleUndoTap() { onUndo?() }
    @objc private func handleRedoTap() { onRedo?() }
    @objc private func handleFitTap() { resetViewport(animated: true) }

    @objc private func handleHover(_ g: UIHoverGestureRecognizer) {
        switch g.state {
        case .began, .changed:
            onHover?(g.location(in: self), g.zOffset)
        default:
            onHover?(nil, 0)
        }
    }

    // MARK: Pencil interaction

    public func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        onPencilDoubleTap?()
    }

    public func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
        guard squeeze.phase == .ended else { return }
        onPencilSqueeze?(squeeze.hoverPose?.location ?? CGPoint(x: bounds.midX, y: bounds.midY))
    }

    // MARK: Touches

    private func canDraw(with touch: UITouch) -> Bool {
        if touch.type == .pencil { return true }
        return touch.type == .direct && allowFingerDrawing && !pencilOnly
    }

    public override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let engine else { return }
        if touches.contains(where: { $0.type == .pencil }) { pencilOnly = true }
        // A second finger means a gesture, not a stroke.
        if let event, (event.allTouches?.filter { $0.type == .direct && $0.phase != .ended && $0.phase != .cancelled }.count ?? 0) > 1 {
            if drawingTouch?.type == .direct {
                engine.cancelStroke()
                drawingTouch = nil
                onStrokeActive?(false)
            }
            return
        }
        guard drawingTouch == nil, let touch = touches.first(where: canDraw) else { return }
        drawingTouch = touch
        engine.beginStroke(sample(touch, event: event))
        onStrokeActive?(true)
        renderNow()
    }

    public override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let engine, let touch = drawingTouch, touches.contains(touch) else { return }
        let coalesced = event?.coalescedTouches(for: touch) ?? [touch]
        let predicted = event?.predictedTouches(for: touch) ?? []
        engine.continueStroke(coalesced.map { sample($0, event: event) }, predicted: predicted.map { sample($0, event: event) })
        renderNow()
    }

    public override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let engine, let touch = drawingTouch, touches.contains(touch) else { return }
        let coalesced = event?.coalescedTouches(for: touch) ?? [touch]
        engine.continueStroke(coalesced.map { sample($0, event: event) }, predicted: [])
        engine.endStroke()
        drawingTouch = nil
        onStrokeActive?(false)
        renderNow()
    }

    public override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = drawingTouch, touches.contains(touch) else { return }
        engine?.cancelStroke()
        drawingTouch = nil
        onStrokeActive?(false)
    }

    private var lastSyntheticPressure: Float = 0.5
    private var lastSamplePoint: (CGPoint, TimeInterval)?

    private func sample(_ touch: UITouch, event: UIEvent?) -> InputSample {
        let viewPoint = touch.preciseLocation(in: self)
        let p = viewToCanvas(viewPoint)
        var pressure: Float
        if touch.type == .pencil, touch.maximumPossibleForce > 0 {
            pressure = Float(touch.force / touch.maximumPossibleForce)
        } else if traitCollection.forceTouchCapability == .available, touch.maximumPossibleForce > 0, touch.force > 0 {
            pressure = Float(touch.force / touch.maximumPossibleForce)
        } else {
            // Fingers and the simulator have no pressure: derive it from speed (slow = heavier).
            if let (lp, lt) = lastSamplePoint, touch.timestamp > lt {
                let speed = hypot(viewPoint.x - lp.x, viewPoint.y - lp.y) / (touch.timestamp - lt)
                let target = Float(max(0.25, min(0.95, 1.0 - speed / 2600)))
                lastSyntheticPressure += (target - lastSyntheticPressure) * 0.25
            } else {
                lastSyntheticPressure = 0.6
            }
            pressure = lastSyntheticPressure
        }
        lastSamplePoint = (viewPoint, touch.timestamp)
        let altitude = touch.type == .pencil ? Float(touch.altitudeAngle) : .pi / 2
        let azimuth = touch.type == .pencil ? Float(touch.azimuthAngle(in: self) - viewRotation) : 0
        return InputSample(location: SIMD2(Float(p.x), Float(p.y)), pressure: min(1, max(0, pressure)),
                           altitude: altitude, azimuth: azimuth, time: touch.timestamp)
    }

    // MARK: Rendering

    fileprivate func tick() {
        if let anim = viewportAnimation {
            let t = min(1, (CACurrentMediaTime() - anim.start) / anim.duration)
            let e = CGFloat(1 - pow(1 - t, 3)) // ease-out cubic
            viewScale = anim.from.0 + (anim.to.0 - anim.from.0) * e
            viewCenter = CGPoint(x: anim.from.1.x + (anim.to.1.x - anim.from.1.x) * e, y: anim.from.1.y + (anim.to.1.y - anim.from.1.y) * e)
            viewRotation = anim.from.2 + (anim.to.2 - anim.from.2) * e
            onViewportChange?(canvasToView)
            if t >= 1 { viewportAnimation = nil }
            needsRender = true
        }
        if needsRender { renderNow() }
    }

    /// Renders immediately (used from touch handlers for the lowest latency).
    public func renderNow() {
        needsRender = false
        guard let engine, let gpu = GPU.shared, bounds.width > 0, let drawable = metalLayer.nextDrawable(),
              let cb = gpu.queue.makeCommandBuffer() else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return }
        // canvas px → view points → clip space
        let t = canvasToView
        let w = bounds.width, h = bounds.height
        let m = simd_float3x3(columns: (
            SIMD3(Float(t.a * 2 / w), Float(-t.b * 2 / h), 0),
            SIMD3(Float(t.c * 2 / w), Float(-t.d * 2 / h), 0),
            SIMD3(Float(t.tx * 2 / w - 1), Float(1 - t.ty * 2 / h), 1)
        ))
        engine.encodeDisplay(enc, canvasToClip: m, pixelsPerCanvasPixel: Float(viewScale))
        enc.endEncoding()
        cb.present(drawable)
        cb.commit()
    }
}

/// Breaks the CADisplayLink → target retain cycle.
private final class DisplayLinkProxy: NSObject {
    weak var view: CanvasView?
    init(_ view: CanvasView) { self.view = view }
    @objc func tick(_ link: CADisplayLink) {
        guard let view else { link.invalidate(); return }
        view.tick()
    }
}
#endif
