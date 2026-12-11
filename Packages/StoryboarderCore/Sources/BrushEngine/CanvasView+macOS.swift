#if os(macOS)
import AppKit
import Metal
import QuartzCore
import simd

/// The drawing surface on the Mac. A pen tablet or the mouse draws (tablet pressure and tilt
/// when there is one); the trackpad scrolls to pan, pinches to zoom and twists to rotate, and a
/// two-finger double tap (smart zoom) fits the board again. ⌘-scroll zooms with a mouse wheel;
/// a middle-button drag pans.
public final class CanvasView: NSView {
    private let metalLayer = CAMetalLayer()

    public var engine: CanvasEngine? {
        didSet {
            engine?.displayRequest = { [weak self] in self?.setNeedsRender() }
            resetViewport(animated: false)
        }
    }

    /// Space kept clear around the fitted canvas (for floating chrome).
    public var fitInsets = NSEdgeInsets(top: 24, left: 24, bottom: 24, right: 24) {
        didSet {
            guard !NSEdgeInsetsEqual(fitInsets, oldValue) else { return }
            if !userMovedViewport { resetViewport(animated: window != nil) }
        }
    }

    // Callbacks to the app (the same as on iPad; the Pencil ones never fire here).
    public var onUndo: (() -> Void)?
    public var onRedo: (() -> Void)?
    public var onPencilDoubleTap: (() -> Void)?
    public var onPencilSqueeze: ((CGPoint) -> Void)?
    public var onHover: ((CGPoint?, CGFloat) -> Void)?
    public var onPinchOut: (() -> Void)?
    public var onStrokeActive: ((Bool) -> Void)?
    public var onViewportChange: ((CGAffineTransform) -> Void)?
    public var onLassoChange: (([CGPoint]?) -> Void)?
    public var onSelectionChange: (() -> Void)?

    public enum InputMode { case draw, select }
    public var inputMode: InputMode = .draw {
        didSet {
            guard inputMode != oldValue else { return }
            engine?.cancelStroke()
            drawing = false
            lassoPoints = []
            onLassoChange?(nil)
            window?.invalidateCursorRects(for: self)
        }
    }

    public private(set) var pencilOnly = false
    public var allowFingerDrawing = true

    // Viewport: canvas (working px) → view points (top-left origin: the view is flipped).
    private(set) var viewScale: CGFloat = 1
    private(set) var viewCenter: CGPoint = .zero
    private(set) var viewRotation: CGFloat = 0
    private var userMovedViewport = false

    private var drawing = false
    private var panning: CGPoint?
    private var lassoPoints: [CGPoint] = []
    private var dragStart: (point: CGPoint, transform: CGAffineTransform)?
    /// A trackpad gesture (pinch or rotate) in progress, with where it started.
    private var gesture: (scale: CGFloat, rotation: CGFloat, liftedSelection: Bool)?
    private var gestureSelection: (transform: CGAffineTransform, anchor: CGPoint, magnify: CGFloat, rotate: CGFloat)?
    private var displayLink: CADisplayLink?
    public var maximumFrameRate: Float = 120 {
        didSet { if maximumFrameRate != oldValue { displayLink?.preferredFrameRateRange = frameRateRange } }
    }
    private var frameRateRange: CAFrameRateRange {
        let top = max(60, maximumFrameRate)
        return CAFrameRateRange(minimum: 60, maximum: top, preferred: top)
    }
    private var needsRender = true
    private var viewportAnimation: ViewportAnimation?
    public var viewportSpring = (response: 0.38, dampingFraction: 0.9)
    private var trackingArea: NSTrackingArea?

    public override init(frame: NSRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    public override var isFlipped: Bool { true }
    public override var acceptsFirstResponder: Bool { false }
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    public override var mouseDownCanMoveWindow: Bool { false }

    public override func makeBackingLayer() -> CALayer { metalLayer }

    private func setup() {
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        metalLayer.device = GPU.shared?.device
        metalLayer.pixelFormat = GPU.displayFormat
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = false
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metalLayer.maximumDrawableCount = 3
        metalLayer.presentsWithTransaction = false
        metalLayer.needsDisplayOnBoundsChange = false
        metalLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        allowedTouchTypes = []
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        displayLink?.invalidate()
        displayLink = nil
        guard window != nil else { return }
        updateScale()
        let link = displayLink(target: DisplayLinkProxy(self), selector: #selector(DisplayLinkProxy.tick))
        link.preferredFrameRateRange = frameRateRange
        link.add(to: .main, forMode: .common)
        displayLink = link
        setNeedsRender()
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateScale()
    }

    private func updateScale() {
        let s = window?.backingScaleFactor ?? 2
        metalLayer.contentsScale = s
        metalLayer.drawableSize = CGSize(width: max(1, bounds.width * s), height: max(1, bounds.height * s))
        setNeedsRender()
    }

    public override func layout() {
        super.layout()
        updateScale()
        if !userMovedViewport { resetViewport(animated: false) }
    }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateScale()
        if !userMovedViewport { resetViewport(animated: false) }
    }

    func setNeedsRender() { needsRender = true }

    // MARK: Cursor & hover

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect, .cursorUpdate],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    public override func cursorUpdate(with event: NSEvent) {
        (inputMode == .select ? NSCursor.crosshair : NSCursor.crosshair).set()
    }

