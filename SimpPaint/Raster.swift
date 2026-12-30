import Accelerate
import AppKit
import ColorSync
import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO

enum Preset: String, CaseIterable {
    case sRGB, displayP3 = "Display P3", adobeRGB = "Adobe RGB"

    var space: CGColorSpace {
        switch self {
        case .sRGB: CGColorSpace(name: CGColorSpace.sRGB)!
        case .displayP3: CGColorSpace(name: CGColorSpace.displayP3)!
        case .adobeRGB: CGColorSpace(name: CGColorSpace.adobeRGB1998)!
        }
    }
}

enum ImageTransform: String, CaseIterable {
    case rotateRight = "Rotate Right", rotateLeft = "Rotate Left"
    case flipHorizontal = "Flip Horizontal", flipVertical = "Flip Vertical"

    // Bitmap contexts draw with the positive y axis pointing up.
    var matrix: CGAffineTransform {
        switch self {
        case .rotateRight: CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 0)
        case .rotateLeft: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 0, ty: 0)
        case .flipHorizontal: CGAffineTransform(scaleX: -1, y: 1)
        case .flipVertical: CGAffineTransform(scaleX: 1, y: -1)
        }
    }
}

enum BitDepth: String, CaseIterable {
    case rgb = "24bpp", rgba = "32bpp"

    var label: String { self == .rgb ? "24bpp (RGB)" : "32bpp (RGBA)" }
}

struct DPI: Equatable {
    let x: CGFloat
    let y: CGFloat

    init(x: CGFloat = 72, y: CGFloat = 72) {
        self.x = x.isFinite && x > 0 ? x : 72
        self.y = y.isFinite && y > 0 ? y : 72
    }

    var swapped: DPI { DPI(x: y, y: x) }

    var properties: [CFString: Any] {
        [kCGImagePropertyDPIWidth: x, kCGImagePropertyDPIHeight: y]
    }
}

struct Raster {
    let image: CGImage
    let hasAlpha: Bool
    let dpi: DPI
    var bitDepth: BitDepth { hasAlpha ? .rgba : .rgb }
    var bounds: CGRect { CGRect(x: 0, y: 0, width: image.width, height: image.height) }

    func matches(_ preset: Preset) -> Bool {
        CFEqual(image.colorSpace!, preset.space)
    }

    var profileName: String {
        let space = image.colorSpace!
        if let preset = Preset.allCases.first(where: matches) {
            return preset.rawValue
        }
        if let data = space.copyICCData(), let profile = ColorSyncProfileCreate(data, nil)?.takeRetainedValue(),
           let name = ColorSyncProfileCopyDescriptionString(profile)?.takeRetainedValue(), CFStringGetLength(name) > 0 {
            return name as String
        }
        return "Custom"
    }

