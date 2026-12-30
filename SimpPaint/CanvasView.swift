import AppKit

final class CanvasView: NSView {
    private let editor: Editor
    private var closeDelegate: EditorWindowDelegate?
    private var viewport = Viewport()
    var effectPreview: CanvasState? {
        didSet { needsDisplay = true }
    }
    private var state: CanvasState? { drag?.preview ?? editor.history?.current }
    private var raster: Raster? { state?.raster }
    private var selection: Selection { state?.selection ?? Selection() }

    var tool = Tool.select {
        didSet { if tool != oldValue { updatePointer() } }
    }

    var shapeStyle = ShapeStyleOption.outline
    var fillTolerance = 0
    var adjustTipSize: ((Int) -> Void)?
    var tipSize = 1 {
        didSet { if tipSize != oldValue { updatePointer() } }
    }
    private let overlay = CanvasOverlay()
    private var tipOutline: CGRect? {
        didSet {
            if let oldValue { overlay.setNeedsDisplay(oldValue.insetBy(dx: -2, dy: -2)) }
            if let tipOutline { overlay.setNeedsDisplay(tipOutline.insetBy(dx: -2, dy: -2)) }
        }
    }

    private enum Action {
        case select(Selection.Operation), resize(Edge), moveBounds, movePixels, stroke(DrawingStroke.Mode), pick

        var isShape: Bool {
            switch self {
            case .stroke(.line), .stroke(.rectangle), .stroke(.oval): true
            default: false
            }
        }

        var name: String {
            switch self {
            case .select(.replace): "Rectangle Select"
            case .select(.add): "Add Selection"
            case .select(.subtract): "Subtract Selection"
            case .resize: "Resize Selection"
            case .moveBounds: "Move Selection"
            case .movePixels: "Move Selected Pixels"
            case .stroke(let mode): mode.rawValue
            case .pick: "Pick Color"
            }
        }
    }

    private struct Drag {
        let action: Action
        let rightButton: Bool
        var mouse: MouseDrag
        let start: CGPoint
        var preview: CanvasState?
        var stroke: DrawingStroke?
        var moved: Bool {
            if action.isShape { return stroke != nil }
            return mouse.moved
        }
    }
    private var drag: Drag?
    private var panDrag: (button: Int, mouse: MouseDrag)?
    private var spaceHeld = false
    private var ants: Timer?
    private var scrolling: Timer?

    private var importID: UUID?
    private let onFileDrop: (URL) -> Void
    private var highlightsDrop = false {
        didSet { if highlightsDrop != oldValue { overlay.needsDisplay = true } }
    }

