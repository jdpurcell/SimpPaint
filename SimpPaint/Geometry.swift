import AppKit

struct MouseDrag {
    private static let threshold: CGFloat = 2
    private var previous: CGPoint
    private(set) var moved = false

    init(from point: CGPoint) {
        previous = point
    }

    mutating func advance(to point: CGPoint) -> CGPoint? {
        let delta = CGPoint(x: point.x - previous.x, y: point.y - previous.y)
        guard moved || hypot(delta.x, delta.y) >= Self.threshold else { return nil }
        moved = true
        previous = point
        return delta
    }
}

extension CGRect {
    init(fromPixel start: CGPoint, through end: CGPoint, square: Bool = false) {
        var dx = end.x - start.x, dy = end.y - start.y
        if square {
            let length = max(abs(dx), abs(dy))
            dx = dx < 0 ? -length : length
            dy = dy < 0 ? -length : length
        }
        self.init(x: start.x + min(0, dx), y: start.y + min(0, dy),
                  width: abs(dx) + 1, height: abs(dy) + 1)
    }
}

enum PixelOval {
    static func span(in rect: CGRect, row: Int, inset: CGFloat = 0) -> CGRect {
        let a = rect.width / 2, b = rect.height / 2
        let y = abs(CGFloat(row) + 0.5 - rect.midY)
        guard inset < min(a, b), y < b - inset else { return .null }

        func halfWidth(at height: CGFloat) -> CGFloat {
            a * sqrt(1 - (height / b) * (height / b))
        }

        var x = halfWidth(at: y)
        if inset > 0 {
            // Find the point on the outer ellipse whose inward normal reaches this
            // row at the requested depth. Shrinking both radii would thin the sides.
            var low = y, high = y + inset
            for _ in 0..<32 {
                let height = (low + high) / 2
                let width = halfWidth(at: height)
                let nx = width / (a * a), ny = height / (b * b)
                let scale = inset / sqrt(nx * nx + ny * ny)
                x = width - nx * scale
                if height - ny * scale <= y { low = height }
                else { high = height }
            }
        }

        // Test pixel centers and mirror the left edge for exact symmetry.
        let margin = ceil(a - x - 0.5)
        guard margin < a else { return .null }
        return CGRect(x: rect.minX + margin, y: CGFloat(row), width: rect.width - 2 * margin, height: 1)
    }
}

enum PixelLine {
    static func rasterize(from start: CGPoint, to end: CGPoint, size: Int, constrained: Bool,
                          within clip: CGRect) -> (rows: [CGRect], length: Int) {
        let center = RoundTip.center(at: start, size: size)
        let target = RoundTip.center(at: end, size: size)
        var dx = target.x - center.x
        var dy = target.y - center.y
        guard dx != 0 || dy != 0 else { return ([], 0) }
        if constrained {
            let threshold = tan(CGFloat.pi / 8)
            if abs(dy) < abs(dx) * threshold {
                dy = 0
            } else if abs(dx) < abs(dy) * threshold {
                dx = 0
            } else {
                let distance = ((abs(dx) + abs(dy)) / 2).rounded()
                dx = dx < 0 ? -distance : distance
                dy = dy < 0 ? -distance : distance
            }
        }

        let length = hypot(dx, dy)
        let ux = dx / length, uy = dy / length
        let half = CGFloat(size) / 2
        // Only odd sizes land on pixel centers and need half a pixel beyond each endpoint.
        let extensionLength: CGFloat = size.isMultiple(of: 2) ? 0 : 0.5
        let renderedLength = Int((length + 2 * extensionLength).rounded())
        let a = CGPoint(x: center.x - ux * extensionLength, y: center.y - uy * extensionLength)
        let b = CGPoint(x: center.x + dx + ux * extensionLength, y: center.y + dy + uy * extensionLength)
        let corners = [CGPoint(x: a.x - uy * half, y: a.y + ux * half),
                       CGPoint(x: a.x + uy * half, y: a.y - ux * half),
                       CGPoint(x: b.x + uy * half, y: b.y - ux * half),
                       CGPoint(x: b.x - uy * half, y: b.y + ux * half)]

        // Intersect the rectangle with each row of pixel centers. Include the left edge only on ties.
        let top = max(clip.minY, floor(min(a.y, b.y) - abs(ux) * half))
        let bottom = min(clip.maxY, ceil(max(a.y, b.y) + abs(ux) * half))
        guard !clip.isEmpty, top < bottom else { return ([], renderedLength) }
        var rows: [CGRect] = []
        for row in Int(top)..<Int(bottom) {
            let y = CGFloat(row) + 0.5
            var left = CGFloat.infinity, right = -CGFloat.infinity
            var p = corners[3]
            for q in corners {
                if (p.y > y) != (q.y > y) {
                    let x = p.x + (y - p.y) * (q.x - p.x) / (q.y - p.y)
                    left = min(left, x)
                    right = max(right, x)
                }
                p = q
            }
            let x = max(clip.minX, ceil(left - 0.5))
            let width = min(clip.maxX, ceil(right - 0.5)) - x
            if width > 0 { rows.append(CGRect(x: x, y: CGFloat(row), width: width, height: 1)) }
        }
        return (rows, renderedLength)
    }
}

