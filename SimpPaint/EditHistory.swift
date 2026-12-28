import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// CGImage and CGPath are immutable, so snapshots share unchanged pixels and outlines.
struct CanvasState {
    var raster: Raster
    var selection = Selection()
    var floating: FloatingPixels?
    fileprivate(set) var revision = UUID()

    var cropBounds: CGRect { selection.bounds.intersection(raster.bounds) }

    var canCut: Bool { !selection.isEmpty && (floating != nil || canErase) }

    var canErase: Bool {
        guard !cropBounds.isEmpty else { return false }
        return raster.bounds.contains(selection.bounds) ||
            !selection.path.intersection(CGPath(rect: raster.bounds, transform: nil)).isEmpty
    }

    func draw(in context: CGContext) {
        context.drawTopDown(raster.image, in: raster.bounds)
        floating?.draw(in: context, canvas: raster.bounds)
    }

    mutating func commitPixels() throws {
        if let floating {
            raster = try raster.merging(floating)
            self.floating = nil
        }
    }

    mutating func liftPixels(secondaryColor: CGColor) throws {
        guard floating == nil else { return }
        let pixels = FloatingPixels(original: raster, source: selection.path)
        raster = try raster.cutting(selection.path, secondaryColor: secondaryColor)
        floating = pixels
    }

    func clipboardPNG() throws -> Data {
        let image = try selection.isEmpty ? raster.image : selectedImage()
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, image, raster.dpi.properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        return data as Data
    }

    private func selectedImage() throws -> CGImage {
        let bounds = selection.bounds
        // Distant, disjoint pieces can have a bounding box much larger than the canvas.
        guard bounds.width * bounds.height * 4 <= CGFloat(ProcessInfo.processInfo.physicalMemory) / 4,
              let context = CGContext(data: nil, width: Int(bounds.width), height: Int(bounds.height),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: raster.image.colorSpace!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CocoaError(.fileReadTooLarge)
        }
        context.translateBy(x: -bounds.minX, y: bounds.maxY)
        context.scaleBy(x: 1, y: -1)
        let pixels = floating ?? FloatingPixels(original: raster, source: selection.path)
        pixels.draw(in: context, canvas: bounds)
        guard let image = context.makeImage() else { throw CocoaError(.fileWriteUnknown) }
        return image
    }

    mutating func paste(_ image: Raster, at origin: CGPoint) throws {
        let pixels = try image.converted(to: raster.image.colorSpace!)
        try commitPixels()
        let source = CGPath(rect: pixels.bounds, transform: nil)
        floating = FloatingPixels(original: pixels, source: source, offset: origin)
        selection = Selection(path: source).moved(by: origin)
    }

    mutating func convert(to depth: BitDepth, secondaryColor: CGColor = .white) throws {
        raster = try raster.converted(to: depth, floating: floating, secondaryColor: secondaryColor)
        if depth == .rgb { floating = nil }
    }

    mutating func reshapeSelection(to next: Selection, secondaryColor: CGColor = .white) throws {
        guard var pixels = floating, !next.isEmpty else {
            try commitPixels()
            selection = next
            return
        }

        let removed = Selection.pixelAligned(selection.path.subtracting(next.path))
        let added = Selection.pixelAligned(next.path.subtracting(selection.path)
            .intersection(CGPath(rect: raster.bounds, transform: nil)))
        if !removed.bounds.intersection(raster.bounds).isEmpty {
            raster = try raster.merging(pixels, within: removed.path)
        }
        pixels.reshape(to: next, adding: added, from: raster)
        if !added.isEmpty { raster = try raster.cutting(added.path, secondaryColor: secondaryColor) }
        floating = pixels
        selection = next
    }

    mutating func invertSelection() throws {
        try commitPixels()
        let canvas = CGPath(rect: raster.bounds, transform: nil)
        selection = selection.isEmpty ? Selection(path: canvas) : Selection.pixelAligned(canvas.subtracting(selection.path))
    }

    mutating func cutSelection(secondaryColor: CGColor) throws {
        try eraseSelection(secondaryColor: secondaryColor)
        // A floating selection can be entirely off-canvas and still contain pixels.
        floating = nil
        selection = Selection()
    }

    mutating func eraseSelection(secondaryColor: CGColor = .white) throws {
        guard canErase else { return }
        raster = try raster.cutting(selection.path, secondaryColor: secondaryColor)
        floating = nil
    }

    var canApplyEffect: Bool { selection.isEmpty || floating != nil || canErase }
    var canFilterCanvas: Bool { selection.isEmpty || canErase }

    mutating func blur(strength: Int) throws {
        guard strength > 0 else { return }
        try filterCanvas { try $0.blurred(radius: Blur.radius(for: strength), in: $1) }
    }

    mutating func pixelate(size: Int) throws {
        guard size > 1 else { return }
        try filterCanvas { try $0.pixelated(size: size, in: $1) }
    }

    private mutating func filterCanvas(_ filter: (Raster, CGRect) throws -> Raster) throws {
        guard canFilterCanvas else { return }
        if selection.isEmpty {
            raster = try filter(raster, raster.bounds)
        } else if var pixels = floating {
            // Sample the surroundings but keep the floating pixels' own alpha,
            // so the background isn't composited into them a second time.
            let source = try raster.merging(pixels, blendMode: .copy)
            let result = try filter(source, cropBounds)
            pixels.replaceVisiblePixels(with: result, in: cropBounds, selection: selection)
            floating = pixels
        } else {
            let result = try filter(raster, cropBounds)
            raster = try raster.replacing(selection, with: result, in: cropBounds)
        }
    }