    init(size: CGSize, depth: BitDepth, preset: Preset, background: NewImageSettings.Background) throws {
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: preset.space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CocoaError(.featureUnsupported)
        }
        let bounds = CGRect(origin: .zero, size: size)
        if background == .transparent && depth == .rgba {
            context.clear(bounds)
        } else {
            let value: CGFloat = background == .black ? 0 : 1
            context.setFillColor(red: value, green: value, blue: value, alpha: 1)
            context.fill(bounds)
        }
        guard let image = context.makeImage() else { throw CocoaError(.featureUnsupported) }
        self.init(image: image, hasAlpha: depth == .rgba, dpi: DPI())
    }

    static func checkImportSize(width: Int, height: Int) throws {
        if CGSize(width: width, height: height).exceedsCanvasMemoryLimit {
            throw CocoaError(.fileReadTooLarge, userInfo: [
                NSLocalizedDescriptionKey: "This image is too large to open with the available memory."
            ])
        }
    }

    init(_ source: CGImage, orientation: Int32 = 1, dpi: DPI = DPI()) throws {
        // Check the actual dimensions too, including images supplied directly by AppKit.
        try Self.checkImportSize(width: source.width, height: source.height)
        // EXIF orientations 5–8 exchange the horizontal and vertical axes.
        self.dpi = (5...8).contains(orientation) ? dpi.swapped : dpi
        hasAlpha = ![.none, .noneSkipFirst, .noneSkipLast].contains(source.alphaInfo)
        let rgb = source.colorSpace?.baseColorSpace ?? source.colorSpace
        let space: CGColorSpace
        if let rgb, rgb.model == .rgb, rgb.supportsOutput {
            space = rgb
        } else {
            space = Preset.sRGB.space
        }
        if orientation == 1 {
            image = try Self.render(source, in: space)
        } else {
            let oriented = CIImage(cgImage: source).oriented(forExifOrientation: orientation)
            guard let result = CIContext().createCGImage(oriented, from: oriented.extent,
                                                        format: .RGBA8, colorSpace: space) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            image = result
        }
    }

    init(contentsOf url: URL) throws {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try self.init(source: source)
    }

    init(source: CGImageSource) throws {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        if let width = properties?[kCGImagePropertyPixelWidth] as? Int,
           let height = properties?[kCGImagePropertyPixelHeight] as? Int {
            try Self.checkImportSize(width: width, height: height)
        }
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let dpi = DPI(x: properties?[kCGImagePropertyDPIWidth] as? CGFloat ?? 72,
                      y: properties?[kCGImagePropertyDPIHeight] as? CGFloat ?? 72)
        try self.init(image, orientation: properties?[kCGImagePropertyOrientation] as? Int32 ?? 1, dpi: dpi)
    }

    fileprivate init(image: CGImage, hasAlpha: Bool, dpi: DPI) {
        self.dpi = dpi
        self.image = image
        self.hasAlpha = hasAlpha
    }

    // Editing coordinates start at the top left, including when rendering offscreen.
    private static func render(_ image: CGImage, in space: CGColorSpace,
                               transform: CGAffineTransform = .identity, opaque: Bool = false,
                               edit: (CGContext) -> Void = { _ in }) throws -> CGImage {
        let source = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let outputBounds = source.applying(transform)
        guard let context = CGContext(data: nil, width: Int(outputBounds.width), height: Int(outputBounds.height),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: (opaque ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue) else {
            throw CocoaError(.featureUnsupported)
        }
        context.saveGState()
        context.translateBy(x: -outputBounds.minX, y: -outputBounds.minY)
        context.concatenate(transform)
        context.draw(image, in: source)
        context.restoreGState()
        context.translateBy(x: 0, y: outputBounds.height)
        context.scaleBy(x: 1, y: -1)
        edit(context)
        guard let output = context.makeImage() else { throw CocoaError(.featureUnsupported) }
        return output
    }

    func imageForSaving(floating: FloatingPixels?, flatten: Bool) throws -> CGImage {
        if flatten && hasAlpha {
            return try converted(to: .rgb, floating: floating).image
        }
        if hasAlpha && floating == nil { return image }
        // The editor stores even 24bpp images in RGBA. Omit alpha from opaque files.
        return try Self.render(image, in: image.colorSpace!, opaque: !hasAlpha) { context in
            floating?.draw(in: context, canvas: bounds)
        }
    }

    func converted(to depth: BitDepth, floating: FloatingPixels?, secondaryColor: CGColor = .white) throws -> Raster {
        if depth == .rgba {
            // RGB rasters already have fully opaque alpha bytes.
            return Raster(image: image, hasAlpha: true, dpi: dpi)
        }
        let result = try Self.render(image, in: image.colorSpace!) { context in
            floating?.draw(in: context, canvas: bounds)
            context.setBlendMode(.destinationOver)
            context.setFillColor(secondaryColor)
            context.fill(bounds)
        }
        return Raster(image: result, hasAlpha: false, dpi: dpi)
    }

    func converted(to preset: Preset) throws -> Raster {
        try converted(to: preset.space)
    }

    func converted(to space: CGColorSpace) throws -> Raster {
        if CFEqual(image.colorSpace!, space) { return self }
        return try Raster(image: Self.render(image, in: space), hasAlpha: hasAlpha, dpi: dpi)
    }

    func transformed(by operation: ImageTransform) throws -> Raster {
        let result = try Self.render(image, in: image.colorSpace!, transform: operation.matrix)
        let rotated = operation == .rotateLeft || operation == .rotateRight
        return Raster(image: result, hasAlpha: hasAlpha, dpi: rotated ? dpi.swapped : dpi)
    }

    func cropped(to rect: CGRect) throws -> Raster {
        guard let result = image.cropping(to: rect) else { throw CocoaError(.featureUnsupported) }
        return Raster(image: result, hasAlpha: hasAlpha, dpi: dpi)
    }

    func snapshot(in rect: CGRect) throws -> CGImage {
        // A cropped CGImage alone would keep the entire source bitmap alive.
        try Self.render(cropped(to: rect).image, in: image.colorSpace!)
    }

    func restoring(_ pixels: CGImage, in rect: CGRect) throws -> Raster {
        let result = try Self.render(image, in: image.colorSpace!) { context in
            context.setBlendMode(.copy)
            context.drawTopDown(pixels, in: rect)
        }
        return Raster(image: result, hasAlpha: hasAlpha, dpi: dpi)
    }

    private static let filterContext = CIContext(options: [
        .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
    ])

    // Filter the full source so pixels outside the selection contribute. Only render
    // the requested region, converting its top-left coordinates to Core Image's.
    func blurred(radius: Double, in rect: CGRect) throws -> Raster {
        let filter = CIFilter.gaussianBlur()
        filter.inputImage = CIImage(cgImage: image).clampedToExtent()
        filter.radius = Float(radius)
        let region = CGRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height)
        guard let output = filter.outputImage,
              let result = Self.filterContext.createCGImage(output, from: region, format: .RGBA8,
                                                             colorSpace: image.colorSpace!) else {
            throw CocoaError(.featureUnsupported)
        }
        return Raster(image: result, hasAlpha: hasAlpha, dpi: dpi)
    }

    func pixelated(size: Int, in rect: CGRect) throws -> Raster {
        // Align to the canvas grid even when the selection starts partway into a block.
        let x = Int(rect.minX) / size * size
        let y = Int(rect.minY) / size * size
        let columns = (Int(rect.maxX) - x + size - 1) / size
        let rows = (Int(rect.maxY) - y + size - 1) / size
        let width = min(columns * size, image.width - x)
        let height = min(rows * size, image.height - y)
        let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
        let format = CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let grid = CGContext(data: nil, width: columns, height: rows, bitsPerComponent: 32,
                                   bytesPerRow: columns * 16, space: linear, bitmapInfo: format),
              let output = CGContext(data: nil, width: Int(rect.width), height: Int(rect.height),
                                     bitsPerComponent: 8, bytesPerRow: 0, space: image.colorSpace!,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CocoaError(.featureUnsupported)
        }

        // Average premultiplied linear RGBA in strips to bound the temporary storage.
        let stripHeight = min(height, max(1, 256 / size) * size)
        let input = CIImage(cgImage: image)
        let averages = grid.data!.assumingMemoryBound(to: Float.self)
        let strip = UnsafeMutablePointer<Float>.allocate(capacity: width * stripHeight * 4)
        defer { strip.deallocate() }
        for top in stride(from: 0, to: height, by: stripHeight) {
            try Task.checkCancellation()
            let count = min(stripHeight, height - top)
            let region = CGRect(x: x, y: image.height - y - top - count, width: width, height: count)
            Self.filterContext.render(input, toBitmap: strip, rowBytes: width * 16, bounds: region,
                                      format: .RGBAf, colorSpace: linear)
            for row in stride(from: 0, to: count, by: size) {
                let h = min(size, count - row)
                let first = strip + row * width * 4
                let destination = averages + (top + row) / size * columns * 4
                // Sum rows in place, then accumulate each channel across all blocks at once.
                for line in 1..<h {
                    vDSP_vadd(first, 1, first + line * width * 4, 1, first, 1, vDSP_Length(width * 4))
                }
                vDSP_vclr(destination, 1, vDSP_Length(columns * 4))
                for offset in 0..<min(size, width) {
                    let blocks = (width - offset + size - 1) / size
                    for channel in 0..<4 {
                        let target = destination + channel
                        vDSP_vadd(first + offset * 4 + channel, size * 4, target, 4, target, 4, vDSP_Length(blocks))
                    }
                }
                var area = Float(size * h)
                let full = width / size
                if full > 0 {
                    vDSP_vsdiv(destination, 1, &area, destination, 1, vDSP_Length(full * 4))
                }
                if width % size != 0 {
                    let last = destination + full * 4
                    area = Float((width % size) * h)
                    vDSP_vsdiv(last, 1, &area, last, 1, 4)
                }
            }
        }

        guard let blocks = grid.makeImage() else { throw CocoaError(.featureUnsupported) }
        output.interpolationQuality = .none
        output.draw(blocks, in: CGRect(x: x - Int(rect.minX), y: Int(rect.maxY) - y - rows * size,
                                       width: columns * size, height: rows * size))
        guard let result = output.makeImage() else { throw CocoaError(.featureUnsupported) }
        return Raster(image: result, hasAlpha: hasAlpha, dpi: dpi)
    }

    func replacing(_ selection: Selection, with pixels: Raster, in rect: CGRect) throws -> Raster {
        let result = try Self.render(image, in: image.colorSpace!) { context in
            context.addPath(selection.path)
            context.clip()
            context.setBlendMode(.copy)
            context.drawTopDown(pixels.image, in: rect)
        }
        return Raster(image: result, hasAlpha: hasAlpha, dpi: dpi)
    }

    func grayscale(within selection: Selection = Selection()) throws -> Raster {
        if !selection.isEmpty {
            let rect = selection.bounds.intersection(bounds)
            guard !rect.isEmpty else { return self }
            let gray = try cropped(to: rect).grayscale()
            return try replacing(selection, with: gray, in: rect)
        }

        // Relative luminance in linear sRGB, with alpha passed through unchanged.
        let weights = CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0)
        let filter = CIFilter.colorMatrix()
        filter.inputImage = CIImage(cgImage: image)
        filter.rVector = weights
        filter.gVector = weights
        filter.bVector = weights
        guard let output = filter.outputImage,
              let result = Self.filterContext.createCGImage(output, from: bounds, format: .RGBA8,
                                                             colorSpace: image.colorSpace!) else {
            throw CocoaError(.featureUnsupported)
        }
        return Raster(image: result, hasAlpha: hasAlpha, dpi: dpi)
    }

    func resizedCanvas(to size: CGSize, anchor: CanvasAnchor, secondaryColor: CGColor = .white) throws -> Raster {
        let origin = anchor.origin(from: bounds.size, to: size)
        return try drawing(on: size, in: CGRect(origin: origin, size: bounds.size), dpi: dpi, secondaryColor: secondaryColor)
    }

    private func drawing(on size: CGSize, in rect: CGRect, dpi: DPI, secondaryColor: CGColor = .white) throws -> Raster {
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: image.colorSpace!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CocoaError(.featureUnsupported)
        }
        let canvas = CGRect(origin: .zero, size: size)
        if !hasAlpha && !rect.contains(canvas) {
            context.setFillColor(secondaryColor)
            context.fill(canvas)
        }
        context.interpolationQuality = .none
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        context.drawTopDown(image, in: rect)
        guard let result = context.makeImage() else { throw CocoaError(.featureUnsupported) }
        return Raster(image: result, hasAlpha: hasAlpha, dpi: dpi)
    }

    func resized(to size: CGSize, method: ResizeMethod) throws -> Raster {
        let sx = size.width / bounds.width
        let sy = size.height / bounds.height
        let target = CGRect(origin: .zero, size: size)
        let space = image.colorSpace!
        // Extend edge pixels so the filter never samples transparent black outside the image.
        let source = CIImage(cgImage: image).clampedToExtent()
        let output: CIImage?
        switch method {
        case .bicubic:
            let filter = CIFilter.bicubicScaleTransform()
            filter.inputImage = source
            filter.scale = Float(sy)
            filter.aspectRatio = Float(sx / sy)
            output = filter.outputImage
        case .lanczos:
            let filter = CIFilter.lanczosScaleTransform()
            filter.inputImage = source
            filter.scale = Float(sy)
            filter.aspectRatio = Float(sx / sy)
            output = filter.outputImage
        case .bilinear:
            output = source.samplingLinear().transformed(by: CGAffineTransform(scaleX: sx, y: sy))
        case .nearest:
            // Copy samples without a round trip through the linear working space.
            return try drawing(on: size, in: target, dpi: DPI())
        }
        guard let output, let result = Self.filterContext.createCGImage(output, from: target,
                                                                       format: .RGBA8, colorSpace: space) else {
            throw CocoaError(.featureUnsupported)
        }
        return Raster(image: result, hasAlpha: hasAlpha, dpi: DPI())
    }

    func cutting(_ path: CGPath, secondaryColor: CGColor = .white) throws -> Raster {
        let result = try Self.render(image, in: image.colorSpace!) { context in
            context.addPath(path)
            context.clip()
            if hasAlpha {
                context.clear(bounds)
            } else {
                context.setFillColor(secondaryColor)
                context.fill(bounds)
            }
        }
        return Raster(image: result, hasAlpha: hasAlpha, dpi: dpi)
    }

    func merging(_ pixels: FloatingPixels, within region: CGPath? = nil, blendMode: CGBlendMode = .normal) throws -> Raster {
        let result = try Self.render(image, in: image.colorSpace!) { context in
            context.setBlendMode(blendMode)
            if let region {
                context.addPath(region)
                context.clip()
            }
            pixels.draw(in: context, canvas: bounds)
        }
        return Raster(image: result, hasAlpha: hasAlpha, dpi: dpi)
    }
}