struct ToolScroll {
    private var remainder: CGFloat = 0

    mutating func adjust(_ value: Int, in range: ClosedRange<Int>, delta: CGFloat,
                         precise: Bool, inverted: Bool, momentum: Bool) -> Int {
        guard !momentum, delta != 0 else { return value }
        let movement = inverted ? -delta : delta
        let steps: Int
        if precise {
            let pointsPerStep: CGFloat = 10
            if movement.sign != remainder.sign { remainder = 0 }
            remainder += movement
            steps = Int(remainder / pointsPerStep)
            remainder -= CGFloat(steps) * pointsPerStep
        } else {
            remainder = 0
            steps = movement > 0 ? 1 : -1
        }
        return min(range.upperBound, max(range.lowerBound, value + steps))
    }
}

enum ScrollMode {
    case pan, zoom, ignoreMomentum

    mutating func commandReleased() {
        if self == .zoom { self = .ignoreMomentum }
    }

    mutating func update(command: Bool, momentum: Bool) {
        if !momentum {
            self = command ? .zoom : .pan
        } else if !command {
            commandReleased()
        }
    }
}

struct Viewport {
    static let minimumScale: CGFloat = 1.0 / 128
    static let maximumScale: CGFloat = 64
    static let fitMargin: CGFloat = 8
    var size = CGSize.zero
    var backingScale: CGFloat = 1 {
        didSet {
            if !image.isEmpty { zoom = limitedZoom(zoom) }
        }
    }
    var image = CGRect.zero
    private(set) var zoom: CGFloat = 1
    private var center = CGPoint.zero

    var scale: CGFloat { zoom / backingScale }
    private var fitScale: CGFloat {
        min(max(1, size.width - 2 * Self.fitMargin) / image.width,
            max(1, size.height - 2 * Self.fitMargin) / image.height)
    }

    private func limitedZoom(_ proposed: CGFloat) -> CGFloat {
        let minimum = min(Self.minimumScale, fitScale) * backingScale
        return min(Self.maximumScale * backingScale, max(minimum, proposed))
    }

    var origin: CGPoint {
        CGPoint(x: size.width / 2 - center.x * scale, y: size.height / 2 - center.y * scale)
    }

    mutating func fit(_ bounds: CGRect) {
        image = bounds
        zoomToFit()
        zoom = min(1, zoom)
    }

    mutating func zoomToFit() {
        center = CGPoint(x: image.midX, y: image.midY)
        zoom = limitedZoom(fitScale * backingScale)
    }

    mutating func setZoom(_ level: CGFloat) {
        zoom = limitedZoom(level)
    }

    func location(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - origin.x) / scale, y: (point.y - origin.y) / scale)
    }

    func pixel(_ point: CGPoint) -> CGPoint {
        let p = location(point)
        return CGPoint(x: floor(p.x), y: floor(p.y))
    }

    func pasteOrigin(for size: CGSize) -> CGPoint {
        let start = location(.zero)
        return CGPoint(x: max(0, min(ceil(start.x), image.width - size.width)),
                       y: max(0, min(ceil(start.y), image.height - size.height)))
    }

    mutating func magnify(_ factor: CGFloat, at point: CGPoint) {
        let anchor = location(point)
        setZoom(zoom * factor)
        pan(x: (location(point).x - anchor.x) * scale, y: (location(point).y - anchor.y) * scale)
    }

    // Keeping the image under the viewport center also preserves the limits on resize.
    mutating func pan(x: CGFloat, y: CGFloat) {
        center.x = min(image.width, max(0, center.x - x / scale))
        center.y = min(image.height, max(0, center.y - y / scale))
    }
}

