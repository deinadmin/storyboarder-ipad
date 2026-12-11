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
        didSet { guard fitInsets != oldValue else { return }; if !userMovedViewport { resetViewport(animated: window != nil) } }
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
    /// The lasso being drawn (canvas px), or nil when it ends.
    public var onLassoChange: (([CGPoint]?) -> Void)?
    /// The selection or its placement changed.
    public var onSelectionChange: (() -> Void)?

    public enum InputMode { case draw, select }
    public var inputMode: InputMode = .draw {
        didSet {
            guard inputMode != oldValue else { return }
            engine?.cancelStroke()
            drawingTouch = nil
            lassoPoints = []
            onLassoChange?(nil)
        }
    }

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
    // Selection input
    private var lassoPoints: [CGPoint] = []
    private var dragStart: (point: CGPoint, transform: CGAffineTransform)?
    private var selectionGestureStart: (transform: CGAffineTransform, anchor: CGPoint)?
    private var displayLink: CADisplayLink?
    /// The fastest the canvas refreshes: 120 on ProMotion displays, or 60 to save battery.
    public var maximumFrameRate: Float = 120 {
        didSet { if maximumFrameRate != oldValue { displayLink?.preferredFrameRateRange = frameRateRange } }
    }
    private var frameRateRange: CAFrameRateRange {
        let top = max(60, maximumFrameRate)
        return CAFrameRateRange(minimum: 60, maximum: top, preferred: top)
    }
    private var needsRender = true
    private var viewportAnimation: ViewportAnimation?

    /// The spring the viewport moves on when it is refitted (e.g. a side panel opening). Set it
    /// to the same response and damping as the SwiftUI spring that moves the chrome, so the
    /// board and the panel travel as one.
    public var viewportSpring = (response: 0.38, dampingFraction: 0.9)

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
        link.preferredFrameRateRange = frameRateRange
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
            // Retargeting mid-flight keeps the current velocity, like a SwiftUI spring does.
            let now = CACurrentMediaTime()
            let velocity = viewportAnimation?.state(at: now).velocity ?? [0, 0, 0, 0]
            viewportAnimation = ViewportAnimation(
                target: [s, c.x, c.y, r],
                displacement: [viewScale - s, viewCenter.x - c.x, viewCenter.y - c.y, viewRotation - r],
                velocity: velocity, start: now,
                response: viewportSpring.response, damping: viewportSpring.dampingFraction)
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
            if inputMode == .select, let engine, selectionGestureStart == nil, gestureStart == nil,
               engine.selection != nil, engine.selectionContains(viewToCanvas(g.location(in: self))) {
                // Two fingers on the selection pinch, rotate and move it instead of the canvas.
                lassoPoints = []
                dragStart = nil
                onLassoChange?(nil)
                if !engine.isFloating { engine.liftSelection() }
                selectionGestureStart = (engine.floatingTransform, viewToCanvas(g.location(in: self)))
                return
            }
            if selectionGestureStart != nil { return }
            if gestureStart == nil {
                gestureStart = (viewScale, viewCenter, viewRotation, g.location(in: self))
            }
            userMovedViewport = true
        case .changed:
            let pinch = gestureRecognizers?.compactMap { $0 as? UIPinchGestureRecognizer }.first
            let rot = gestureRecognizers?.compactMap { $0 as? UIRotationGestureRecognizer }.first
            if let sel = selectionGestureStart, let engine {
                let s = pinch?.state == .changed || pinch?.state == .began ? pinch!.scale : 1
                let r = rot?.state == .changed || rot?.state == .began ? rot!.rotation : 0
                let a = sel.anchor
                let now = viewToCanvas(g.location(in: self))
                let delta = CGAffineTransform(translationX: -a.x, y: -a.y)
                    .concatenating(CGAffineTransform(rotationAngle: r))
                    .concatenating(CGAffineTransform(scaleX: s, y: s))
                    .concatenating(CGAffineTransform(translationX: now.x, y: now.y))
                engine.floatingTransform = sel.transform.concatenating(delta)
                onSelectionChange?()
                return
            }
            guard let start = gestureStart else { return }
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
            if selectionGestureStart != nil {
                selectionGestureStart = nil
                onSelectionChange?()
                return
            }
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
                dragStart = nil
                lassoPoints = []
                onLassoChange?(nil)
                onStrokeActive?(false)
            }
            return
        }
        guard drawingTouch == nil, let touch = touches.first(where: canDraw) else { return }
        if inputMode == .select {
            drawingTouch = touch
            let p = viewToCanvas(touch.preciseLocation(in: self))
            if engine.selection != nil, engine.selectionContains(p) {
                if !engine.isFloating { engine.liftSelection() }
                dragStart = (p, engine.floatingTransform)
            } else {
                // The old selection goes once this turns out to be a new lasso or a tap,
                // not the first finger of a pan.
                lassoPoints = [p]
                onLassoChange?(lassoPoints)
            }
            return
        }
        guard engine.acceptsInput else { return }
        drawingTouch = touch
        engine.beginStroke(sample(touch, event: event))
        onStrokeActive?(true)
        renderNow()
    }

    public override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let engine, let touch = drawingTouch, touches.contains(touch) else { return }
        if inputMode == .select {
            let p = viewToCanvas(touch.preciseLocation(in: self))
            if let drag = dragStart {
                engine.floatingTransform = drag.transform.concatenating(CGAffineTransform(translationX: p.x - drag.point.x, y: p.y - drag.point.y))
                onSelectionChange?()
            } else if !lassoPoints.isEmpty {
                let coalesced = event?.coalescedTouches(for: touch) ?? [touch]
                lassoPoints += coalesced.map { viewToCanvas($0.preciseLocation(in: self)) }
                onLassoChange?(lassoPoints)
            }
            return
        }
        let coalesced = event?.coalescedTouches(for: touch) ?? [touch]
        let predicted = event?.predictedTouches(for: touch) ?? []
        engine.continueStroke(coalesced.map { sample($0, event: event) }, predicted: predicted.map { sample($0, event: event) })
        renderNow()
    }

    public override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let engine, let touch = drawingTouch, touches.contains(touch) else { return }
        if inputMode == .select {
            drawingTouch = nil
            if dragStart != nil {
                dragStart = nil
            } else if lassoPoints.count > 2 {
                engine.select(polygon: lassoPoints)
            } else {
                engine.deselect()
            }
            lassoPoints = []
            onLassoChange?(nil)
            onSelectionChange?()
            return
        }
        let coalesced = event?.coalescedTouches(for: touch) ?? [touch]
        engine.continueStroke(coalesced.map { sample($0, event: event) }, predicted: [])
        engine.endStroke()
        drawingTouch = nil
        onStrokeActive?(false)
        renderNow()
    }

    public override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = drawingTouch, touches.contains(touch) else { return }
        if inputMode == .select {
            drawingTouch = nil
            dragStart = nil
            lassoPoints = []
            onLassoChange?(nil)
            return
        }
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
        } else if touch.type == .indirectPointer {
            // A trackpad or mouse: one fixed pressure, so the line matches the brush preview.
            pressure = CanvasEngine.pointerPressure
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
            // Sample at the frame's presentation time, as Core Animation does for the chrome.
            let now = displayLink.map { $0.targetTimestamp } ?? CACurrentMediaTime()
            let state = anim.state(at: now)
            let v = state.done ? anim.target : state.value
            viewScale = v[0]; viewCenter = CGPoint(x: v[1], y: v[2]); viewRotation = v[3]
            onViewportChange?(canvasToView)
            if state.done { viewportAnimation = nil }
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

/// A damped spring (unit mass, SwiftUI's response/dampingFraction parameterisation) over the
/// viewport's scale, centre x/y and rotation, solved in closed form so every frame lands
/// exactly where SwiftUI's spring would be at that time.
private struct ViewportAnimation {
    var target: [CGFloat]
    var displacement: [CGFloat]
    var velocity: [CGFloat]
    var start: CFTimeInterval
    var response: Double
    var damping: Double

    func state(at time: CFTimeInterval) -> (value: [CGFloat], velocity: [CGFloat], done: Bool) {
        let t = max(0, time - start)
        let w0 = 2 * Double.pi / max(0.01, response)
        let z = max(0.01, damping)
        let decay = exp(-z * w0 * t)
        var value = target, vel = target
        var settled = true
        for i in target.indices {
            let x0 = Double(displacement[i]), v0 = Double(velocity[i])
            let x: Double, v: Double
            if z < 1 {
                let wd = w0 * (1 - z * z).squareRoot()
                let c = cos(wd * t), s = sin(wd * t)
                x = decay * (x0 * c + (v0 + z * w0 * x0) / wd * s)
                v = decay * (v0 * c - (w0 * w0 * x0 + z * w0 * v0) / wd * s)
            } else {
                x = decay * (x0 + (v0 + w0 * x0) * t)
                v = decay * (v0 - w0 * (v0 + w0 * x0) * t)
            }
            value[i] = target[i] + CGFloat(x)
            vel[i] = CGFloat(v)
            // Settled once it's within a hundredth of a point (or of a scale/radian step) and still.
            let scale = i == 0 || i == 3 ? 0.0001 : 0.01
            if abs(x) > scale || abs(v) > scale * 10 { settled = false }
        }
        return (value, vel, settled)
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