extension CGContext {
    func drawTopDown(_ image: CGImage, in rect: CGRect) {
        saveGState()
        translateBy(x: rect.minX, y: rect.maxY)
        scaleBy(x: 1, y: -1)
        draw(image, in: CGRect(origin: .zero, size: rect.size))
        restoreGState()
    }
}

struct FloatingPixels {
    // Additions can come from different canvas snapshots. Keep their disjoint masks
    // instead of allocating a bitmap spanning potentially distant selections.
    private struct Piece {
        let raster: Raster
        let mask: Selection
        let origin: CGPoint
    }

    private var pieces: [Piece]
    var offset: CGPoint

    init(original: Raster, source: CGPath, offset: CGPoint = .zero) {
        pieces = [Piece(raster: original, mask: Selection(path: source), origin: .zero)]
        self.offset = offset
    }

    mutating func grayscale() throws {
        pieces = try pieces.compactMap { piece in
            let source = CGRect(origin: piece.origin, size: piece.raster.bounds.size)
            let rect = source.intersection(piece.mask.bounds)
            guard !rect.isEmpty else { return nil }
            let crop = CGRect(x: rect.minX - source.minX, y: rect.minY - source.minY,
                              width: rect.width, height: rect.height)
            let gray = try piece.raster.cropped(to: crop).grayscale()
            return Piece(raster: gray, mask: piece.mask, origin: rect.origin)
        }
    }