extension Viewport {
    static let gridMinimumScale: CGFloat = 16
    static let gridFullScale: CGFloat = 48
    static let gridDashLength: CGFloat = 4
    static let gridLightColor = CGColor(srgbRed: 0.0, green: 0.7, blue: 0.0, alpha: 1)
    static let gridDarkColor = CGColor(srgbRed: 0.0, green: 0.4, blue: 0.0, alpha: 1)

    func drawPixelGrid(in context: CGContext) {
        guard scale > Self.gridMinimumScale else { return }

        // Center each line on the boundary when there are two backing pixels per point.
        func lineStart(_ point: CGFloat) -> CGFloat {
            (floor(point * backingScale + 0.5) - floor(backingScale / 2)) / backingScale
        }

        let rect = CGRect(x: origin.x, y: origin.y, width: image.width * scale, height: image.height * scale)
        let visible = context.boundingBoxOfClipPath.insetBy(dx: -1, dy: -1).intersection(rect)
        guard !visible.isEmpty else { return }
        let first = location(visible.origin)
        let last = location(CGPoint(x: visible.maxX, y: visible.maxY))

        let columns = stride(from: floor(first.x) + 1, to: min(last.x, image.width), by: 1)
            .map { lineStart(origin.x + $0 * scale) }
        let rows = stride(from: floor(first.y) + 1, to: min(last.y, image.height), by: 1)
            .map { lineStart(origin.y + $0 * scale) }
        let anchor = CGPoint(x: lineStart(origin.x), y: lineStart(origin.y))

        let dash = Self.gridDashLength
        let period = 2 * dash
        func parity(_ distance: CGFloat) -> Int { Int(floor(distance / dash)) & 1 }

        context.saveGState()
        defer { context.restoreGState() }
        context.setShouldAntialias(false)
        context.interpolationQuality = .none
        context.clip(to: visible)
        let opacity = min(1, (scale - Self.gridMinimumScale) / (Self.gridFullScale - Self.gridMinimumScale))

        // All parallel lines share just two patterns. Render each as a one-point strip.
        func drawStrips(at positions: [CGFloat], from low: CGFloat, to high: CGFloat,
                        alongAnchor: CGFloat, acrossAnchor: CGFloat, crossings: [CGFloat], vertical: Bool) {
            guard !positions.isEmpty else { return }
            let start = alongAnchor + floor((low - alongAnchor) / period) * period
            let pixelLength = Int(ceil((high - start) * backingScale))
            let length = CGFloat(pixelLength) / backingScale
            let thickness = Int(backingScale)
            let format = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            guard let strip = CGContext(data: nil, width: vertical ? thickness : pixelLength,
                                        height: vertical ? pixelLength : thickness, bitsPerComponent: 8,
                                        bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                        bitmapInfo: format) else { return }
            strip.scaleBy(x: backingScale, y: backingScale)
            if vertical {
                // Swap axes so both patterns can be drawn along x.
                strip.concatenate(CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0))
            }
            strip.setShouldAntialias(false)
            strip.setBlendMode(.copy)
            strip.setAlpha(opacity)
            for phase in 0...1 {
                let first = phase == 0 ? Self.gridDarkColor : Self.gridLightColor
                let second = phase == 0 ? Self.gridLightColor : Self.gridDarkColor
                strip.setFillColor(second)
                strip.fill(CGRect(x: 0, y: 0, width: length, height: 1))
                strip.setFillColor(first)
                for x in stride(from: CGFloat(0), to: length, by: period) {
                    strip.fill(CGRect(x: x, y: 0, width: dash, height: 1))
                }
                // Only vertical strips paint the crossings. Keep the top-left pixel's shade throughout.
                for position in crossings {
                    let rect = CGRect(x: position - start, y: 0, width: 1, height: 1)
                    if vertical {
                        strip.setFillColor(parity(position - alongAnchor) == 0 ? first : second)
                        strip.fill(rect)
                    } else {
                        strip.clear(rect)
                    }
                }
                guard let image = strip.makeImage() else { return }
                for position in positions where parity(position - acrossAnchor) == phase {
                    let rect = vertical ? CGRect(x: position, y: start, width: 1, height: length)
                                        : CGRect(x: start, y: position, width: length, height: 1)
                    context.draw(image, in: rect)
                }
            }
        }
        drawStrips(at: rows, from: visible.minX, to: visible.maxX, alongAnchor: anchor.x, acrossAnchor: anchor.y,
                   crossings: columns, vertical: false)
        drawStrips(at: columns, from: visible.minY, to: visible.maxY, alongAnchor: anchor.y, acrossAnchor: anchor.x,
                   crossings: rows, vertical: true)
    }
}