    public override func mouseMoved(with event: NSEvent) {
        onHover?(convert(event.locationInWindow, from: nil), 0)
    }

    public override func mouseExited(with event: NSEvent) {
        onHover?(nil, 0)
    }

    // MARK: Viewport

    private var canvasSize: CGSize {
        guard let e = engine else { return CGSize(width: 1, height: 1) }
        return CGSize(width: e.workingSize.width, height: e.workingSize.height)
    }

    private var available: CGRect {
        CGRect(x: fitInsets.left, y: fitInsets.top,
               width: max(1, bounds.width - fitInsets.left - fitInsets.right),
               height: max(1, bounds.height - fitInsets.top - fitInsets.bottom))
    }

    private var fitScale: CGFloat {
        max(0.01, min(available.width / canvasSize.width, available.height / canvasSize.height))
    }

    private var fitCenter: CGPoint { CGPoint(x: available.midX, y: available.midY) }

    public func resetViewport(animated: Bool) {
        userMovedViewport = false
        setViewport(scale: fitScale, center: fitCenter, rotation: 0, animated: animated)
    }

    /// Zooms by `factor` keeping the canvas point under `anchor` (view points) in place.
    public func zoom(by factor: CGFloat, at anchor: CGPoint? = nil) {
        let a = anchor ?? CGPoint(x: bounds.midX, y: bounds.midY)
        let s = min(max(viewScale * factor, fitScale * 0.25), fitScale * 12)
        let k = s / viewScale
        let c = CGPoint(x: a.x - (a.x - viewCenter.x) * k, y: a.y - (a.y - viewCenter.y) * k)
        userMovedViewport = true
        setViewport(scale: s, center: c, rotation: viewRotation, animated: false)
    }

    /// 100%: one canvas pixel per screen pixel.
    public func zoomToActualSize() {
        let s = 1 / (window?.backingScaleFactor ?? 2)
        userMovedViewport = true
        setViewport(scale: s, center: viewCenter, rotation: 0, animated: true)
    }