    mutating func replaceVisiblePixels(with raster: Raster, in rect: CGRect, selection: Selection) {
        let area = CGPath(rect: rect, transform: nil)
        let outside = Selection.pixelAligned(selection.path.subtracting(area))
        let visible = Selection.pixelAligned(selection.path.intersection(area))
        let shift = CGPoint(x: -offset.x, y: -offset.y)
        keep(outside.moved(by: shift))
        pieces.append(Piece(raster: raster, mask: visible.moved(by: shift),
                            origin: CGPoint(x: rect.minX - offset.x, y: rect.minY - offset.y)))
    }

    mutating func reshape(to selection: Selection, adding added: Selection, from raster: Raster) {
        let shift = CGPoint(x: -offset.x, y: -offset.y)
        keep(selection.moved(by: shift))
        if !added.isEmpty {
            pieces.append(Piece(raster: raster, mask: added.moved(by: shift), origin: shift))
        }
    }

    private mutating func keep(_ mask: Selection) {
        pieces = pieces.compactMap { piece in
            let kept = Selection.pixelAligned(piece.mask.path.intersection(mask.path))
            guard !kept.isEmpty else { return nil }
            return Piece(raster: piece.raster, mask: kept, origin: piece.origin)
        }
    }

    func draw(in context: CGContext, canvas: CGRect) {
        context.saveGState()
        context.clip(to: canvas)
        context.translateBy(x: offset.x, y: offset.y)
        for piece in pieces {
            context.saveGState()
            context.addPath(piece.mask.path)
            context.clip()
            context.drawTopDown(piece.raster.image, in: CGRect(origin: piece.origin, size: piece.raster.bounds.size))
            context.restoreGState()
        }
        context.restoreGState()
    }
}