    init(editor: Editor, importID: UUID?, onFileDrop: @escaping (URL) -> Void) {
        self.importID = importID
        self.editor = editor
        self.onFileDrop = onFileDrop
        super.init(frame: .zero)
        clipsToBounds = true
        wantsLayer = true
        for line in [whiteLine, blackLine] {
            line.fillColor = nil
            layer?.addSublayer(line)
        }
        whiteLine.strokeColor = CGColor.white
        blackLine.strokeColor = CGColor.black
        blackLine.lineDashPattern = [4, 4]
        overlay.wantsLayer = true
        overlay.autoresizingMask = [.width, .height]
        addSubview(overlay)
        overlay.layer?.zPosition = 1
        registerForDraggedTypes([.fileURL])
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow,
            .mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .enabledDuringMouseDrag], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }

    private static let dropOptions: [NSPasteboard.ReadingOptionKey: Any] = [
        .urlReadingFileURLsOnly: true,
        .urlReadingContentsConformToTypes: Editor.imageTypes
    ]

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let board = sender.draggingPasteboard
        highlightsDrop = window?.attachedSheet == nil && sender.draggingSourceOperationMask.contains(.copy)
            && board.pasteboardItems?.count == 1
            && board.canReadObject(forClasses: [NSURL.self], options: Self.dropOptions)
        return highlightsDrop ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { highlightsDrop = false }

    override func draggingEnded(_ sender: NSDraggingInfo) { highlightsDrop = false }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { highlightsDrop = false }
        let board = sender.draggingPasteboard
        guard highlightsDrop, board.pasteboardItems?.count == 1,
              let url = board.readObjects(forClasses: [NSURL.self], options: Self.dropOptions)?.first as? URL else {
            return false
        }
        onFileDrop(url)
        return true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                     NSWindow.didChangeOcclusionStateNotification] {
            NotificationCenter.default.removeObserver(self, name: name, object: nil)
            if let window {
                NotificationCenter.default.addObserver(self, selector: #selector(updateAnts(_:)), name: name, object: window)
            }
        }
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(releaseSpace(_:)),
                                                   name: NSWindow.didResignKeyNotification, object: window)
        }
        if let window, !(window.delegate is EditorWindowDelegate) {
            closeDelegate = EditorWindowDelegate(window: window, editor: editor)
            window.delegate = closeDelegate
            window.isDocumentEdited = editor.history?.isModified == true
        }
        viewport.backingScale = window?.backingScaleFactor ?? 1
        updateAutoScroll()
        updateOutline()
        loadImportWhenReady()
    }

    // Initial zoom needs both the window's backing scale and the laid-out canvas size.
    private func loadImportWhenReady() {
        guard let importID, window != nil, !bounds.isEmpty else { return }
        self.importID = nil
        Task { @MainActor in editor.loadImport(importID) }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        viewport.backingScale = window?.backingScaleFactor ?? 1
        viewportChanged()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        viewport.size = bounds.size
        loadImportWhenReady()
        needsDisplay = true
        updateOutline()
        if raster != nil { DispatchQueue.main.async { self.updatePointer() } }
    }

    func load(_ image: Raster, saved: Bool) {
        editor.history = EditHistory(image, saved: saved)
        viewport.size = bounds.size
        viewport.fit(image.bounds)
        window?.makeFirstResponder(self)
        refresh()
    }

    private func refresh() {
        drag = nil
        editor.shapeMeasurement = nil
        guard let raster else { return }
        if viewport.image != raster.bounds { viewport.fit(raster.bounds) }
        editor.dimensions = "\(raster.image.width)\u{00A0}× \(raster.image.height)"
        editor.profile = raster.profileName
        editor.zoom = viewport.zoom
        selectionChanged()
    }

    private func selectionChanged() {
        editor.selectionBounds = selection.isEmpty ? nil : selection.bounds
        updateAutoScroll()
        updatePointer()
        needsDisplay = true
        updateOutline()
    }

    func undo() {
        do { try editor.history?.undo() }
        catch { editor.error = error.localizedDescription }
        refresh()
    }

    func redo() {
        do { try editor.history?.redo() }
        catch { editor.error = error.localizedDescription }
        refresh()
    }

    private func edit(_ name: String, changesImage: Bool = true, affectedBounds: CGRect? = nil,
                      _ change: (inout CanvasState) throws -> Void) {
        guard var next = editor.history?.current else { return }
        do {
            try change(&next)
            editor.history?.record(name, next, changesImage: changesImage, affectedBounds: affectedBounds)
        } catch { editor.error = error.localizedDescription }
        refresh()
    }

    @objc private func releaseSpace(_ notification: Notification? = nil) {
        guard spaceHeld else { return }
        spaceHeld = false
        updatePointer()
    }

    override func resignFirstResponder() -> Bool {
        releaseSpace()
        return super.resignFirstResponder()
    }

    override func keyUp(with event: NSEvent) {
        if event.charactersIgnoringModifiers == " " { releaseSpace() }
        else { super.keyUp(with: event) }
    }

    override func keyDown(with event: NSEvent) {
        if raster != nil, event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
            switch event.charactersIgnoringModifiers {
            case " ":
                if !event.isARepeat {
                    spaceHeld = true
                    updatePointer()
                }
                return
            case "[", "]":
                adjustTipSize?(event.charactersIgnoringModifiers == "[" ? -1 : 1)
                return
            default: break
            }
        }
        guard tool == .select || tool == .move,
              event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
            return super.keyDown(with: event)
        }
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        let delta: CGPoint
        switch event.specialKey {
        case .leftArrow: delta = CGPoint(x: -step, y: 0)
        case .rightArrow: delta = CGPoint(x: step, y: 0)
        case .upArrow: delta = CGPoint(x: 0, y: -step)
        case .downArrow: delta = CGPoint(x: 0, y: step)
        default: return super.keyDown(with: event)
        }
        guard drag == nil, panDrag == nil, !selection.isEmpty else { return }
        do {
            try editor.history?.nudge(by: delta, pixels: tool == .move,
                                      secondaryColor: editor.secondaryColor.cgColor, at: event.timestamp)
            selectionChanged()
        } catch { editor.error = error.localizedDescription }
    }

    // SwiftUI can leave commands disabled until their menu first opens.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, editor.loaded {
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            switch (modifiers, event.charactersIgnoringModifiers?.lowercased()) {
            case (.command, "x"): cut(); return true
            case (.command, "c"): editor.copyImage(); return true
            case (.command, "v"): editor.paste(); return true
            case (.command, "s"): editor.save(); return true
            case ([.command, .shift], "s"): editor.save(as: true); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    func pasteImage(_ image: Raster) {
        edit("Paste") { state in
            try state.paste(image, at: viewport.pasteOrigin(for: image.bounds.size))
            editor.tool = .move
        }
    }

    func transform(_ operation: ImageTransform) {
        edit(operation.rawValue) { try $0.transform(operation) }
    }

    func crop() {
        edit("Crop") { try $0.crop() }
    }

    func grayscale() {
        edit("Grayscale", affectedBounds: editor.history?.current.selection.bounds) { try $0.grayscale() }
    }

    func resize(to size: CGSize, settings: ResizeSettings) {
        edit(settings.mode.rawValue) { state in
            switch settings.mode {
            case .image: try state.resize(to: size, method: settings.method)
            case .canvas: try state.resizeCanvas(to: size, anchor: settings.anchor, secondaryColor: editor.secondaryColor.cgColor)
            }
        }
    }

    func convert(to preset: Preset) {
        guard let raster, !raster.matches(preset) else { return }
        edit("Convert Color Space") {
            try $0.commitPixels()
            $0.raster = try $0.raster.converted(to: preset)
        }
    }

    func convert(to depth: BitDepth) {
        guard let raster, raster.bitDepth != depth else { return }
        edit("Convert to \(depth.rawValue)") { try $0.convert(to: depth, secondaryColor: editor.secondaryColor.cgColor) }
    }

    func invertSelection() {
        edit("Invert Selection", changesImage: false) { try $0.invertSelection() }
    }

    func cut() {
        guard let state = editor.history?.current, state.canCut, editor.copyImage() else { return }
        edit("Cut", changesImage: state.canErase, affectedBounds: state.selection.bounds) {
            try $0.cutSelection(secondaryColor: editor.secondaryColor.cgColor)
        }
    }

    func eraseSelection() {
        edit("Erase Selection", affectedBounds: editor.history?.current.selection.bounds) {
            try $0.eraseSelection(secondaryColor: editor.secondaryColor.cgColor)
        }
    }

    func selectAll() {
        replaceSelection(Selection(path: CGPath(rect: viewport.image, transform: nil)), name: "Select All")
    }

    func deselect() { replaceSelection(Selection(), name: "Clear Selection") }

    private func replaceSelection(_ newSelection: Selection, name: String) {
        if drag != nil { refresh() }
        guard selection != newSelection else { return }
        edit(name, changesImage: false) {
            try $0.commitPixels()
            $0.selection = newSelection
        }
    }

    override func cancelOperation(_ sender: Any?) {
        if drag != nil { refresh() }
        else { deselect() }
    }

    private static let checkerboard: NSColor = {
        let tile = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
            NSColor(white: 0.94, alpha: 1).setFill()
            rect.fill()
            NSColor(white: 0.78, alpha: 1).setFill()
            CGRect(x: 0, y: 0, width: 8, height: 8).fill()
            CGRect(x: 8, y: 8, width: 8, height: 8).fill()
            return true
        }
        return NSColor(patternImage: tile)
    }()

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        NSColor(white: dark ? 0.2 : 0.8, alpha: 1).setFill()
        dirtyRect.fill()
        guard let state = effectPreview ?? state, let context = NSGraphicsContext.current?.cgContext else { return }
        let scale = viewport.scale
        let origin = viewport.origin
        let rect = CGRect(origin: origin, size: CGSize(width: viewport.image.width * scale,
                                                       height: viewport.image.height * scale))
        let border = backingAlignedRect(rect, options: .alignAllEdgesNearest)
        NSColor(white: dark ? 0.35 : 0.65, alpha: 1).setStroke()
        context.stroke(border.insetBy(dx: -0.5, dy: -0.5), width: 1)

        if state.raster.hasAlpha {
            Self.checkerboard.setFill()
            rect.fill()
        }
        context.saveGState()
        context.translateBy(x: origin.x, y: origin.y)
        context.scaleBy(x: scale, y: scale)
        context.interpolationQuality = viewport.zoom >= 4 ? .none : .high
        if let stroke = drag?.stroke, let preview = stroke.preview() {
            context.drawTopDown(preview, in: viewport.image)
        } else {
            state.draw(in: context)
        }
        context.restoreGState()

        viewport.drawPixelGrid(in: context)
    }

    // The cursor and drop highlight must stay above both selection strokes.
    private final class CanvasOverlay: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func draw(_ dirtyRect: NSRect) {
            (superview as? CanvasView)?.drawOverlay()
        }
    }

    private func drawOverlay() {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        defer {
            if highlightsDrop {
                NSColor.controlAccentColor.withAlphaComponent(0.8).setStroke()
                let border = NSBezierPath(rect: bounds.insetBy(dx: 1, dy: 1))
                border.lineWidth = 2
                border.stroke()
            }
        }

        if let tipOutline {
            context.setLineWidth(1)
            context.setStrokeColor(CGColor.white)
            context.strokeEllipse(in: tipOutline.insetBy(dx: -0.5, dy: -0.5))
            context.setStrokeColor(CGColor.black)
            context.strokeEllipse(in: tipOutline.insetBy(dx: 0.5, dy: 0.5))
            if tool == .line {
                let x = tipOutline.midX, y = tipOutline.midY
                let crosshair = [CGPoint(x: x - 6, y: y), CGPoint(x: x + 6, y: y),
                                 CGPoint(x: x, y: y - 6), CGPoint(x: x, y: y + 6)]
                context.setLineCap(.round)
                context.setStrokeColor(CGColor.white)
                context.setLineWidth(3)
                context.strokeLineSegments(between: crosshair)
                context.setStrokeColor(CGColor.black)
                context.setLineWidth(1)
                context.strokeLineSegments(between: crosshair)
            }
        }
    }

    private let whiteLine = CAShapeLayer()
    private let blackLine = CAShapeLayer()

    private func updateOutline() {
        let selection = drag?.stroke?.selection ?? selection
        guard !selection.isEmpty || blackLine.path != nil else { return }
        let origin = viewport.origin
        let scale = viewport.scale
        var transform = CGAffineTransform(translationX: origin.x, y: origin.y).scaledBy(x: scale, y: scale)
        let rect = selection.bounds.applying(transform)
        // At high zoom a rectangle can surround the entire viewport with no visible edges.
        let visible = bounds.insetBy(dx: -1, dy: -1)
        let hidden = selection.isEmpty || !rect.intersects(visible) || (rect.contains(visible) && selection.path.isRect(nil))
        let outline = hidden ? nil : selection.path.copy(using: &transform)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for line in [whiteLine, blackLine] {
            line.frame = bounds
            line.contentsScale = viewport.backingScale
            line.path = outline
        }
        CATransaction.commit()
        updateAnts()
    }

    private var pointer: CGPoint {
        convert(window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil)
    }

    private func action(at point: CGPoint, flags: NSEvent.ModifierFlags) -> Action? {
        switch tool {
        case .brush: return .stroke(.brush)
        case .line: return .stroke(.line)
        case .rectangle: return .stroke(.rectangle)
        case .oval: return .stroke(.oval)
        case .eraser: return .stroke(.erase)
        case .picker: return .pick
        case .fill: return nil
        case .move: return selection.contains(viewport.pixel(point)) ? .movePixels : nil
        case .select: break
        }
        if flags.contains(.option) { return .select(.subtract) }
        if flags.contains(.shift) { return .select(.add) }
        if let edge = selection.edge(at: viewport.location(point), scale: viewport.scale) {
            return .resize(edge)
        }
        return selection.contains(viewport.pixel(point)) ? .moveBounds : .select(.replace)
    }

    private enum CursorMark { case add, subtract, erase }

    private static let addCursor = markedCrosshair(.add)
    private static let subtractCursor = markedCrosshair(.subtract)
    private static let eraseCursor = markedCrosshair(.erase)

    private static func markedCrosshair(_ mark: CursorMark) -> NSCursor {
        let crosshair = NSCursor.crosshair
        let base = crosshair.image
        let hotspot = crosshair.hotSpot
        let x = hotspot.x + 8
        let y = hotspot.y + 8
        let size = NSSize(width: max(base.size.width, x + 5), height: max(base.size.height, y + 5))
        let image = NSImage(size: size, flipped: true) { _ in
            base.draw(in: NSRect(origin: .zero, size: base.size), from: .zero, operation: .sourceOver,
                      fraction: 1, respectFlipped: true, hints: nil)
            let sign = NSBezierPath()
            if mark == .erase {
                sign.move(to: CGPoint(x: x - 2.5, y: y - 2.5))
                sign.line(to: CGPoint(x: x + 2.5, y: y + 2.5))
                sign.move(to: CGPoint(x: x - 2.5, y: y + 2.5))
                sign.line(to: CGPoint(x: x + 2.5, y: y - 2.5))
            } else {
                sign.move(to: CGPoint(x: x - 3, y: y))
                sign.line(to: CGPoint(x: x + 3, y: y))
                if mark == .add {
                    sign.move(to: CGPoint(x: x, y: y - 3))
                    sign.line(to: CGPoint(x: x, y: y + 3))
                }
            }
            sign.lineCapStyle = .round
            NSColor.white.setStroke()
            sign.lineWidth = 3
            sign.stroke()
            NSColor.black.setStroke()
            sign.lineWidth = 1.5
            sign.stroke()
            return true
        }
        return NSCursor(image: image, hotSpot: hotspot)
    }

    private static let hiddenCursor = NSCursor(image: NSImage(size: NSSize(width: 1, height: 1)), hotSpot: .zero)

    private func updatePointer() {
        tipOutline = nil
        let point = pointer
        if panDrag?.mouse.moved == true || panDrag?.button == 0 {
            editor.mouse = bounds.contains(point) ? viewport.pixel(point) : nil
            NSCursor.closedHand.set()
            return
        }
        guard raster != nil, bounds.contains(point) else {
            editor.mouse = nil
            return
        }
        editor.mouse = viewport.pixel(point)
        if spaceHeld && drag == nil {
            NSCursor.openHand.set()
            return
        }
        switch drag?.action ?? action(at: point, flags: NSEvent.modifierFlags) {
        case .stroke(.rectangle), .stroke(.oval): NSCursor.crosshair.set()
        case .stroke, .pick:
            let footprint = RoundTip.footprint(at: viewport.location(point), size: drag?.stroke?.size ?? tipSize)
            let scale = viewport.scale
            let diameter = footprint.width * scale
            let isLine = tool == .line
            let minimumDiameter: CGFloat = isLine ? 24 : 8
            if diameter >= minimumDiameter {
                // Snap only the origin so fractional zoom never changes the diameter during motion.
                let origin = convertToBacking(CGPoint(x: viewport.origin.x + footprint.minX * scale,
                                                      y: viewport.origin.y + footprint.minY * scale))
                let snapped = convertFromBacking(CGPoint(x: origin.x.rounded(), y: origin.y.rounded()))
                tipOutline = CGRect(origin: snapped, size: CGSize(width: diameter, height: diameter))
            }
            if diameter < minimumDiameter || (!isLine && diameter > min(bounds.width, bounds.height)) {
                NSCursor.crosshair.set()
            } else {
                Self.hiddenCursor.set()
            }
        case .resize(let edge): edge.cursor.set()
        case .moveBounds, .movePixels: (drag == nil ? NSCursor.openHand : .closedHand).set()
        case .select(.replace): NSCursor.crosshair.set()
        case .select(.add): Self.addCursor.set()
        case .select(.subtract): Self.subtractCursor.set()
        case nil where tool == .fill:
            let erase = raster?.hasAlpha == true && NSEvent.modifierFlags.contains(.option)
            (erase ? Self.eraseCursor : NSCursor.crosshair).set()
        case nil: NSCursor.arrow.set()
        }
    }

    override func mouseMoved(with event: NSEvent) { updatePointer() }
    override func mouseEntered(with event: NSEvent) { updatePointer() }
    override func mouseExited(with event: NSEvent) {
        tipOutline = nil
        editor.mouse = nil
        if panDrag == nil { NSCursor.arrow.set() }
    }
    override func cursorUpdate(with event: NSEvent) { updatePointer() }
    override func flagsChanged(with event: NSEvent) {
        if !event.modifierFlags.contains(.command) { scrollMode.commandReleased() }
        if drag?.action.isShape == true {
            return applyDrag(at: pointer, flags: event.modifierFlags)
        }
        updatePointer()
    }

    override func rightMouseDown(with event: NSEvent) {
        guard tool == .brush || tool == .line || tool == .rectangle || tool == .oval || tool == .picker || tool == .fill else {
            return super.rightMouseDown(with: event)
        }
        mouseDown(with: event)
    }

    override func rightMouseDragged(with event: NSEvent) { mouseDragged(with: event) }
    override func rightMouseUp(with event: NSEvent) { mouseUp(with: event) }

    override func mouseDown(with event: NSEvent) {
        guard panDrag == nil, drag == nil else { return }
        window?.makeFirstResponder(self)
        if spaceHeld && event.type == .leftMouseDown { return beginPan(event) }
        let point = convert(event.locationInWindow, from: nil)
        if tool == .fill {
            let color = event.type == .rightMouseDown ? editor.secondaryColor : editor.primaryColor
            do {
                if let result = try state?.floodFill(at: viewport.pixel(point), tolerance: fillTolerance,
                                                     color: color.cgColor, erase: event.modifierFlags.contains(.option)) {
                    editor.history?.record(tool.rawValue, result.state, affectedBounds: result.bounds)
                    refresh()
                }
            } catch { editor.error = error.localizedDescription }
            return
        }
        guard raster != nil, let action = action(at: point, flags: event.modifierFlags) else { return }
        drag = Drag(action: action, rightButton: event.type == .rightMouseDown,
                    mouse: MouseDrag(from: point), start: tool == .line ? viewport.location(point) : viewport.pixel(point))
        switch action {
        case .stroke(.line), .stroke(.rectangle), .stroke(.oval): updatePointer()
        case .stroke, .pick: applyDrag(at: point)
        default: updatePointer()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if panDrag != nil { return panToMouse(event) }
        // After Escape, AppKit still sends drag events until the button is released.
        if drag == nil { return updatePointer() }
        guard drag?.rightButton == (event.type == .rightMouseDragged) else { return }
        let point = convert(event.locationInWindow, from: nil)
        if drag?.action.isShape == true { return applyDrag(at: point, flags: event.modifierFlags) }
        if case .pick = drag?.action { return applyDrag(at: point) }
        guard drag?.mouse.advance(to: point) != nil || drag?.stroke != nil else { return }
        applyDrag(at: point)
    }

    private func applyDrag(at point: CGPoint, flags: NSEvent.ModifierFlags = NSEvent.modifierFlags) {
        guard let drag, var preview = state, let initial = editor.history?.current.selection else { return }
        let pixel = viewport.pixel(point)
        let image = viewport.image
        do {
            switch drag.action {
            case .pick:
                if let sample = preview.sampledColor(at: viewport.location(point), size: tipSize),
                   let color = NSColor(cgColor: sample) {
                    if drag.rightButton { editor.secondaryColor = color }
                    else { editor.primaryColor = color }
                }
                updatePointer()
                return
            case .stroke(let mode):
                let location = viewport.location(point)
                if drag.stroke == nil {
                    if mode.isClosedShape && pixel == drag.start { return updatePointer() }
                    if mode == .line && RoundTip.center(at: location, size: tipSize) == RoundTip.center(at: drag.start, size: tipSize) {
                        return updatePointer()
                    }
                    let color = mode != .erase && !drag.rightButton ? editor.primaryColor : editor.secondaryColor
                    self.drag?.stroke = try DrawingStroke(preview, size: tipSize, mode: mode, color: color.cgColor)
                    updateOutline()
                }
                if mode.isClosedShape {
                    let interior = drag.rightButton ? editor.primaryColor : editor.secondaryColor
                    self.drag?.stroke?.updateShape(from: drag.start, to: pixel, constrained: flags.contains(.shift),
                                                   style: shapeStyle, interior: interior.cgColor)
                } else if mode == .line {
                    self.drag?.stroke?.updateLine(from: drag.start, to: location, constrained: flags.contains(.shift))
                } else {
                    self.drag?.stroke?.extend(to: location)
                }
                editor.shapeMeasurement = self.drag?.stroke?.measurement
                updateAutoScroll()
                updatePointer()
                needsDisplay = true
                return
            case .select(let operation):
                preview.selection = initial.selecting(from: drag.start, to: pixel, within: image, operation: operation)
            case .resize(let edge):
                preview.selection = edge.resized(initial.bounds, to: viewport.location(point), within: image)
            case .moveBounds, .movePixels:
                let delta = CGPoint(x: pixel.x - drag.start.x, y: pixel.y - drag.start.y)
                if case .movePixels = drag.action {
                    try preview.liftPixels(secondaryColor: editor.secondaryColor.cgColor)
                    let start = editor.history?.current.floating?.offset ?? .zero
                    preview.floating?.offset = CGPoint(x: start.x + delta.x, y: start.y + delta.y)
                }
                preview.selection = initial.moved(by: delta)
            }
            self.drag?.preview = preview
            selectionChanged()
        } catch {
            refresh()
            editor.error = error.localizedDescription
        }
    }

    override func mouseUp(with event: NSEvent) {
        if panDrag != nil { return endPan(event) }
        guard let drag, drag.rightButton == (event.type == .rightMouseUp) else { return }
        let point = convert(event.locationInWindow, from: nil)
        if case .pick = drag.action {
            applyDrag(at: point)
            self.drag = nil
            return
        }
        if case .stroke = drag.action {
            applyDrag(at: point, flags: event.modifierFlags)
            do {
                if let stroke = self.drag?.stroke, let result = try stroke.result() {
                    editor.history?.record(drag.action.name, result, affectedBounds: stroke.affectedBounds)
                }
            } catch { editor.error = error.localizedDescription }
        } else if drag.moved {
            applyDrag(at: point)
            if let preview = self.drag?.preview, preview.selection != editor.history?.current.selection {
                switch drag.action {
                case .pick: break
                case .movePixels, .stroke:
                    editor.history?.record(drag.action.name, preview)
                case .select(.replace), .moveBounds:
                    replaceSelection(preview.selection, name: drag.action.name)
                case .resize, .select:
                    edit(drag.action.name, changesImage: false) { try $0.reshapeSelection(to: preview.selection, secondaryColor: editor.secondaryColor.cgColor) }
                }
            }
        } else if !selection.contains(drag.start) {
            switch drag.action {
            case .select(.replace), .resize: deselect()
            default: break
            }
        }
        self.drag = nil
        editor.shapeMeasurement = nil
        selectionChanged()
    }

    override func otherMouseDown(with event: NSEvent) {
        guard event.buttonNumber == 2 else { return super.otherMouseDown(with: event) }
        beginPan(event)
    }

    private func beginPan(_ event: NSEvent) {
        guard raster != nil, drag == nil, panDrag == nil else { return }
        scrollMode = .ignoreMomentum
        panDrag = (event.buttonNumber, MouseDrag(from: convert(event.locationInWindow, from: nil)))
        updatePointer()
    }

    override func otherMouseDragged(with event: NSEvent) {
        guard event.buttonNumber == 2 else { return super.otherMouseDragged(with: event) }
        panToMouse(event)
    }

    private func panToMouse(_ event: NSEvent) {
        guard panDrag?.button == event.buttonNumber else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard let delta = panDrag?.mouse.advance(to: point) else { return }
        viewport.pan(x: delta.x, y: delta.y)
        viewportChanged()
    }

    override func otherMouseUp(with event: NSEvent) {
        guard event.buttonNumber == 2 else { return super.otherMouseUp(with: event) }
        endPan(event)
    }

    private func endPan(_ event: NSEvent) {
        guard panDrag?.button == event.buttonNumber else { return }
        panToMouse(event)
        let fit = event.buttonNumber == 2 && panDrag?.mouse.moved == false
        panDrag = nil
        if fit {
            zoom(to: nil)
        } else {
            if !bounds.contains(pointer) { NSCursor.arrow.set() }
            updatePointer()
        }
    }

    private func viewportChanged() {
        editor.zoom = viewport.zoom
        if drag?.moved == true { applyDrag(at: pointer) }
        updatePointer()
        needsDisplay = true
        updateOutline()
    }

    func zoom(by factor: CGFloat) {
        zoom(to: viewport.zoom * factor)
    }

    func zoom(to level: CGFloat?) {
        guard raster != nil else { return }
        scrollMode = .ignoreMomentum
        if let level {
            viewport.setZoom(level)
        } else {
            viewport.zoomToFit()
        }
        viewportChanged()
    }

    override func magnify(with event: NSEvent) {
        guard raster != nil else { return }
        viewport.magnify(1 + event.magnification, at: convert(event.locationInWindow, from: nil))
        viewportChanged()
    }

    private var scrollMode = ScrollMode.pan

    override func scrollWheel(with event: NSEvent) {
        guard raster != nil else { return }
        guard event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 else { return }
        scrollMode.update(command: event.modifierFlags.contains(.command), momentum: !event.momentumPhase.isEmpty)
        switch scrollMode {
        case .ignoreMomentum: return
        case .zoom:
            let steps = event.scrollingDeltaY / (event.hasPreciseScrollingDeltas ? 25 : 1)
            viewport.magnify(pow(1.1, steps), at: convert(event.locationInWindow, from: nil))
        case .pan:
            let factor: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
            viewport.pan(x: event.scrollingDeltaX * factor, y: event.scrollingDeltaY * factor)
        }
        viewportChanged()
    }

    @objc private func updateAnts(_ notification: Notification? = nil) {
        if window?.isKeyWindow != true || window?.occlusionState.contains(.visible) != true || blackLine.path == nil {
            ants?.invalidate()
            ants = nil
        } else if ants == nil {
            ants = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    self.blackLine.lineDashPhase = (self.blackLine.lineDashPhase + 1).truncatingRemainder(dividingBy: 8)
                    CATransaction.commit()
                }
            }
        }
    }

    private func updateAutoScroll() {
        if window == nil || drag?.moved != true {
            scrolling?.invalidate()
            scrolling = nil
        } else if scrolling == nil {
            scrolling = Timer.scheduledTimer(withTimeInterval: 1 / 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.autoScroll() }
            }
        }
    }

    private func autoScroll() {
        func speed(_ value: CGFloat, _ length: CGFloat) -> CGFloat {
            min(24, max(0, (14 - value) / 3)) - min(24, max(0, (value - length + 14) / 3))
        }
        let point = pointer
        let old = viewport.origin
        viewport.pan(x: speed(point.x, bounds.width), y: speed(point.y, bounds.height))
        if old != viewport.origin { viewportChanged() }
    }
}