    private func setViewport(scale s: CGFloat, center c: CGPoint, rotation r: CGFloat, animated: Bool) {
        if animated {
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

    public var canvasToView: CGAffineTransform {
        CGAffineTransform(translationX: viewCenter.x, y: viewCenter.y)
            .rotated(by: viewRotation)
            .scaledBy(x: viewScale, y: viewScale)
            .translatedBy(x: -canvasSize.width / 2, y: -canvasSize.height / 2)
    }

    public func viewToCanvas(_ p: CGPoint) -> CGPoint { p.applying(canvasToView.inverted()) }

    /// After a pinch or rotation: past "fit" asks for Boards, near it snaps back, near a right
    /// angle snaps square.
    private func settleViewport() {
        if viewScale < fitScale * 0.62 {
            onPinchOut?()
            resetViewport(animated: true)
        } else if viewScale < fitScale * 1.04 && abs(viewRotation) < 0.2 {
            resetViewport(animated: true)
        } else {
            let quarter = CGFloat.pi / 2
            let snapped = (viewRotation / quarter).rounded() * quarter
            if abs(snapped - viewRotation) < 0.09 { setViewport(scale: viewScale, center: viewCenter, rotation: snapped, animated: true) }
        }
    }

    // MARK: Trackpad

    public override func scrollWheel(with event: NSEvent) {
        guard engine != nil else { return }
        let p = convert(event.locationInWindow, from: nil)
        if event.modifierFlags.contains(.command) || (!event.hasPreciseScrollingDeltas && event.modifierFlags.contains(.option)) {
            // ⌘-scroll (or a plain mouse wheel with ⌥) zooms around the pointer.
            let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.01 : event.scrollingDeltaY * 0.1
            zoom(by: exp(delta), at: p)
            return
        }
        // Two-finger scroll pans, like every Mac canvas.
        viewportAnimation = nil
        userMovedViewport = true
        let k: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
        setViewport(scale: viewScale, center: CGPoint(x: viewCenter.x + event.scrollingDeltaX * k,
                                                      y: viewCenter.y + event.scrollingDeltaY * k),
                    rotation: viewRotation, animated: false)
    }

    public override func magnify(with event: NSEvent) {
        guard let engine else { return }
        let p = convert(event.locationInWindow, from: nil)
        switch event.phase {
        case .began:
            beginTrackpadGesture(at: p)
        case .ended, .cancelled:
            endTrackpadGesture()
            return
        default: break
        }
        if var sel = gestureSelection {
            sel.magnify *= 1 + event.magnification
            gestureSelection = sel
            applySelectionGesture(engine)
            return
        }
        zoom(by: 1 + event.magnification, at: p)
    }

    public override func rotate(with event: NSEvent) {
        guard let engine else { return }
        let p = convert(event.locationInWindow, from: nil)
        switch event.phase {
        case .began:
            beginTrackpadGesture(at: p)
        case .ended, .cancelled:
            endTrackpadGesture()
            return
        default: break
        }
        // AppKit's rotation is counterclockwise degrees; the flipped view turns clockwise-positive.
        let r = -CGFloat(event.rotation) * .pi / 180
        if var sel = gestureSelection {
            sel.rotate += r
            gestureSelection = sel
            applySelectionGesture(engine)
            return
        }
        userMovedViewport = true
        let offset = CGPoint(x: viewCenter.x - p.x, y: viewCenter.y - p.y).applying(CGAffineTransform(rotationAngle: r))
        setViewport(scale: viewScale, center: CGPoint(x: p.x + offset.x, y: p.y + offset.y),
                    rotation: viewRotation + r, animated: false)
    }

    public override func smartMagnify(with event: NSEvent) {
        if userMovedViewport { resetViewport(animated: true) } else {
            let p = convert(event.locationInWindow, from: nil)
            let target = fitScale * 2
            let k = target / viewScale
            userMovedViewport = true
            setViewport(scale: target, center: CGPoint(x: p.x - (p.x - viewCenter.x) * k, y: p.y - (p.y - viewCenter.y) * k),
                        rotation: viewRotation, animated: true)
        }
    }

    private func beginTrackpadGesture(at p: CGPoint) {
        guard gesture == nil, let engine else { return }
        engine.cancelStroke()
        drawing = false
        onStrokeActive?(false)
        if inputMode == .select, engine.selection != nil, engine.selectionContains(viewToCanvas(p)) {
            // Pinching or twisting over the selection scales and turns it instead of the canvas.
            lassoPoints = []
            dragStart = nil
            onLassoChange?(nil)
            if !engine.isFloating { engine.liftSelection() }
            gestureSelection = (engine.floatingTransform, viewToCanvas(p), 1, 0)
        }
        gesture = (viewScale, viewRotation, gestureSelection != nil)
    }

    private func endTrackpadGesture() {
        guard gesture != nil else { return }
        gesture = nil
        if gestureSelection != nil {
            gestureSelection = nil
            onSelectionChange?()
            return
        }
        settleViewport()
    }

    private func applySelectionGesture(_ engine: CanvasEngine) {
        guard let sel = gestureSelection else { return }
        let a = sel.anchor
        let delta = CGAffineTransform(translationX: -a.x, y: -a.y)
            .concatenating(CGAffineTransform(rotationAngle: sel.rotate))
            .concatenating(CGAffineTransform(scaleX: sel.magnify, y: sel.magnify))
            .concatenating(CGAffineTransform(translationX: a.x, y: a.y))
        engine.floatingTransform = sel.transform.concatenating(delta)
        onSelectionChange?()
    }

    // MARK: Pointer drawing

    public override func otherMouseDown(with event: NSEvent) {
        panning = convert(event.locationInWindow, from: nil)
        NSCursor.closedHand.push()
    }

    public override func otherMouseDragged(with event: NSEvent) {
        guard let last = panning else { return }
        let p = convert(event.locationInWindow, from: nil)
        userMovedViewport = true
        setViewport(scale: viewScale, center: CGPoint(x: viewCenter.x + p.x - last.x, y: viewCenter.y + p.y - last.y),
                    rotation: viewRotation, animated: false)
        panning = p
    }

    public override func otherMouseUp(with event: NSEvent) {
        panning = nil
        NSCursor.pop()
    }

    public override func mouseDown(with event: NSEvent) {
        guard let engine, gesture == nil else { return }
        if event.subtype == .tabletPoint { pencilOnly = true }
        let viewPoint = convert(event.locationInWindow, from: nil)
        if inputMode == .select {
            drawing = true
            let p = viewToCanvas(viewPoint)
            if engine.selection != nil, engine.selectionContains(p) {
                if !engine.isFloating { engine.liftSelection() }
                dragStart = (p, engine.floatingTransform)
            } else {
                lassoPoints = [p]
                onLassoChange?(lassoPoints)
            }
            return
        }
        guard engine.acceptsInput else { return }
        // Every tablet sample matters for a smooth line: don't let AppKit merge drags.
        NSEvent.isMouseCoalescingEnabled = false
        drawing = true
        lastSamplePoint = nil
        engine.beginStroke(sample(event))
        onStrokeActive?(true)
        onHover?(nil, 0)
        renderNow()
    }

    public override func mouseDragged(with event: NSEvent) {
        guard let engine, drawing else { return }
        let viewPoint = convert(event.locationInWindow, from: nil)
        if inputMode == .select {
            let p = viewToCanvas(viewPoint)
            if let drag = dragStart {
                engine.floatingTransform = drag.transform.concatenating(CGAffineTransform(translationX: p.x - drag.point.x, y: p.y - drag.point.y))
                onSelectionChange?()
            } else if !lassoPoints.isEmpty {
                lassoPoints.append(p)
                onLassoChange?(lassoPoints)
            }
            return
        }
        engine.continueStroke([sample(event)], predicted: [])
        renderNow()
    }

    public override func mouseUp(with event: NSEvent) {
        NSEvent.isMouseCoalescingEnabled = true
        guard let engine, drawing else { return }
        drawing = false
        if inputMode == .select {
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
        engine.continueStroke([sample(event, lifting: true)], predicted: [])
        engine.endStroke()
        onStrokeActive?(false)
        onHover?(convert(event.locationInWindow, from: nil), 0)
        renderNow()
    }

    /// Escape mid-stroke drops it.
    public func cancelStroke() {
        NSEvent.isMouseCoalescingEnabled = true
        guard drawing else { return }
        drawing = false
        engine?.cancelStroke()
        dragStart = nil
        lassoPoints = []
        onLassoChange?(nil)
        onStrokeActive?(false)
    }

    private var lastSyntheticPressure: Float = 0.5
    private var lastSamplePoint: (CGPoint, TimeInterval)?

    private func sample(_ event: NSEvent, lifting: Bool = false) -> InputSample {
        let viewPoint = convert(event.locationInWindow, from: nil)
        let p = viewToCanvas(viewPoint)
        var pressure: Float
        var altitude: Float = .pi / 2
        var azimuth: Float = 0
        if event.subtype == .tabletPoint {
            pressure = lifting ? max(0.05, event.pressure) : event.pressure
            let tilt = event.tilt                   // -1…1 on each axis, 0 when upright
            let lean = min(1, hypot(tilt.x, tilt.y))
            altitude = Float((1 - lean) * .pi / 2)
            if lean > 0.01 { azimuth = Float(atan2(-tilt.y, tilt.x) - viewRotation) }
        } else {
            // A mouse or trackpad click has no pressure: derive it from speed (slow = heavier).
            if let (lp, lt) = lastSamplePoint, event.timestamp > lt {
                let speed = hypot(viewPoint.x - lp.x, viewPoint.y - lp.y) / (event.timestamp - lt)
                let target = Float(max(0.25, min(0.95, 1.0 - speed / 2600)))
                lastSyntheticPressure += (target - lastSyntheticPressure) * 0.25
            } else {
                lastSyntheticPressure = 0.6
            }
            pressure = lastSyntheticPressure
        }
        lastSamplePoint = (viewPoint, event.timestamp)
        return InputSample(location: SIMD2(Float(p.x), Float(p.y)), pressure: min(1, max(0, pressure)),
                           altitude: altitude, azimuth: azimuth, time: event.timestamp)
    }

    // MARK: Rendering

    fileprivate func tick(_ link: CADisplayLink) {
        if let anim = viewportAnimation {
            let state = anim.state(at: link.targetTimestamp)
            let v = state.done ? anim.target : state.value
            viewScale = v[0]; viewCenter = CGPoint(x: v[1], y: v[2]); viewRotation = v[3]
            onViewportChange?(canvasToView)
            if state.done { viewportAnimation = nil }
            needsRender = true
        }
        if needsRender { renderNow() }
    }

    public func renderNow() {
        needsRender = false
        guard let engine, let gpu = GPU.shared, bounds.width > 0, bounds.height > 0,
              let drawable = metalLayer.nextDrawable(),
              let cb = gpu.queue.makeCommandBuffer() else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return }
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
            let scale = i == 0 || i == 3 ? 0.0001 : 0.01
            if abs(x) > scale || abs(v) > scale * 10 { settled = false }
        }
        return (value, vel, settled)
    }
}

private final class DisplayLinkProxy: NSObject {
    weak var view: CanvasView?
    init(_ view: CanvasView) { self.view = view }
    @objc func tick(_ link: CADisplayLink) {
        guard let view else { link.invalidate(); return }
        view.tick(link)
    }
}
#endif