enum RoundTip {
    static func center(at point: CGPoint, size: Int) -> CGPoint {
        let rect = footprint(at: point, size: size)
        return CGPoint(x: rect.midX, y: rect.midY)
    }

    static func footprint(at point: CGPoint, size: Int) -> CGRect {
        let radius = CGFloat(size) / 2
        return CGRect(x: floor(point.x - radius + 0.5), y: floor(point.y - radius + 0.5),
                      width: CGFloat(size), height: CGFloat(size))
    }

    static func insets(size: Int) -> [Int] {
        // Each row covers exactly the pixel centers inside the circle.
        let radius = Double(size) / 2
        return (0..<size).map { row in
            let dy = Double(row) + 0.5 - radius
            return Int((radius - sqrt(radius * radius - dy * dy)).rounded())
        }
    }
}

extension CanvasState {
    func floodFill(at point: CGPoint, tolerance: Int, color: CGColor,
                   erase: Bool = false) throws -> (state: CanvasState, bounds: CGRect)? {
        guard raster.bounds.contains(point), selection.isEmpty || selection.contains(point) else { return nil }
        let width = raster.image.width, height = raster.image.height
        guard let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: width * 4, space: raster.image.colorSpace!,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let mask = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                   bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                   bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
            throw CocoaError(.featureUnsupported)
        }
        bitmap.translateBy(x: 0, y: raster.bounds.height)
        bitmap.scaleBy(x: 1, y: -1)
        draw(in: bitmap)
        let pixels = bitmap.data!.assumingMemoryBound(to: UInt32.self)
        let start = Int(point.y) * width + Int(point.x)
        let seed = pixels[start]