    mutating func grayscale() throws {
        if floating != nil {
            try floating?.grayscale()
        } else {
            raster = try raster.grayscale(within: selection)
        }
    }

    mutating func transform(_ operation: ImageTransform) throws {
        try commitPixels()
        raster = try raster.transformed(by: operation)
        selection = Selection()
    }

    mutating func crop() throws {
        let bounds = cropBounds
        guard !bounds.isEmpty else { return }
        try commitPixels()
        raster = try raster.cropped(to: bounds)
        selection = Selection()
    }

    mutating func resizeCanvas(to size: CGSize, anchor: CanvasAnchor, secondaryColor: CGColor = .white) throws {
        try commitPixels()
        raster = try raster.resizedCanvas(to: size, anchor: anchor, secondaryColor: secondaryColor)
        selection = Selection()
    }

    mutating func resize(to size: CGSize, method: ResizeMethod) throws {
        try commitPixels()
        raster = try raster.resized(to: size, method: method)
        selection = Selection()
    }
}

struct EditHistory {
    private enum Snapshot {
        case full(CanvasState)
        case selection(Selection)
        case region(CGRect, CGImage, Selection, UUID)

        static func capture(_ state: CanvasState, in bounds: CGRect?) -> Snapshot {
            if let bounds {
                let rect = bounds.integral.intersection(state.raster.bounds)
                if !rect.isEmpty, rect != state.raster.bounds,
                   let pixels = try? state.raster.snapshot(in: rect) {
                    return .region(rect, pixels, state.selection, state.revision)
                }
            }
            return .full(state)
        }

        func restoring(_ state: CanvasState) throws -> CanvasState {
            switch self {
            case .full(let saved): return saved
            case .selection(let selection):
                var restored = state
                restored.selection = selection
                return restored
            case let .region(rect, pixels, selection, revision):
                let raster = try state.raster.restoring(pixels, in: rect)
                return CanvasState(raster: raster, selection: selection, revision: revision)
            }
        }
    }

    private struct Entry {
        let name: String
        let snapshot: Snapshot

        // Capture the opposite direction only when traversing history.
        func inverse(from state: CanvasState) -> Entry {
            let inverse: Snapshot
            switch snapshot {
            case .full: inverse = .full(state)
            case .selection: inverse = .selection(state.selection)
            case .region(let rect, _, _, _): inverse = .capture(state, in: rect)
            }
            return Entry(name: name, snapshot: inverse)
        }
    }

    private(set) var current: CanvasState
    private var past: [Entry] = []
    private var future: [Entry] = []
    private var lastNudge: (pixels: Bool, time: TimeInterval)?

    var savedRevision: UUID?
    var isModified: Bool { current.revision != savedRevision }

    init(_ raster: Raster, saved: Bool = true) {
        current = CanvasState(raster: raster)
        if saved { savedRevision = current.revision }
    }

    var undoName: String? { past.last?.name }
    var redoName: String? { future.last?.name }

    mutating func endNudging() { lastNudge = nil }

    mutating func nudge(by delta: CGPoint, pixels: Bool, secondaryColor: CGColor, at time: TimeInterval) throws {
        guard !current.selection.isEmpty else { return }
        var next = current
        if pixels {
            try next.liftPixels(secondaryColor: secondaryColor)
            next.floating?.offset.x += delta.x
            next.floating?.offset.y += delta.y
        } else {
            try next.commitPixels()
        }
        next.selection = next.selection.moved(by: delta)

        if let lastNudge, lastNudge.pixels == pixels, time - lastNudge.time < 1, let previous = past.last {
            // Keep the state from before the first keypress, including any floating pixels.
            current = try previous.snapshot.restoring(current)
            past.removeLast()
            if current.selection.bounds == next.selection.bounds {
                endNudging()
                return
            }
        }
        record(pixels ? "Move Selected Pixels" : "Move Selection", next, changesImage: pixels)
        lastNudge = (pixels, time)
    }

    mutating func record(_ name: String, _ next: CanvasState, changesImage: Bool = true, affectedBounds: CGRect? = nil) {
        endNudging()
        let revision = changesImage ? UUID() : current.revision
        let snapshot: Snapshot
        if current.floating != nil || next.floating != nil {
            snapshot = .full(current)
        } else if !changesImage && current.raster.image === next.raster.image {
            // Don't pin a full bitmap between two local edits just to undo a selection.
            snapshot = .selection(current.selection)
        } else {
            snapshot = .capture(current, in: affectedBounds)
        }
        past.append(Entry(name: name, snapshot: snapshot))
        current = next
        current.revision = revision
        future.removeAll()
    }

    mutating func undo() throws {
        endNudging()
        guard let entry = past.last else { return }
        let restored = try entry.snapshot.restoring(current)
        future.append(entry.inverse(from: current))
        past.removeLast()
        current = restored
    }

    mutating func redo() throws {
        endNudging()
        guard let entry = future.last else { return }
        let restored = try entry.snapshot.restoring(current)
        past.append(entry.inverse(from: current))
        future.removeLast()
        current = restored
    }
}