// CGPath isn't Sendable, so only share an immutable snapshot, even for CGMutablePath inputs.
struct Selection: Equatable, @unchecked Sendable {
    let path: CGPath

    init(path: CGPath = CGPath(rect: .zero, transform: nil)) {
        self.path = path.copy()!
    }

    var bounds: CGRect { path.boundingBoxOfPath }
    var isEmpty: Bool { bounds.isEmpty }

    static func == (lhs: Selection, rhs: Selection) -> Bool {
        if lhs.isEmpty || rhs.isEmpty { return lhs.isEmpty && rhs.isEmpty }
        return lhs.bounds == rhs.bounds && (lhs.path == rhs.path || lhs.path.symmetricDifference(rhs.path).isEmpty)
    }

    func contains(_ pixel: CGPoint) -> Bool {
        path.contains(CGPoint(x: pixel.x + 0.5, y: pixel.y + 0.5))
    }

    func edge(at point: CGPoint, scale: CGFloat) -> Edge? {
        var rect = CGRect.zero
        guard !isEmpty, path.isRect(&rect) else { return nil }
        let tolerance = 4 / scale
        guard rect.insetBy(dx: -tolerance, dy: -tolerance).contains(point) else { return nil }
        func side(_ distance: CGFloat, length: CGFloat) -> Int {
            let inner = min(tolerance, length / 4)
            if distance <= inner { return -1 }
            if distance >= length - inner { return 1 }
            return 0
        }
        let edge = Edge(x: side(point.x - rect.minX, length: rect.width),
                        y: side(point.y - rect.minY, length: rect.height))
        return edge.x == 0 && edge.y == 0 ? nil : edge
    }

    func moved(by delta: CGPoint) -> Selection {
        var transform = CGAffineTransform(translationX: delta.x, y: delta.y)
        return Selection(path: path.copy(using: &transform)!)
    }

    // Boolean operations can shift corners by a rounding error, breaking rectangle hit testing.
    static func pixelAligned(_ path: CGPath) -> Selection {
        let aligned = CGMutablePath()
        path.applyWithBlock { element in
            let part = element.pointee
            if part.type == .closeSubpath {
                aligned.closeSubpath()
                return
            }
            // Selection paths consist only of straight edges.
            let point = CGPoint(x: part.points[0].x.rounded(), y: part.points[0].y.rounded())
            if part.type == .moveToPoint { aligned.move(to: point) }
            else { aligned.addLine(to: point) }
        }
        return Selection(path: aligned)
    }

    enum Operation { case replace, add, subtract }

    func selecting(from start: CGPoint, to end: CGPoint, within image: CGRect, operation: Operation) -> Selection {
        let drag = CGRect(fromPixel: start, through: end)
        let rect = operation == .subtract ? drag : drag.intersection(image)
        guard !rect.isEmpty else { return operation == .replace ? Selection() : self }
        let region = CGPath(rect: rect, transform: nil)
        switch operation {
        case .replace: return Selection(path: region)
        case .add: return isEmpty ? Selection(path: region) : Self.pixelAligned(path.union(region))
        case .subtract: return Self.pixelAligned(path.subtracting(region))
        }
    }
}

struct Edge {
    let x: Int
    let y: Int

    var cursor: NSCursor {
        let position: NSCursor.FrameResizePosition
        switch (x, y) {
        case (-1, -1): position = .topLeft
        case (1, -1): position = .topRight
        case (-1, 1): position = .bottomLeft
        case (1, 1): position = .bottomRight
        case (0, _): position = .top
        default: position = .left
        }
        return .frameResize(position: position, directions: .all)
    }

    func resized(_ rect: CGRect, to point: CGPoint, within image: CGRect) -> Selection {
        let limits = image.union(rect)
        let point = CGPoint(x: min(limits.maxX, max(limits.minX, point.x)),
                            y: min(limits.maxY, max(limits.minY, point.y)))
        let left = x < 0 ? min(rect.maxX - 1, point.x.rounded()) : rect.minX
        let top = y < 0 ? min(rect.maxY - 1, point.y.rounded()) : rect.minY
        let right = x > 0 ? max(left + 1, point.x.rounded()) : rect.maxX
        let bottom = y > 0 ? max(top + 1, point.y.rounded()) : rect.maxY
        let result = CGRect(x: left, y: top, width: right - left, height: bottom - top)
        return Selection(path: CGPath(rect: result, transform: nil))
    }
}