        let paint: UInt32
        if erase && raster.hasAlpha {
            paint = 0
        } else {
            // Let Core Graphics encode the paint in the canvas profile, just like Brush.
            bitmap.setFillColor(color)
            bitmap.fill(CGRect(origin: point, size: CGSize(width: 1, height: 1)))
            paint = pixels[start]
            pixels[start] = seed
        }
        if tolerance == 0 && seed == paint { return nil }

        // The selection mask doubles as the visited map, even when the new color matches the seed.
        defer { withExtendedLifetime(mask) {} }
        let available = mask.data!.assumingMemoryBound(to: UInt8.self)
        var clipped = selection
        if selection.isEmpty {
            memset(available, 255, width * height)
        } else {
            clipped = Selection.pixelAligned(selection.path.intersection(CGPath(rect: raster.bounds, transform: nil)))
            mask.translateBy(x: 0, y: raster.bounds.height)
            mask.scaleBy(x: 1, y: -1)
            mask.setShouldAntialias(false)
            mask.setFillColor(gray: 1, alpha: 1)
            mask.addPath(clipped.path)
            mask.fillPath()
        }

        let limit = (tolerance * 255 + 50) / 100
        let red = Int(seed & 255), green = Int(seed >> 8 & 255)
        let blue = Int(seed >> 16 & 255), alpha = Int(seed >> 24)
        func matches(_ index: Int) -> Bool {
            guard available[index] != 0 else { return false }
            let pixel = pixels[index]
            if pixel == seed || limit == 255 { return true }
            if limit == 0 { return false }
            return abs(Int(pixel & 255) - red) <= limit &&
                abs(Int(pixel >> 8 & 255) - green) <= limit &&
                abs(Int(pixel >> 16 & 255) - blue) <= limit &&
                abs(Int(pixel >> 24) - alpha) <= limit
        }

        // Expand each new run horizontally, then search only its two adjacent rows.
        var pending: [Range<Int>] = []
        var changed = false
        var bounds = CGRect.null
        func fillRun(at index: Int) -> Int {
            let row = index - index % width
            var left = index, right = index + 1
            while left > row && matches(left - 1) { left -= 1 }
            while right < row + width && matches(right) { right += 1 }
            if !changed { changed = (left..<right).contains { pixels[$0] != paint } }
            bounds = bounds.union(CGRect(x: left - row, y: row / width, width: right - left, height: 1))
            (pixels + left).update(repeating: paint, count: right - left)
            memset(available + left, 0, right - left)
            pending.append(left..<right)
            return right
        }
        _ = fillRun(at: start)
        while let run = pending.popLast() {
            for offset in [-width, width] {
                var i = run.lowerBound + offset
                let end = run.upperBound + offset
                guard i >= 0, end <= width * height else { continue }
                while i < end {
                    i = matches(i) ? fillRun(at: i) : i + 1
                }
            }
        }
        guard changed else { return nil }
        guard let image = bitmap.makeImage() else { throw CocoaError(.featureUnsupported) }
        let result = Raster(image: image, hasAlpha: raster.hasAlpha, dpi: raster.dpi)
        return (CanvasState(raster: result, selection: clipped), bounds)
    }

    func sampledColor(at point: CGPoint, size: Int) -> CGColor? {
        let tip = RoundTip.footprint(at: point, size: size)
        let region = tip.intersection(raster.bounds)
        guard !region.isEmpty else { return nil }
        let space = raster.image.colorSpace!
        let width = Int(region.width), height = Int(region.height)
        // Composite just the sample area in the canvas profile, including floating pixels.
        guard let sample = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: 0, space: space,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        sample.translateBy(x: -region.minX, y: region.maxY)
        sample.scaleBy(x: 1, y: -1)
        draw(in: sample)
        if size == 1 {
            let pixel = sample.data!.assumingMemoryBound(to: UInt8.self)
            let alpha = CGFloat(pixel[3])
            guard alpha > 0 else { return nil }
            return CGColor(colorSpace: space, components: [CGFloat(pixel[0]) / alpha, CGFloat(pixel[1]) / alpha,
                                                           CGFloat(pixel[2]) / alpha, 1])
        }

        let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
        let format = CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let image = sample.makeImage(),
              let buffer = CGContext(data: nil, width: width, height: height, bitsPerComponent: 32,
                                     bytesPerRow: width * 16, space: linear, bitmapInfo: format) else { return nil }
        buffer.draw(image, in: CGRect(origin: .zero, size: region.size))
        let pixels = buffer.data!.assumingMemoryBound(to: SIMD4<Float>.self)
        let insets = RoundTip.insets(size: size)
        let dx = Int(region.minX - tip.minX), dy = Int(region.minY - tip.minY)
        var sum = SIMD4<Double>.zero
        for y in 0..<height {
            let inset = insets[y + dy]
            let left = max(0, inset - dx), right = min(width, size - inset - dx)
            guard left < right else { continue }
            for x in left..<right {
                sum += SIMD4<Double>(pixels[y * width + x])
            }
        }
        // RGB is already premultiplied, so total alpha is the weight of all contributing pixels.
        guard sum.w > 0 else { return nil }
        let rgb = sum / sum.w
        let color = CGColor(colorSpace: linear, components: [rgb.x, rgb.y, rgb.z, 1])
        return color?.converted(to: space, intent: .defaultIntent, options: nil)
    }
}

enum ShapeStyleOption: String, CaseIterable {
    case outline = "Outline", solid = "Solid", filled = "Filled"
}

enum ShapeMeasurement: Equatable {
    case line(Int)
    case dimensions(CGSize)
}

// Keep one mutable bitmap during the drag. Only the completed stroke enters history.
final class DrawingStroke {
    private(set) var measurement: ShapeMeasurement?

    enum Mode: String {
        case brush = "Brush", erase = "Erase", line = "Line", rectangle = "Rectangle", oval = "Oval"

        var isClosedShape: Bool { self == .rectangle || self == .oval }
    }

    let size: Int
    private let mode: Mode
    private let context: CGContext
    private let original: CanvasState
    private var previewRects: [CGRect] = []
    private let insets: [Int]
    let selection: Selection
    private var previous: CGPoint?
    private var changed = false
    private(set) var affectedBounds = CGRect.null

    init(_ state: CanvasState, size: Int, mode: Mode, color: CGColor) throws {
        self.size = size
        self.mode = mode
        insets = RoundTip.insets(size: size)
        original = state
        let image = state.raster.image
        guard let bitmap = CGContext(data: nil, width: image.width, height: image.height,
                                     bitsPerComponent: 8, bytesPerRow: 0, space: image.colorSpace!,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CocoaError(.featureUnsupported)
        }
        context = bitmap
        bitmap.translateBy(x: 0, y: state.raster.bounds.height)
        bitmap.scaleBy(x: 1, y: -1)
        state.draw(in: bitmap)
        if state.selection.isEmpty {
            selection = state.selection
        } else {
            let canvas = CGPath(rect: state.raster.bounds, transform: nil)
            selection = Selection.pixelAligned(state.selection.path.intersection(canvas))
            bitmap.addPath(state.selection.path)
            bitmap.clip()
        }
        if mode == .erase && original.raster.hasAlpha {
            bitmap.setBlendMode(.clear)
        } else {
            bitmap.setFillColor(color)
        }
    }

    func extend(to point: CGPoint) {
        let end = RoundTip.footprint(at: point, size: size).origin
        guard end != previous else { return }
        let start = previous ?? end
        previous = end
        let clip = context.boundingBoxOfClipPath
        guard !clip.isEmpty else { return }
        let top = max(Int(clip.minY), Int(min(start.y, end.y)))
        let bottom = min(Int(clip.maxY), Int(max(start.y, end.y)) + size)
        guard top < bottom else { return }

        // Interpolate at one-pixel intervals and merge overlapping stamps into one span per row.
        var left = Array(repeating: Int(clip.maxX), count: bottom - top)
        var right = Array(repeating: Int(clip.minX), count: bottom - top)
        let dx = end.x - start.x, dy = end.y - start.y
        let steps = Int(max(abs(dx), abs(dy)))
        for step in 0...steps {
            let t = CGFloat(step) / CGFloat(max(1, steps))
            let x = Int((start.x + t * dx).rounded())
            let y = Int((start.y + t * dy).rounded())
            guard y < bottom, y + size > top else { continue }
            for row in max(top, y)..<min(bottom, y + size) {
                let inset = insets[row - y]
                left[row - top] = min(left[row - top], x + inset)
                right[row - top] = max(right[row - top], x + size - inset)
            }
        }

        for i in left.indices {
            let x = max(left[i], Int(clip.minX))
            let width = min(right[i], Int(clip.maxX)) - x
            guard width > 0 else { continue }
            fill(CGRect(x: x, y: top + i, width: width, height: 1))
        }
    }

    func updateLine(from start: CGPoint, to end: CGPoint, constrained: Bool) {
        let (rows, length) = PixelLine.rasterize(from: start, to: end, size: size, constrained: constrained,
                                                 within: context.boundingBoxOfClipPath)
        measurement = length == 0 ? nil : .line(length)
        guard beginPreview(rows) else { return }
        for row in rows { fill(row) }
    }

    func updateShape(from start: CGPoint, to end: CGPoint, constrained: Bool,
                     style: ShapeStyleOption, interior: CGColor) {
        guard start != end else {
            measurement = nil
            _ = beginPreview([])
            return
        }
        let rect = CGRect(fromPixel: start, through: end, square: constrained)
        measurement = .dimensions(rect.size)
        if mode == .oval {
            drawOval(in: rect, style: style, interior: interior)
            return
        }
        let width = CGFloat(size)
        guard style != .solid, min(rect.width, rect.height) > 2 * width else {
            if beginPreview([rect]) { fillArea(rect) }
            return
        }

        let inside = rect.insetBy(dx: width, dy: width)
        let edges = [
            CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: width),
            CGRect(x: rect.minX, y: inside.maxY, width: rect.width, height: width),
            CGRect(x: rect.minX, y: inside.minY, width: width, height: inside.height),
            CGRect(x: inside.maxX, y: inside.minY, width: width, height: inside.height)
        ]
        guard beginPreview(style == .filled ? [rect] : edges) else { return }
        for edge in edges { fillArea(edge) }
        if style == .filled {
            context.saveGState()
            context.setFillColor(interior)
            fillArea(inside)
            context.restoreGState()
        }
    }

    private func drawOval(in rect: CGRect, style: ShapeStyleOption, interior: CGColor) {
        guard beginPreview([rect]) else { return }
        let clip = rect.intersection(context.boundingBoxOfClipPath)
        guard !clip.isEmpty else { return }

        var inside: [CGRect] = []
        for row in Int(clip.minY)..<Int(clip.maxY) {
            let outer = PixelOval.span(in: rect, row: row).intersection(clip)
            guard !outer.isEmpty else { continue }
            let inner = style == .solid ? .null : PixelOval.span(in: rect, row: row, inset: CGFloat(size)).intersection(outer)
            if inner.isEmpty {
                fill(outer)
                continue
            }
            if inner.minX > outer.minX {
                fill(CGRect(x: outer.minX, y: outer.minY, width: inner.minX - outer.minX, height: 1))
            }
            if inner.maxX < outer.maxX {
                fill(CGRect(x: inner.maxX, y: outer.minY, width: outer.maxX - inner.maxX, height: 1))
            }
            if style == .filled { inside.append(inner) }
        }
        if !inside.isEmpty {
            context.saveGState()
            context.setFillColor(interior)
            for row in inside { fill(row) }
            context.restoreGState()
        }
    }

    private func beginPreview(_ rects: [CGRect]) -> Bool {
        guard rects != previewRects else { return false }
        if changed {
            // Restore just the previous preview before drawing from the fixed anchor again.
            context.saveGState()
            context.clip(to: previewRects)
            context.clear(original.raster.bounds)
            original.draw(in: context)
            context.restoreGState()
            changed = false
        }
        previewRects = rects
        affectedBounds = .null
        return true
    }

    private func fillArea(_ rect: CGRect) {
        var area = rect.intersection(context.boundingBoxOfClipPath)
        guard !area.isEmpty else { return }
        // Check one row at a time until a change is found, then fill the rest at once.
        while !changed && area.height > 1 {
            let (row, rest) = area.divided(atDistance: 1, from: .minYEdge)
            fill(row)
            area = rest
        }
        fill(area)
    }

    private func fill(_ row: CGRect) {
        affectedBounds = affectedBounds.union(row)
        if changed {
            context.fill(row)
        } else {
            // Compare only touched pixels until the first real change.
            let pixels = context.data! + Int(row.minY) * context.bytesPerRow + Int(row.minX) * 4
            let count = Int(row.width) * 4
            let before = Data(bytes: pixels, count: count)
            context.fill(row)
            changed = before.withUnsafeBytes { memcmp($0.baseAddress!, pixels, count) != 0 }
        }
    }

    func preview() -> CGImage? { changed ? context.makeImage() : nil }

    func result() throws -> CanvasState? {
        guard changed else { return nil }
        guard let image = context.makeImage() else { throw CocoaError(.featureUnsupported) }
        let raster = Raster(image: image, hasAlpha: original.raster.hasAlpha, dpi: original.raster.dpi)
        return CanvasState(raster: raster, selection: selection)
    }
}
