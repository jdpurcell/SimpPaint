import ColorSync
import ImageIO
import XCTest

final class EditorTests: XCTestCase {
    let image = CGRect(x: 0, y: 0, width: 10, height: 10)

    private func gridPixel(_ color: CGColor, opacity: CGFloat = 1) throws -> [UInt8] {
        let context = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                                              bytesPerRow: 4, space: Preset.sRGB.space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setAlpha(opacity)
        context.setFillColor(color)
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        return Array(UnsafeRawBufferPointer(start: context.data, count: 4))
    }

    func testPixelGrid() throws {
        let dark = try gridPixel(Viewport.gridDarkColor)
        let light = try gridPixel(Viewport.gridLightColor)
        let clear: [UInt8] = [0, 0, 0, 0]
        for backing in [1, 2] {
            let factor = CGFloat(backing)
            let maximum = Viewport.maximumScale
            let side = Int(2 * maximum) * backing
            let context = try XCTUnwrap(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                                  bytesPerRow: 0, space: Preset.sRGB.space,
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.translateBy(x: 0, y: CGFloat(side))
            context.scaleBy(x: factor, y: -factor)
            let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
            func sample(_ x: Int, _ y: Int) -> [UInt8] {
                Array(UnsafeBufferPointer(start: bytes + y * context.bytesPerRow + x * 4, count: 4))
            }

            var view = Viewport()
            view.size = CGSize(width: 2 * maximum, height: 2 * maximum)
            view.backingScale = factor
            view.fit(CGRect(x: 0, y: 0, width: 2, height: 2))
            let center = CGPoint(x: maximum, y: maximum)
            let start = side / 2 - backing / 2
            let line = start..<(start + backing)
            let dash = Int(Viewport.gridDashLength) * backing
            for (scale, alpha) in [(15, 0), (16, 0), (17, 8), (24, 64), (32, 128), (40, 191), (48, 255), (56, 255)] {
                view.setZoom(CGFloat(scale) * factor)
                view.drawPixelGrid(in: context)
                for offset in [0, dash, dash * 2] {
                    XCTAssertEqual(Int(sample(start, start + offset)[3]), alpha, accuracy: 1)
                }
                context.clear(CGRect(origin: .zero, size: view.size))
            }
            view.setZoom(maximum * factor)
            view.drawPixelGrid(in: context)
            for y in 0..<side {
                for x in 0..<side {
                    let onGrid = line.contains(x) || line.contains(y)
                    let cellX = (x + backing - 1) / dash
                    let cellY = (y + backing - 1) / dash
                    let expected = onGrid ? ((cellX + cellY).isMultiple(of: 2) ? dark : light) : clear
                    guard sample(x, y) == expected else {
                        return XCTFail("At \(backing)x (\(x), \(y)) expected \(expected), got \(sample(x, y))")
                    }
                }
            }

            context.clear(CGRect(origin: .zero, size: view.size))
            view.pan(x: 3.1, y: 0)
            view.drawPixelGrid(in: context)
            XCTAssertEqual(sample(start + 3 * backing, start), dark)
            XCTAssertEqual(sample(start + 3 * backing, start + dash), light)

            context.clear(CGRect(origin: .zero, size: view.size))
            view.fit(CGRect(x: 0, y: 0, width: 1, height: 1))
            view.magnify(32 * factor, at: center)
            view.drawPixelGrid(in: context)
            XCTAssertEqual(sample(0, 0), clear)
        }
    }

    func testRetinaGridAtFractionalZoom() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 512, height: 512, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: Preset.sRGB.space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.translateBy(x: 0, y: 512)
        context.scaleBy(x: 2, y: -2)
        var view = Viewport()
        view.size = CGSize(width: 256, height: 256)
        view.backingScale = 2
        view.fit(CGRect(x: 0, y: 0, width: 4, height: 4))
        view.magnify(49.41445, at: CGPoint(x: 128, y: 128))
        view.drawPixelGrid(in: context)

        let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        func sample(_ x: Int, _ y: Int) -> [UInt8] {
            Array(UnsafeBufferPointer(start: bytes + y * context.bytesPerRow + x * 4, count: 4))
        }
        let opacity = (view.scale - Viewport.gridMinimumScale) / (Viewport.gridFullScale - Viewport.gridMinimumScale)
        let colors = try [gridPixel(Viewport.gridDarkColor, opacity: opacity),
                          gridPixel(Viewport.gridLightColor, opacity: opacity)]
        // Check both backing pixels of each line, including the intersections.
        for start in [206, 255, 304] {
            for i in 159...352 {
                let vertical = sample(start, i)
                let horizontal = sample(i, start)
                guard colors.contains(vertical), vertical == sample(start + 1, i),
                      colors.contains(horizontal), horizontal == sample(i, start + 1) else {
                    return XCTFail("Blurred or split dash on line \(start) at \(i)")
                }
            }
        }
    }

    func testSelectionSnapshotsMutablePath() {
        let path = CGMutablePath()
        path.addRect(image)
        let selection = Selection(path: path)
        path.addRect(CGRect(x: 20, y: 20, width: 2, height: 2))
        XCTAssertEqual(selection.bounds, image)
    }

    func testInclusivePixelSelection() {
        var view = Viewport()
        view.size = CGSize(width: 80, height: 80)
        view.fit(image)
        view.magnify(8, at: CGPoint(x: 40, y: 40))
        let start = view.pixel(CGPoint(x: 6, y: 6))
        let end = view.pixel(CGPoint(x: 9, y: 9))
        for (a, b) in [(start, end), (end, start)] {
            let selection = Selection().selecting(from: a, to: b, within: image, operation: .replace)
            XCTAssertEqual(selection.bounds, CGRect(x: 0, y: 0, width: 2, height: 2))
        }
        XCTAssertEqual(view.pixel(CGPoint(x: -0.1, y: 0)).x, -1)
    }

    func testBoundsIncludeDisconnectedPixels() {
        let a = CGPoint(x: 2, y: 6)
        let b = CGPoint(x: 8, y: 1)
        let first = Selection().selecting(from: a, to: a, within: image, operation: .replace)
        let both = first.selecting(from: b, to: b, within: image, operation: .add)
        XCTAssertEqual(both.bounds, CGRect(x: 2, y: 1, width: 7, height: 6))
        XCTAssertEqual(both.selecting(from: a, to: a, within: image, operation: .subtract).bounds,
                       CGRect(x: 8, y: 1, width: 1, height: 1))
    }

    func testHoleAndRectangularRecovery() {
        let full = Selection(path: CGPath(rect: image, transform: nil))
        let p = CGPoint(x: 3, y: 4)
        let hole = full.selecting(from: p, to: p, within: image, operation: .subtract)
        XCTAssertFalse(hole.contains(p))
        XCTAssertTrue(hole.contains(.zero))
        XCTAssertNil(hole.edge(at: .zero, scale: 1))
        let restored = hole.selecting(from: p, to: p, within: image, operation: .add)
        XCTAssertNotNil(restored.edge(at: .zero, scale: 1))
        XCTAssertTrue(restored.selecting(from: .zero, to: CGPoint(x: 9, y: 9), within: image, operation: .subtract).isEmpty)
    }

    func testMovementAndResizeBeyondImage() {
        let rect = CGRect(x: 2, y: 3, width: 5, height: 4)
        let selection = Selection(path: CGPath(rect: rect, transform: nil))
        let delta = CGPoint(x: 50, y: -80)
        XCTAssertEqual(selection.moved(by: delta).bounds.origin, CGPoint(x: 52, y: -77))
        XCTAssertEqual(Edge(x: -1, y: -1).resized(rect, to: CGPoint(x: 52, y: -77), within: image).bounds,
                       CGRect(x: 6, y: 0, width: 1, height: 7))
        let outside = CGRect(x: -3, y: -1, width: 15, height: 14)
        XCTAssertEqual(Edge(x: -1, y: -1).resized(outside, to: CGPoint(x: -8, y: -9), within: image).bounds, outside)
        XCTAssertEqual(Edge(x: 1, y: 1).resized(outside, to: CGPoint(x: 21, y: 20), within: image).bounds, outside)
        XCTAssertEqual(Edge(x: -1, y: -1).resized(outside, to: .zero, within: image).bounds,
                       CGRect(x: 0, y: 0, width: 12, height: 13))
    }

    func testResizeSnapsToNearestBoundary() {
        let rect = CGRect(x: 2, y: 3, width: 5, height: 4)
        let point = CGPoint(x: 5.49, y: 5.51)
        XCTAssertEqual(Edge(x: 1, y: 1).resized(rect, to: point, within: image).bounds,
                       CGRect(x: 2, y: 3, width: 3, height: 3))
        XCTAssertEqual(Edge(x: 0, y: -1).resized(rect, to: point, within: image).bounds,
                       CGRect(x: 2, y: 6, width: 5, height: 1))
    }

    func testToolScroll() {
        var scroll = ToolScroll()
        func adjust(_ delta: CGFloat, precise: Bool = true, inverted: Bool = false, momentum: Bool = false) -> Int {
            scroll.adjust(5, in: 1...10, delta: delta, precise: precise, inverted: inverted, momentum: momentum)
        }
        XCTAssertEqual(adjust(-3, precise: false), 4)
        XCTAssertEqual(adjust(-3, precise: false, inverted: true), 6)
        XCTAssertEqual(adjust(7), 5)
        XCTAssertEqual(adjust(6), 6)
        XCTAssertEqual(adjust(7), 6)
        XCTAssertEqual(adjust(20, inverted: true), 3)
        XCTAssertEqual(adjust(-30, momentum: true), 5)
        XCTAssertEqual(adjust(-100), 1)
        XCTAssertEqual(adjust(100), 10)
    }

    func testZoomMomentumStopsUntilNextScroll() {
        var mode = ScrollMode.pan
        mode.update(command: true, momentum: false)
        mode.update(command: true, momentum: true)
        XCTAssertEqual(mode, .zoom)
        mode.update(command: false, momentum: true)
        XCTAssertEqual(mode, .ignoreMomentum)
        mode.update(command: true, momentum: true)
        XCTAssertEqual(mode, .ignoreMomentum)
        mode.update(command: false, momentum: false)
        XCTAssertEqual(mode, .pan)
        mode.update(command: true, momentum: true)
        XCTAssertEqual(mode, .pan)
    }

    func testZoomLimitsByDisplayScale() {
        var view = Viewport()
        view.size = CGSize(width: 800, height: 600)
        view.fit(image)
        let center = CGPoint(x: 400, y: 300)
        view.magnify(200, at: center)
        XCTAssertEqual(view.zoom, 64)
        view.backingScale = 2
        view.magnify(200, at: center)
        XCTAssertEqual(view.zoom, 128)
        XCTAssertEqual(view.scale, 64)
        view.backingScale = 1
        XCTAssertEqual(view.zoom, 64)
        view.magnify(0, at: center)
        XCTAssertEqual(view.zoom, 1.0 / 128)
        view.backingScale = 2
        XCTAssertEqual(view.zoom, 1.0 / 64)
        view.magnify(0.5, at: center)
        XCTAssertEqual(view.scale, 1.0 / 128)

        view.fit(CGRect(x: 0, y: 0, width: 204800, height: 1000))
        view.magnify(0.5, at: center)
        XCTAssertEqual(view.scale, 784.0 / 204800)
    }

    func testMouseDragThresholdAndPan() {
        var view = Viewport()
        view.size = CGSize(width: 800, height: 600)
        view.backingScale = 2
        view.fit(CGRect(x: 0, y: 0, width: 400, height: 200))
        let origin = view.origin
        let start = CGPoint(x: 10, y: 10)
        var drag = MouseDrag(from: start)
        func move(_ point: CGPoint) {
            if let delta = drag.advance(to: point) {
                view.pan(x: delta.x, y: delta.y)
            }
        }
        move(CGPoint(x: 11, y: 11))
        XCTAssertFalse(drag.moved)
        XCTAssertEqual(view.origin, origin)
        move(CGPoint(x: 12, y: 10))
        XCTAssertEqual(view.origin, CGPoint(x: origin.x + 2, y: origin.y))
        move(CGPoint(x: 12, y: 9))
        XCTAssertEqual(view.origin, CGPoint(x: origin.x + 2, y: origin.y - 1))
        move(start)
        XCTAssertTrue(drag.moved)
        XCTAssertEqual(view.origin, origin)
    }

    func testZoomPresets() {
        var view = Viewport()
        view.size = CGSize(width: 800, height: 600)
        let center = CGPoint(x: 400, y: 300)
        for backingScale: CGFloat in [1, 2] {
            view.backingScale = backingScale
            view.fit(CGRect(x: 0, y: 0, width: 400, height: 200))
            XCTAssertEqual(view.zoom, 1)
            view.pan(x: 25, y: 10)
            let anchor = view.location(center)
            view.setZoom(2)
            XCTAssertEqual(view.zoom, 2)
            XCTAssertEqual(view.location(center), anchor)
            view.setZoom(1)
            XCTAssertEqual(view.zoom, 1)
            XCTAssertEqual(view.location(center), anchor)
            view.zoomToFit()
            XCTAssertEqual(view.scale, 784.0 / 400)
            XCTAssertEqual(view.origin, CGPoint(x: 8, y: 104))
            view.fit(CGRect(x: 0, y: 0, width: 200, height: 400))
            view.zoomToFit()
            XCTAssertEqual(view.origin, CGPoint(x: 254, y: 8))
        }
    }

    func testFitAnchorAndPanLimits() {
        var view = Viewport()
        view.size = CGSize(width: 800, height: 600)
        view.backingScale = 2
        view.fit(CGRect(x: 0, y: 0, width: 3200, height: 2000))
        XCTAssertEqual(view.zoom, 0.49)
        XCTAssertEqual(view.origin, CGPoint(x: 8, y: 55))
        let anchor = CGPoint(x: 140, y: 200)
        let before = view.location(anchor)
        view.magnify(2, at: anchor)
        XCTAssertEqual(view.location(anchor).x, before.x, accuracy: 1e-9)
        XCTAssertEqual(view.location(anchor).y, before.y, accuracy: 1e-9)
        view.pan(x: 5000, y: 5000)
        XCTAssertEqual(view.origin, CGPoint(x: 400, y: 300))
        view.size = CGSize(width: 500, height: 400)
        XCTAssertEqual(view.origin, CGPoint(x: 250, y: 200))
        view.pan(x: -5000, y: -5000)
        XCTAssertEqual(view.location(CGPoint(x: 250, y: 200)), CGPoint(x: 3200, y: 2000))
    }

    private func numberedRaster() throws -> Raster {
        let context = try XCTUnwrap(CGContext(data: nil, width: 3, height: 2, bitsPerComponent: 8,
                                              bytesPerRow: 12, space: Preset.displayP3.space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let data = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        for index in 0..<6 {
            data[index * 4] = UInt8(index + 1)
            data[index * 4 + 3] = 255
        }
        return try Raster(XCTUnwrap(context.makeImage()))
    }

    private func numbers(_ raster: Raster) throws -> [UInt8] {
        let data = try XCTUnwrap(raster.image.dataProvider?.data)
        let bytes = CFDataGetBytePtr(data)!
        var result: [UInt8] = []
        for y in 0..<raster.image.height {
            for x in 0..<raster.image.width {
                result.append(bytes[y * raster.image.bytesPerRow + x * 4])
            }
        }
        return result
    }

    private func primaries(_ preset: Preset = .sRGB) throws -> Raster {
        let context = try XCTUnwrap(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8,
                                              bytesPerRow: 8, space: preset.space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let bytes: [UInt8] = [255, 0, 0, 255, 0, 255, 0, 255,
                              0, 0, 255, 255, 128, 0, 0, 128]
        bytes.withUnsafeBytes { context.data!.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        return try Raster(XCTUnwrap(context.makeImage()), dpi: DPI(x: 144, y: 144))
    }

    func testFloodFillSeedToleranceAndNoOp() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 6, height: 1, bitsPerComponent: 8,
                                              bytesPerRow: 24, space: Preset.sRGB.space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let bytes: [UInt8] = [0, 0, 0, 255, 13, 0, 0, 255, 14, 0, 0, 255,
                              0, 0, 0, 255, 0, 0, 0, 242, 0, 0, 0, 241]
        bytes.withUnsafeBytes { context.data!.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        let state = CanvasState(raster: try Raster(XCTUnwrap(context.makeImage())))
        XCTAssertNil(try state.floodFill(at: .zero, tolerance: 0, color: .black))
        XCTAssertNil(try state.floodFill(at: CGPoint(x: -1, y: 0), tolerance: 100, color: .white))
        let exact = try XCTUnwrap(state.floodFill(at: .zero, tolerance: 0, color: .white)).state
        XCTAssertEqual(try numbers(exact.raster), [255, 13, 14, 0, 0, 0])
        // 5% rounds to 13. Matching the seed's color must still fill the neighbor.
        let partial = try XCTUnwrap(state.floodFill(at: .zero, tolerance: 5, color: .black)).state
        XCTAssertEqual(try numbers(partial.raster), [0, 0, 14, 0, 0, 0])
        let alphaFill = try XCTUnwrap(state.floodFill(at: CGPoint(x: 3, y: 0), tolerance: 5, color: .white)).state
        XCTAssertEqual(try numbers(alphaFill.raster), [0, 13, 14, 255, 255, 0])
        XCTAssertEqual(try alpha(alphaFill.raster, x: 4, y: 0), 255)
        let all = try XCTUnwrap(state.floodFill(at: .zero, tolerance: 100, color: .white)).state
        XCTAssertEqual(try numbers(all.raster), Array(repeating: 255, count: 6))
        XCTAssertNil(try all.floodFill(at: .zero, tolerance: 100, color: .white))
    }

    func testFloodFillEraseRespectsSelectionToleranceAndBitDepth() throws {
        for depth in [BitDepth.rgba, .rgb] {
            let raster = try Raster(size: CGSize(width: 3, height: 1), depth: depth, preset: .sRGB, background: .white)
            let stroke = try DrawingStroke(CanvasState(raster: raster), size: 1, mode: .brush, color: .black)
            stroke.extend(to: CGPoint(x: 1, y: 0))
            var state = try XCTUnwrap(stroke.result())
            state.selection = Selection(path: CGPath(rect: CGRect(x: 0, y: 0, width: 2, height: 1), transform: nil))
            let exact = try XCTUnwrap(state.floodFill(at: .zero, tolerance: 0, color: .black, erase: true))
            XCTAssertEqual(exact.bounds.width, 1)
            XCTAssertEqual(try alpha(exact.state.raster, x: 1, y: 0), 255)
            XCTAssertNil(try exact.state.floodFill(at: .zero, tolerance: 0, color: .black, erase: true))
            let result = try XCTUnwrap(state.floodFill(at: .zero, tolerance: 100, color: .black, erase: true)).state
            XCTAssertEqual(try numbers(result.raster), [0, 0, 255])
            XCTAssertEqual(try alpha(result.raster, x: 0, y: 0), depth == .rgba ? 0 : 255)
            XCTAssertEqual(try alpha(result.raster, x: 1, y: 0), depth == .rgba ? 0 : 255)
            XCTAssertEqual(try alpha(result.raster, x: 2, y: 0), 255)
            XCTAssertEqual(result.selection, state.selection)
        }
    }

    func testFloodFillTransparentRegionsDoNotWrapAcrossRows() throws {
        let raster = try Raster(size: CGSize(width: 3, height: 2), depth: .rgba, preset: .sRGB, background: .transparent)
        let stroke = try DrawingStroke(CanvasState(raster: raster), size: 1, mode: .brush, color: .black)
        stroke.extend(to: CGPoint(x: 1, y: 0))
        stroke.extend(to: CGPoint(x: 1, y: 1))
        let state = try XCTUnwrap(stroke.result())
        let (result, bounds) = try XCTUnwrap(state.floodFill(at: CGPoint(x: 2, y: 0), tolerance: 0, color: .white))
        XCTAssertEqual(bounds, CGRect(x: 2, y: 0, width: 1, height: 2))
        XCTAssertEqual(try numbers(result.raster), [0, 0, 255, 0, 0, 255])
        XCTAssertEqual(try alpha(result.raster, x: 0, y: 1), 0)
        XCTAssertEqual(try alpha(result.raster, x: 2, y: 1), 255)
    }

    func testFloodFillSelectionConnectivity() throws {
        let raster = try Raster(size: CGSize(width: 4, height: 3), depth: .rgb, preset: .sRGB, background: .white)
        let path = CGMutablePath()
        path.addRect(CGRect(x: 0, y: 0, width: 1, height: 2))
        path.addRect(CGRect(x: 2, y: 0, width: 1, height: 2))
        path.addRect(CGRect(x: 0, y: 2, width: 3, height: 1))
        path.addRect(CGRect(x: 3, y: 0, width: 1, height: 1))
        let state = CanvasState(raster: raster, selection: Selection(path: path))
        XCTAssertNil(try state.floodFill(at: CGPoint(x: 1, y: 0), tolerance: 100, color: .black))
        let result = try XCTUnwrap(state.floodFill(at: .zero, tolerance: 100, color: .black)).state
        XCTAssertEqual(try numbers(result.raster), [0, 255, 0, 0, 0, 255, 0, 255, 0, 0, 0, 255])
        XCTAssertEqual(result.selection, state.selection)
        XCTAssertEqual(result.raster.bitDepth, .rgb)

        let diagonal = CGMutablePath()
        diagonal.addRect(CGRect(x: 0, y: 0, width: 1, height: 1))
        diagonal.addRect(CGRect(x: 1, y: 1, width: 1, height: 1))
        let isolated = CanvasState(raster: raster, selection: Selection(path: diagonal))
        let single = try XCTUnwrap(isolated.floodFill(at: .zero, tolerance: 100, color: .black)).state
        XCTAssertEqual(try numbers(single.raster).filter { $0 == 0 }.count, 1)
    }

    func testFloodFillFloatingPixels() throws {
        let state = try floatingTopRow()
        let result = try XCTUnwrap(state.floodFill(at: CGPoint(x: 1, y: 1), tolerance: 0, color: .white)).state
        XCTAssertEqual(try numbers(result.raster), [0, 0, 0, 2, 255, 6])
        XCTAssertEqual(result.selection.bounds, state.cropBounds)
        XCTAssertNil(result.floating)
        XCTAssertTrue(result.raster.matches(.displayP3))
        XCTAssertNotNil(state.floating)
    }

    func testPickerSinglePixelAndFloatingComposite() throws {
        let state = try floatingTopRow()
        let color = try XCTUnwrap(state.sampledColor(at: CGPoint(x: 0.9, y: 1.1), size: 1))
        XCTAssertTrue(CFEqual(color.colorSpace!, Preset.displayP3.space))
        XCTAssertEqual(try XCTUnwrap(color.components)[0], 2.0 / 255, accuracy: 0.00001)
        let outside = try XCTUnwrap(state.sampledColor(at: CGPoint(x: 2, y: 1), size: 1))
        XCTAssertEqual(try XCTUnwrap(outside.components)[0], 6.0 / 255, accuracy: 0.00001)
        XCTAssertNil(state.sampledColor(at: .zero, size: 1))
        XCTAssertNil(state.sampledColor(at: CGPoint(x: -1, y: 1), size: 1))
        let p3 = CanvasState(raster: try primaries(.displayP3))
        let red = try XCTUnwrap(p3.sampledColor(at: CGPoint(x: 1, y: 1), size: 1))
        XCTAssertEqual(red.components, [1, 0, 0, 1])
    }

    func testPickerAlphaWeightedLinearAverage() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8,
                                              bytesPerRow: 8, space: Preset.sRGB.space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let bytes: [UInt8] = [0, 0, 0, 255, 128, 128, 128, 128,
                              0, 0, 0, 0, 0, 0, 0, 0]
        bytes.withUnsafeBytes { context.data!.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        let state = CanvasState(raster: try Raster(XCTUnwrap(context.makeImage())))
        for size in [2, 200] {
            let color = try XCTUnwrap(state.sampledColor(at: CGPoint(x: 1, y: 1), size: size))
            XCTAssertEqual(color.alpha, 1)
            for value in try XCTUnwrap(color.components).prefix(3) {
                XCTAssertEqual(value * 255, 156, accuracy: 1)
            }
        }
        XCTAssertNil(state.sampledColor(at: CGPoint(x: 1, y: 2), size: 2))
    }

    func testPickerCircularFootprintAndClipping() throws {
        let raster = try Raster(size: CGSize(width: 5, height: 5), depth: .rgba, preset: .sRGB, background: .transparent)
        let stroke = try DrawingStroke(CanvasState(raster: raster), size: 1, mode: .brush, color: .white)
        stroke.extend(to: .zero)
        let state = try XCTUnwrap(stroke.result())
        XCTAssertNil(state.sampledColor(at: CGPoint(x: 2, y: 2), size: 5))
        let edge = try XCTUnwrap(state.sampledColor(at: CGPoint(x: 1, y: 1), size: 5))
        XCTAssertEqual(try XCTUnwrap(edge.components)[0], 1, accuracy: 0.001)
        XCTAssertNil(state.sampledColor(at: CGPoint(x: -2, y: -2), size: 5))
    }

    func testPixelateAverageAndSelection() throws {
        let original = try primaries()
        var state = CanvasState(raster: original)
        try state.pixelate(size: 1)
        XCTAssertTrue(state.raster.image === original.image)
        try state.pixelate(size: 5)
        // Three opaque primaries plus half-opaque red. Average alpha is 7/8,
        // straight linear red is 3/7, and premultiplied encoded red is about 153.
        let red = try numbers(state.raster)
        XCTAssertEqual(Set(red).count, 1)
        XCTAssertEqual(Int(red[0]), 153, accuracy: 1)
        XCTAssertEqual(Int(try alpha(state.raster, x: 1, y: 0)), 223, accuracy: 1)
        XCTAssertEqual(state.raster.dpi, original.dpi)
        XCTAssertEqual(state.raster.bitDepth, .rgba)

        let area = CGRect(x: 1, y: 0, width: 1, height: 1)
        state = CanvasState(raster: original, selection: Selection(path: CGPath(rect: area, transform: nil)))
        try state.pixelate(size: 2)
        XCTAssertEqual(try numbers(state.raster), [255, red[0], 0, 128])
        XCTAssertEqual(state.selection.bounds, area)
    }

    func testPixelateGridAndPartialBlocks() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 11, height: 261, bitsPerComponent: 8,
                                              bytesPerRow: 44, space: Preset.sRGB.space,
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<261 {
            for x in 0..<11 {
                bytes[(y * 11 + x) * 4] = x == 10 ? 255 : y == 260 ? 100 : x == 0 || y == 0 ? 255 : 0
            }
        }
        var state = CanvasState(raster: try Raster(XCTUnwrap(context.makeImage())))
        try state.pixelate(size: 5)
        let red = try numbers(state.raster)
        XCTAssertEqual(state.raster.bitDepth, .rgb)
        XCTAssertEqual(Int(red[0]), 162, accuracy: 1)
        XCTAssertEqual(red[4 * 11 + 4], red[0])
        XCTAssertEqual(Int(red[5]), 124, accuracy: 1)
        XCTAssertEqual(Int(red[5 * 11]), 124, accuracy: 1)
        XCTAssertEqual(red[5 * 11 + 5], 0)
        XCTAssertEqual(red[260 * 11], 100)
        XCTAssertEqual(red.last, 255)

        let region = CGRect(x: 6, y: 3, width: 5, height: 6)
        var selected = CanvasState(raster: try Raster(XCTUnwrap(context.makeImage())),
                                   selection: Selection(path: CGPath(rect: region, transform: nil)))
        try selected.pixelate(size: 5)
        let clipped = try numbers(selected.raster)
        XCTAssertEqual(clipped[3 * 11 + 5], 0)
        XCTAssertEqual(clipped[3 * 11 + 6], red[3 * 11 + 6])
        XCTAssertEqual(clipped[4 * 11 + 9], red[4 * 11 + 9])
        XCTAssertEqual(clipped[5 * 11 + 6], 0)
        XCTAssertEqual(clipped[5 * 11 + 10], 255)
    }

    func testBlurStrength() {
        XCTAssertEqual(Blur.radius(for: 0), 0)
        XCTAssertEqual(Blur.radius(for: 1), 0.25)
        XCTAssertEqual(Blur.radius(for: 50), 27.06, accuracy: 0.01)
        XCTAssertEqual(Blur.radius(for: 100), 100)
    }

    func testBlurSamplesBeyondSelectionAndClipsOutput() throws {
        let original = try primaries()
        var whole = CanvasState(raster: original)
        try whole.blur(strength: 0)
        XCTAssertTrue(whole.raster.image === original.image)
        try whole.blur(strength: 10)
        XCTAssertEqual(whole.raster.dpi, original.dpi)
        let expected = try numbers(whole.raster)
        XCTAssertGreaterThan(expected[1], 0)
        XCTAssertLessThan(expected[0], 255)

        var state = CanvasState(raster: original)
        let topRight = CGRect(x: 1, y: 0, width: 1, height: 1)
        state.selection = Selection(path: CGPath(rect: topRight, transform: nil))
        try state.blur(strength: 10)
        XCTAssertEqual(try numbers(state.raster), [255, expected[1], 0, 128])
        XCTAssertEqual(try alpha(state.raster, x: 1, y: 0), try alpha(whole.raster, x: 1, y: 0))
        XCTAssertEqual(state.selection.bounds, topRight)

        let path = CGMutablePath()
        path.addRect(topRight)
        path.addRect(CGRect(x: 0, y: 1, width: 1, height: 1))
        state = CanvasState(raster: original, selection: Selection(path: path))
        try state.blur(strength: 10)
        XCTAssertEqual(try numbers(state.raster), [255, expected[1], expected[2], 128])
    }

    func testBlurClampsCanvasEdges() throws {
        let white = try Raster(size: CGSize(width: 4, height: 3), depth: .rgb, preset: .displayP3, background: .white)
        var state = CanvasState(raster: white)
        try state.blur(strength: 100)
        XCTAssertTrue(state.raster.matches(.displayP3))
        XCTAssertEqual(state.raster.bitDepth, .rgb)
        XCTAssertEqual(try alpha(state.raster, x: 0, y: 0), 255)
        XCTAssertEqual(try numbers(state.raster), try numbers(white))
    }

    func testBlurFloatingSelectionAndUndo() throws {
        let white = try Raster(size: CGSize(width: 4, height: 4), depth: .rgb, preset: .sRGB, background: .white)
        let black = try Raster(size: CGSize(width: 2, height: 2), depth: .rgb, preset: .sRGB, background: .black)
        var history = EditHistory(white)
        var state = history.current
        try state.paste(black, at: CGPoint(x: -1, y: 1))
        history.record("Paste", state)
        try state.blur(strength: 10)
        let result = try numbers(copiedImage(state))
        XCTAssertEqual(result[0], 0)
        XCTAssertGreaterThan(result[1], 0)
        XCTAssertEqual(state.floating?.offset, CGPoint(x: -1, y: 1))
        XCTAssertTrue(state.raster.image === white.image)
        history.record("Blur", state)
        try history.undo()
        XCTAssertEqual(try numbers(copiedImage(history.current)), [0, 0, 0, 0])
        try history.redo()
        XCTAssertEqual(try numbers(copiedImage(history.current)), result)
    }

    func testLinearGrayscale() throws {
        for preset in Preset.allCases {
            let original = try primaries(preset)
            var state = CanvasState(raster: original)
            try state.grayscale()
            XCTAssertTrue(state.raster.matches(preset))
            XCTAssertEqual(state.raster.dpi, original.dpi)
            XCTAssertEqual(state.raster.bitDepth, .rgba)
            let data = try XCTUnwrap(state.raster.image.dataProvider?.data)
            let bytes = CFDataGetBytePtr(data)!
            // The red primary has different luminance and encoding in each profile.
            let redGray: Int = switch preset {
            case .sRGB: 127
            case .displayP3: 132
            case .adobeRGB: 147
            }
            XCTAssertEqual(Int(bytes[0]), redGray, accuracy: 1)
            for i in 0..<4 {
                let index = (i / 2) * state.raster.image.bytesPerRow + (i % 2) * 4
                let gray = Int(bytes[index])
                XCTAssertEqual(gray, Int(bytes[index + 1]), accuracy: 1)
                XCTAssertEqual(gray, Int(bytes[index + 2]), accuracy: 1)
                XCTAssertEqual(bytes[index + 3], i == 3 ? 128 : 255)
                if preset == .sRGB {
                    XCTAssertEqual(gray, [127, 220, 76, 64][i], accuracy: 1)
                }
            }
        }
    }

    func testGrayscaleSelectionAndUndo() throws {
        var history = EditHistory(try primaries())
        var state = history.current
        let path = CGMutablePath()
        path.addRect(CGRect(x: 0, y: 0, width: 1, height: 1))
        path.addRect(CGRect(x: 1, y: 1, width: 1, height: 1))
        state.selection = Selection(path: path)
        history.record("Select", state, changesImage: false)
        try state.grayscale()
        history.record("Grayscale", state, affectedBounds: state.selection.bounds)
        XCTAssertEqual(state.selection, Selection(path: path))
        let values = try numbers(state.raster)
        XCTAssertEqual(Int(values[0]), 127, accuracy: 1)
        XCTAssertEqual(values[1], 0)
        XCTAssertEqual(values[2], 0)
        XCTAssertEqual(Int(values[3]), 64, accuracy: 1)
        XCTAssertEqual(try alpha(state.raster, x: 1, y: 1), 128)
        try history.undo()
        XCTAssertFalse(history.isModified)
        XCTAssertEqual(try numbers(history.current.raster), [255, 0, 0, 128])
        try history.redo()
        XCTAssertEqual(try numbers(history.current.raster), values)
    }

    func testGrayscaleFloatingSelection() throws {
        var state = CanvasState(raster: try primaries())
        try state.paste(primaries(), at: CGPoint(x: -1, y: 0))
        let selection = state.selection
        try state.grayscale()
        XCTAssertEqual(state.selection, selection)
        XCTAssertEqual(state.floating?.offset, CGPoint(x: -1, y: 0))
        XCTAssertEqual(try numbers(state.raster), [255, 0, 0, 128])
        let copied = try numbers(copiedImage(state))
        XCTAssertEqual(Int(copied[0]), 127, accuracy: 1)
        XCTAssertEqual(Int(copied[1]), 220, accuracy: 1)
    }

    func testSecondaryColorFillsOnlyOpaqueBackgrounds() throws {
        let color = CGColor(srgbRed: 0.4, green: 0.2, blue: 0.8, alpha: 1)
        let raster = try Raster(size: CGSize(width: 2, height: 1), depth: .rgba, preset: .sRGB, background: .white)
        let first = Selection().selecting(from: .zero, to: .zero, within: raster.bounds, operation: .replace)
        var state = CanvasState(raster: raster, selection: first)
        try state.eraseSelection(secondaryColor: color)
        XCTAssertEqual(try alpha(state.raster, x: 0, y: 0), 0)

        try state.convert(to: .rgb, secondaryColor: color)
        XCTAssertEqual(try numbers(state.raster), [102, 255])
        try state.resizeCanvas(to: CGSize(width: 3, height: 1), anchor: .left, secondaryColor: color)
        XCTAssertEqual(try numbers(state.raster), [102, 255, 102])
        state.selection = first.moved(by: CGPoint(x: 1, y: 0))
        try state.eraseSelection(secondaryColor: color)
        XCTAssertEqual(try numbers(state.raster), [102, 102, 102])
        XCTAssertEqual(try alpha(state.raster, x: 1, y: 0), 255)
    }

    func testLineFlatEndsAndPixelAlignment() throws {
        let clip = CGRect(x: 0, y: 0, width: 12, height: 12)
        let a = CGPoint(x: 1.2, y: 4.7)
        let b = CGPoint(x: 10.2, y: 4.7)
        let thin = PixelLine.rasterize(from: a, to: b, size: 1, constrained: false, within: clip).rows
        XCTAssertEqual(thin, [CGRect(x: 1, y: 4, width: 10, height: 1)])
        let thick = PixelLine.rasterize(from: b, to: a, size: 5, constrained: false, within: clip).rows
        XCTAssertEqual(thick, (2...6).map { CGRect(x: 1, y: $0, width: 10, height: 1) })
        let even = PixelLine.rasterize(from: a, to: b, size: 4, constrained: false, within: clip).rows
        XCTAssertEqual(even, (3...6).map { CGRect(x: 1, y: $0, width: 9, height: 1) })
        let vertical = PixelLine.rasterize(from: a, to: CGPoint(x: 1, y: 2), size: 2, constrained: false, within: clip).rows
        XCTAssertEqual(vertical, (2...4).map { CGRect(x: 0, y: $0, width: 2, height: 1) })
        let clipped = PixelLine.rasterize(from: CGPoint(x: -5, y: 1), to: CGPoint(x: 20, y: 1),
                                          size: 100, constrained: false, within: clip).rows
        XCTAssertEqual(clipped, (0..<12).map { CGRect(x: 0, y: $0, width: 12, height: 1) })
    }

    func testEvenLineFollowsSnappedCrosshair() {
        let clip = CGRect(x: 0, y: 0, width: 40, height: 40)
        let start = CGPoint(x: 19.8, y: 20)
        func rows(_ x: CGFloat, _ y: CGFloat) -> [CGRect] {
            PixelLine.rasterize(from: start, to: CGPoint(x: x, y: y), size: 22, constrained: false, within: clip).rows
        }
        XCTAssertTrue(rows(20.49, 20).isEmpty)
        XCTAssertEqual(rows(20.5, 20), (9..<31).map { CGRect(x: 20, y: $0, width: 1, height: 1) })
        XCTAssertEqual(rows(19.49, 20), (9..<31).map { CGRect(x: 19, y: $0, width: 1, height: 1) })
        XCTAssertEqual(rows(20, 20.5), [CGRect(x: 9, y: 20, width: 22, height: 1)])
        XCTAssertEqual(rows(20, 19.49), [CGRect(x: 9, y: 19, width: 22, height: 1)])
    }

    func testShapeMeasurementsBeforeClipping() throws {
        let state = CanvasState(raster: try numberedRaster())
        let line = try DrawingStroke(state, size: 1, mode: .line, color: .white)
        let end = CGPoint(x: 9, y: 2)
        line.updateLine(from: .zero, to: end, constrained: false)
        XCTAssertEqual(line.measurement, .line(10))
        line.updateLine(from: .zero, to: CGPoint(x: 9, y: 7), constrained: true)
        XCTAssertEqual(line.measurement, .line(12))
        line.updateLine(from: .zero, to: .zero, constrained: false)
        XCTAssertNil(line.measurement)

        let even = try DrawingStroke(state, size: 2, mode: .line, color: .white)
        even.updateLine(from: .zero, to: end, constrained: true)
        XCTAssertEqual(even.measurement, .line(9))

        let rectangle = try DrawingStroke(state, size: 5, mode: .rectangle, color: .white)
        rectangle.updateShape(from: end, to: .zero, constrained: false, style: .outline, interior: .black)
        XCTAssertEqual(rectangle.measurement, .dimensions(CGSize(width: 10, height: 3)))
        rectangle.updateShape(from: end, to: .zero, constrained: true, style: .outline, interior: .black)
        XCTAssertEqual(rectangle.measurement, .dimensions(CGSize(width: 10, height: 10)))
        rectangle.updateShape(from: end, to: end, constrained: true, style: .outline, interior: .black)
        XCTAssertNil(rectangle.measurement)
    }

    func testShapeStyleOptionsAndSquarePreview() throws {
        let raster = try Raster(size: CGSize(width: 4, height: 4), depth: .rgb, preset: .sRGB, background: .black)
        let stroke = try DrawingStroke(CanvasState(raster: raster), size: 1, mode: .rectangle, color: .white)
        let start = CGPoint(x: 3, y: 3)
        let end = CGPoint(x: 1, y: 2)
        stroke.updateShape(from: start, to: end, constrained: true, style: .outline, interior: .black)
        XCTAssertEqual(try numbers(XCTUnwrap(stroke.result()).raster),
                       [0,0,0,0, 0,255,255,255, 0,255,0,255, 0,255,255,255])
        stroke.updateShape(from: start, to: end, constrained: false, style: .outline, interior: .black)
        XCTAssertEqual(stroke.affectedBounds, CGRect(x: 1, y: 2, width: 3, height: 2))
        XCTAssertEqual(try numbers(XCTUnwrap(stroke.result()).raster),
                       [0,0,0,0, 0,0,0,0, 0,255,255,255, 0,255,255,255])
        stroke.updateShape(from: start, to: start, constrained: false, style: .outline, interior: .black)
        XCTAssertNil(try stroke.result())

        let filled = try DrawingStroke(CanvasState(raster: raster), size: 1, mode: .rectangle, color: .black)
        filled.updateShape(from: .zero, to: start, constrained: false, style: .filled, interior: .white)
        XCTAssertEqual(try numbers(XCTUnwrap(filled.result()).raster),
                       [0,0,0,0, 0,255,255,0, 0,255,255,0, 0,0,0,0])
        stroke.updateShape(from: .zero, to: start, constrained: false, style: .solid, interior: .black)
        XCTAssertEqual(try numbers(XCTUnwrap(stroke.result()).raster), Array(repeating: 255, count: 16))
    }

    func testRectangleClippingAndThinEdges() throws {
        let raster = try Raster(size: CGSize(width: 4, height: 4), depth: .rgb, preset: .sRGB, background: .black)
        var state = CanvasState(raster: raster)
        state.selection = Selection().selecting(from: .zero, to: CGPoint(x: 2, y: 3),
                                                within: raster.bounds, operation: .replace)
        let stroke = try DrawingStroke(state, size: 2, mode: .rectangle, color: .white)
        stroke.updateShape(from: CGPoint(x: -2, y: -2), to: CGPoint(x: 3, y: 3),
                               constrained: false, style: .outline, interior: .black)
        XCTAssertEqual(try numbers(XCTUnwrap(stroke.result()).raster),
                       [0,0,255,0, 0,0,255,0, 255,255,255,0, 255,255,255,0])
        stroke.updateShape(from: .zero, to: CGPoint(x: 0, y: 3), constrained: false, style: .filled, interior: .black)
        XCTAssertEqual(try numbers(XCTUnwrap(stroke.result()).raster),
                       [255,0,0,0, 255,0,0,0, 255,0,0,0, 255,0,0,0])
    }

    func testOvalInsetFollowsTheNormal() {
        let wide = CGRect(x: 0, y: 0, width: 80, height: 20)
        let tall = CGRect(x: 0, y: 0, width: 20, height: 80)
        // A concentric 72 × 12 ellipse would start at x = 11 here.
        XCTAssertEqual(PixelOval.span(in: wide, row: 6, inset: 4), CGRect(x: 14, y: 6, width: 52, height: 1))
        for inset: CGFloat in [0, 1, 4, 9] {
            for y in 0..<20 {
                let span = PixelOval.span(in: wide, row: y, inset: inset)
                for x in 0..<80 {
                    let transpose = PixelOval.span(in: tall, row: x, inset: inset)
                    XCTAssertEqual(span.contains(CGPoint(x: x, y: y)), transpose.contains(CGPoint(x: y, y: x)))
                }
            }
        }
    }

    func testOvalStylesAndCirclePreview() throws {
        let raster = try Raster(size: CGSize(width: 5, height: 5), depth: .rgb, preset: .sRGB, background: .black)
        let state = CanvasState(raster: raster)
        let end = CGPoint(x: 4, y: 2)
        let outline = try DrawingStroke(state, size: 1, mode: .oval, color: .white)
        outline.updateShape(from: .zero, to: end, constrained: true, style: .outline, interior: .black)
        XCTAssertEqual(outline.measurement, .dimensions(CGSize(width: 5, height: 5)))
        let pixels = try numbers(XCTUnwrap(outline.result()).raster)
        XCTAssertEqual(pixels.indices.filter { pixels[$0] != 0 }, [1,2,3,5,9,10,14,15,19,21,22,23])
        outline.updateShape(from: .zero, to: end, constrained: false, style: .outline, interior: .black)
        XCTAssertEqual(outline.affectedBounds, CGRect(x: 0, y: 0, width: 5, height: 3))
        XCTAssertTrue(try numbers(XCTUnwrap(outline.result()).raster).suffix(10).allSatisfy { $0 == 0 })
        outline.updateShape(from: .zero, to: .zero, constrained: false, style: .outline, interior: .black)
        XCTAssertNil(try outline.result())

        let filled = try DrawingStroke(state, size: 1, mode: .oval, color: .black)
        filled.updateShape(from: CGPoint(x: 4, y: 4), to: .zero, constrained: false, style: .filled, interior: .white)
        let center = try numbers(XCTUnwrap(filled.result()).raster)
        XCTAssertEqual(center.indices.filter { center[$0] != 0 }, [6,7,8,11,12,13,16,17,18])
        let solid = try DrawingStroke(state, size: 1, mode: .oval, color: .white)
        solid.updateShape(from: .zero, to: end, constrained: true, style: .solid, interior: .black)
        XCTAssertEqual(try numbers(XCTUnwrap(solid.result()).raster), zip(pixels, center).map(+))
    }

    func testOvalClippingAndThinBounds() throws {
        let raster = try Raster(size: CGSize(width: 5, height: 5), depth: .rgb, preset: .sRGB, background: .black)
        var state = CanvasState(raster: raster)
        state.selection = Selection().selecting(from: .zero, to: CGPoint(x: 2, y: 4),
                                                within: raster.bounds, operation: .replace)
        let stroke = try DrawingStroke(state, size: 1, mode: .oval, color: .white)
        stroke.updateShape(from: CGPoint(x: -2, y: 0), to: CGPoint(x: 2, y: 4),
                           constrained: false, style: .outline, interior: .black)
        let pixels = try numbers(XCTUnwrap(stroke.result()).raster)
        XCTAssertEqual(pixels.indices.filter { pixels[$0] != 0 }, [0,1,7,12,17,20,21])
        let thick = try DrawingStroke(state, size: 5, mode: .oval, color: .white)
        thick.updateShape(from: .zero, to: CGPoint(x: 4, y: 0), constrained: false, style: .filled, interior: .black)
        XCTAssertEqual(thick.affectedBounds, CGRect(x: 0, y: 0, width: 3, height: 1))
        thick.updateShape(from: .zero, to: CGPoint(x: 0, y: 4), constrained: false, style: .outline, interior: .black)
        XCTAssertEqual(thick.affectedBounds, CGRect(x: 0, y: 0, width: 1, height: 5))
    }

    func testLineShiftAndPreviewReplacement() throws {
        let raster = try Raster(size: CGSize(width: 10, height: 10), depth: .rgba, preset: .sRGB, background: .transparent)
        let stroke = try DrawingStroke(CanvasState(raster: raster), size: 1, mode: .line, color: .white)
        func filled() throws -> [Int] {
            let pixels = try numbers(XCTUnwrap(stroke.result()).raster)
            XCTAssertTrue(pixels.allSatisfy { $0 == 0 || $0 == 255 })
            return pixels.indices.filter { pixels[$0] != 0 }
        }
        stroke.updateLine(from: .zero, to: CGPoint(x: 0.9, y: 0.9), constrained: false)
        XCTAssertNil(stroke.preview())
        stroke.updateLine(from: .zero, to: CGPoint(x: 9, y: 2), constrained: true)
        let first = try XCTUnwrap(stroke.preview())
        XCTAssertEqual(try filled(), Array(0...9))
        stroke.updateLine(from: .zero, to: CGPoint(x: 9, y: 2), constrained: false)
        XCTAssertTrue(try filled().contains(29))
        XCTAssertFalse(try filled().contains(9))
        stroke.updateLine(from: .zero, to: CGPoint(x: 9, y: 7), constrained: true)
        XCTAssertEqual(try filled(), (0...8).map { $0 * 11 })
        stroke.updateLine(from: .zero, to: CGPoint(x: 1, y: 9), constrained: true)
        XCTAssertEqual(try filled(), (0...9).map { $0 * 10 })
        XCTAssertEqual(try numbers(Raster(first)).filter { $0 == 255 }.count, 10)
        stroke.updateLine(from: .zero, to: .zero, constrained: false)
        XCTAssertNil(stroke.preview())
        XCTAssertNil(try stroke.result())
        stroke.updateLine(from: .zero, to: CGPoint(x: 1, y: 0), constrained: false)
        XCTAssertEqual(try filled(), [0, 1])
        XCTAssertEqual(stroke.affectedBounds, CGRect(x: 0, y: 0, width: 2, height: 1))
    }

    func testLineRespectsFloatingSelectionAndNoOp() throws {
        let state = try floatingTopRow()
        let stroke = try DrawingStroke(state, size: 1, mode: .line, color: .white)
        stroke.updateLine(from: .zero, to: CGPoint(x: 0, y: 1), constrained: false)
        XCTAssertEqual(try numbers(XCTUnwrap(stroke.result()).raster), [0, 0, 0, 255, 3, 6])
        stroke.updateLine(from: .zero, to: CGPoint(x: 1, y: 1), constrained: false)
        let result = try XCTUnwrap(stroke.result())
        XCTAssertEqual(try numbers(result.raster), [0, 0, 0, 2, 255, 6])
        XCTAssertNil(result.floating)
        XCTAssertEqual(result.selection.bounds, state.cropBounds)
        stroke.updateLine(from: .zero, to: CGPoint(x: 2, y: 0), constrained: false)
        XCTAssertNil(try stroke.result())
        let same = try DrawingStroke(result, size: 1, mode: .line, color: .white)
        same.updateLine(from: .zero, to: CGPoint(x: 1, y: 1), constrained: false)
        XCTAssertNil(try same.result())
    }

    func testBrushPaintsOpaqueColorOnBothBitDepths() throws {
        let color = CGColor(srgbRed: 0.4, green: 0.2, blue: 0.8, alpha: 1)
        for depth in BitDepth.allCases {
            let raster = try Raster(size: CGSize(width: 3, height: 1), depth: depth, preset: .sRGB,
                                    background: depth == .rgba ? .transparent : .white)
            let selection = Selection(path: CGPath(rect: CGRect(x: 1, y: 0, width: 1, height: 1), transform: nil))
            let state = CanvasState(raster: raster, selection: selection)
            let stroke = try DrawingStroke(state, size: 5, mode: .brush, color: color)
            stroke.extend(to: CGPoint(x: 1, y: 0))
            let result = try XCTUnwrap(stroke.result())
            let background: UInt8 = depth == .rgba ? 0 : 255
            XCTAssertEqual(try numbers(result.raster), [background, 102, background])
            XCTAssertEqual(try alpha(result.raster, x: 1, y: 0), 255)
            XCTAssertEqual(result.raster.bitDepth, depth)
            XCTAssertEqual(result.selection, selection)
            XCTAssertEqual(stroke.affectedBounds, selection.bounds)
            var history = EditHistory(raster)
            history.record("Select", state, changesImage: false)
            history.record("Brush", result, affectedBounds: stroke.affectedBounds)
            try history.undo()
            XCTAssertEqual(try numbers(history.current.raster), try numbers(raster))
            XCTAssertEqual(history.current.raster.bitDepth, depth)
            try history.redo()
            XCTAssertEqual(try numbers(history.current.raster), try numbers(result.raster))
            let repeated = try DrawingStroke(result, size: 5, mode: .brush, color: color)
            repeated.extend(to: CGPoint(x: 1, y: 0))
            XCTAssertNil(try repeated.result())
        }
    }

    func testEraserClicksAndContinuousStroke() throws {
        let raster = try Raster(size: CGSize(width: 9, height: 5), depth: .rgb, preset: .sRGB, background: .white)
        let state = CanvasState(raster: raster)
        let stroke = try DrawingStroke(state, size: 1, mode: .erase, color: .black)
        stroke.extend(to: CGPoint(x: 0.9, y: 1.9))
        XCTAssertEqual(try numbers(XCTUnwrap(stroke.result()).raster).filter { $0 == 0 }.count, 1)
        stroke.extend(to: CGPoint(x: 8, y: 1))
        XCTAssertEqual(stroke.affectedBounds, CGRect(x: 0, y: 1, width: 9, height: 1))
        let result = try XCTUnwrap(stroke.result())
        let pixels = try numbers(result.raster)
        XCTAssertEqual(pixels.indices.filter { pixels[$0] == 0 }, Array(9..<18))
        let repeatStroke = try DrawingStroke(result, size: 1, mode: .erase, color: .black)
        repeatStroke.extend(to: CGPoint(x: 5, y: 1))
        XCTAssertNil(try repeatStroke.result())

        let even = try DrawingStroke(state, size: 2, mode: .erase, color: .black)
        even.extend(to: CGPoint(x: 2.8, y: 1.2))
        let square = try numbers(XCTUnwrap(even.result()).raster)
        XCTAssertEqual(square.indices.filter { square[$0] == 0 }, [2, 3, 11, 12])

        let odd = try DrawingStroke(state, size: 5, mode: .erase, color: .black)
        odd.extend(to: CGPoint(x: 2, y: 2))
        let circle = try numbers(XCTUnwrap(odd.result()).raster)
        XCTAssertEqual(circle.filter { $0 == 0 }.count, 21)
        XCTAssertTrue(circle.allSatisfy { $0 == 0 || $0 == 255 })
    }

    func testEraserDiagonalAcrossCanvasEdges() throws {
        let raster = try Raster(size: CGSize(width: 8, height: 8), depth: .rgba, preset: .sRGB, background: .white)
        let stroke = try DrawingStroke(CanvasState(raster: raster), size: 1, mode: .erase, color: .white)
        stroke.extend(to: CGPoint(x: -4, y: -4))
        XCTAssertNil(stroke.preview())
        stroke.extend(to: CGPoint(x: 3, y: 3))
        let preview = try XCTUnwrap(stroke.preview())
        stroke.extend(to: CGPoint(x: 11, y: 11))
        let result = try XCTUnwrap(stroke.result())
        let pixels = try numbers(result.raster)
        XCTAssertEqual(pixels.indices.filter { pixels[$0] == 0 }, Array(stride(from: 0, to: 64, by: 9)))
        XCTAssertEqual(try numbers(Raster(preview)).filter { $0 == 0 }.count, 4)
    }

    func testEraserRespectsSelectionAndTransparency() throws {
        let raster = try numberedRaster()
        var state = CanvasState(raster: raster)
        state.selection = Selection().selecting(from: .zero, to: .zero, within: raster.bounds, operation: .replace)
            .selecting(from: CGPoint(x: 2, y: 1), to: CGPoint(x: 2, y: 1), within: raster.bounds, operation: .add)
        let stroke = try DrawingStroke(state, size: 1, mode: .erase, color: .white)
        stroke.extend(to: CGPoint(x: 1, y: 0))
        XCTAssertNil(try stroke.result())
        let big = try DrawingStroke(state, size: 200, mode: .erase, color: .white)
        big.extend(to: .zero)
        let result = try XCTUnwrap(big.result())
        XCTAssertEqual(try numbers(result.raster), [0, 2, 3, 4, 5, 0])
        XCTAssertEqual(try alpha(result.raster, x: 0, y: 0), 0)
        XCTAssertEqual(result.selection, state.selection)
        let repeated = try DrawingStroke(result, size: 200, mode: .erase, color: .white)
        repeated.extend(to: .zero)
        XCTAssertNil(try repeated.result())

        state.selection = state.selection.moved(by: CGPoint(x: -5, y: 0))
        let outside = try DrawingStroke(state, size: 200, mode: .erase, color: .white)
        outside.extend(to: .zero)
        XCTAssertNil(try outside.result())
    }

    func testLocalUndoRestoresAlphaSelectionAndSavedRevision() throws {
        let raster = try primaries(.displayP3)
        var history = EditHistory(raster)
        let rect = CGRect(x: 1, y: 1, width: 1, height: 1)
        let selection = Selection(path: CGPath(rect: rect, transform: nil))
        history.record("Select", CanvasState(raster: raster, selection: selection), changesImage: false)
        let stroke = try DrawingStroke(history.current, size: 1, mode: .erase, color: .white)
        stroke.extend(to: rect.origin)
        XCTAssertEqual(stroke.affectedBounds, rect)
        history.record("Erase", try XCTUnwrap(stroke.result()), affectedBounds: stroke.affectedBounds)
        history.savedRevision = history.current.revision

        var next = history.current
        next.selection = Selection()
        history.record("Deselect", next, changesImage: false)
        let fill = try XCTUnwrap(next.floodFill(at: rect.origin, tolerance: 0, color: .white))
        history.record("Flood Fill", fill.state, affectedBounds: fill.bounds)
        for _ in 0..<2 {
            try history.undo()
            XCTAssertFalse(history.isModified)
            XCTAssertTrue(history.current.selection.isEmpty)
            XCTAssertEqual(try alpha(history.current.raster, x: 1, y: 1), 0)
            try history.undo()
            XCTAssertEqual(history.current.selection, selection)
            try history.undo()
            XCTAssertTrue(history.isModified)
            XCTAssertEqual(try numbers(history.current.raster), try numbers(raster))
            XCTAssertEqual(try alpha(history.current.raster, x: 1, y: 1), 128)
            XCTAssertEqual(history.current.raster.dpi, raster.dpi)
            XCTAssertTrue(history.current.raster.matches(.displayP3))
            try history.redo()
            XCTAssertFalse(history.isModified)
            XCTAssertEqual(try alpha(history.current.raster, x: 1, y: 1), 0)
            try history.redo()
            try history.redo()
            XCTAssertEqual(try numbers(history.current.raster), try numbers(fill.state.raster))
            XCTAssertEqual(try alpha(history.current.raster, x: 1, y: 1), 255)
        }
    }

    func testEraserCommitsFloatingPixelsInOneEdit() throws {
        let state = try floatingTopRow()
        let stroke = try DrawingStroke(state, size: 1, mode: .erase, color: .white)
        stroke.extend(to: CGPoint(x: 0, y: 1))
        let result = try XCTUnwrap(stroke.result())
        XCTAssertNil(result.floating)
        XCTAssertEqual(result.selection.bounds, state.cropBounds)
        XCTAssertEqual(try numbers(result.raster), [0, 0, 0, 0, 3, 6])
        var history = EditHistory(state.raster)
        history.record("Move Selected Pixels", state)
        history.record("Erase", result, affectedBounds: stroke.affectedBounds)
        try history.undo()
        XCTAssertNotNil(history.current.floating)
        XCTAssertEqual(history.current.selection, state.selection)
        try history.redo()
        XCTAssertEqual(try numbers(history.current.raster), try numbers(result.raster))
    }

    func testInvertAndEraseSelection() throws {
        let raster = try numberedRaster()
        var state = CanvasState(raster: raster)
        try state.invertSelection()
        XCTAssertEqual(state.selection.bounds, raster.bounds)
        try state.invertSelection()
        XCTAssertTrue(state.selection.isEmpty)

        let middle = Selection(path: CGPath(rect: CGRect(x: 1, y: 0, width: 1, height: 2), transform: nil))
        state.selection = middle
        try state.invertSelection()
        let inverted = state.selection
        try state.eraseSelection()
        XCTAssertEqual(try numbers(state.raster), [0, 2, 0, 0, 5, 0])
        XCTAssertEqual(state.selection, inverted)
        try state.invertSelection()
        XCTAssertEqual(state.selection, middle)
    }

    func testEditingSelectionAcrossImageEdge() throws {
        let raster = try numberedRaster()
        let left = CGPoint(x: -1, y: 0)
        let start = Selection().selecting(from: .zero, to: .zero, within: raster.bounds, operation: .replace)
        let outside = start.moved(by: left)
        let added = outside.selecting(from: CGPoint(x: -3, y: 0), to: .zero, within: raster.bounds, operation: .add)
        XCTAssertEqual(added.bounds, CGRect(x: -1, y: 0, width: 2, height: 1))
        let result = added.selecting(from: left, to: left, within: raster.bounds, operation: .subtract)
        XCTAssertEqual(result, start)
        XCTAssertNotNil(result.edge(at: .zero, scale: 16))

        var state = CanvasState(raster: raster, selection: added)
        XCTAssertTrue(state.canErase)
        try state.eraseSelection()
        XCTAssertEqual(try numbers(state.raster), [0, 2, 3, 4, 5, 6])
        try state.invertSelection()
        XCTAssertEqual(state.selection.bounds, raster.bounds)
        XCTAssertFalse(state.selection.contains(.zero))
        XCTAssertTrue(state.selection.contains(CGPoint(x: 1, y: 0)))
    }

    func testFloatingPixelsClippedToImageAndRecoverableAfterUndo() throws {
        let raster = try numberedRaster()
        let source = Selection(path: CGPath(rect: CGRect(x: 0, y: 0, width: 2, height: 1), transform: nil))
        let offset = CGPoint(x: -1, y: 0)
        var state = CanvasState(raster: try raster.cutting(source.path), selection: source.moved(by: offset),
                                floating: FloatingPixels(original: raster, source: source.path, offset: offset))

        // Leave room to the left of the canvas to catch pixels leaking into the workspace.
        let context = try XCTUnwrap(CGContext(data: nil, width: 4, height: 2, bitsPerComponent: 8,
                                              bytesPerRow: 16, space: Preset.displayP3.space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.translateBy(x: 1, y: 2)
        context.scaleBy(x: 1, y: -1)
        state.draw(in: context)
        XCTAssertEqual(try numbers(Raster(XCTUnwrap(context.makeImage()))), [0, 2, 0, 3, 0, 4, 5, 6])
        var cropped = state
        try cropped.crop()
        XCTAssertEqual(try numbers(cropped.raster), [2])

        state.selection = state.selection.moved(by: offset)
        state.floating?.offset.x = -2
        XCTAssertTrue(state.cropBounds.isEmpty)
        XCTAssertFalse(state.canErase)
        var history = EditHistory(raster)
        history.record("Move Selected Pixels", state)
        try state.commitPixels()
        state.selection = Selection()
        history.record("Clear Selection", state)
        XCTAssertEqual(try numbers(state.raster), [0, 0, 3, 4, 5, 6])
        try history.undo()
        var restored = history.current
        XCTAssertEqual(restored.selection.bounds.minX, -2)
        restored.floating?.offset = .zero
        restored.selection = source
        try restored.commitPixels()
        XCTAssertEqual(try numbers(restored.raster), [1, 2, 3, 4, 5, 6])
    }

    private func floatingTopRow() throws -> CanvasState {
        let raster = try numberedRaster()
        let source = CGPath(rect: CGRect(x: 0, y: 0, width: 3, height: 1), transform: nil)
        let offset = CGPoint(x: -1, y: 1)
        return CanvasState(raster: try raster.cutting(source), selection: Selection(path: source).moved(by: offset),
                           floating: FloatingPixels(original: raster, source: source, offset: offset))
    }

    private func displayed(_ state: CanvasState, offset: CGPoint? = nil) throws -> [UInt8] {
        var copy = state
        if let offset { copy.floating?.offset = offset }
        try copy.commitPixels()
        return try numbers(copy.raster)
    }

    func testShrinkCommitsOnlyExcludedPixels() throws {
        var state = try floatingTopRow()
        let before = try displayed(state)
        XCTAssertEqual(before, [0, 0, 0, 2, 3, 6])
        let smaller = Edge(x: 1, y: 0).resized(state.selection.bounds, to: CGPoint(x: 1, y: 1),
                                               within: state.raster.bounds)
        try state.reshapeSelection(to: smaller)
        XCTAssertEqual(try displayed(state), before)
        XCTAssertEqual(try displayed(state, offset: .zero), [1, 2, 0, 4, 3, 6])

        let inside = Edge(x: -1, y: 0).resized(smaller.bounds, to: .zero, within: state.raster.bounds)
        try state.reshapeSelection(to: inside)
        XCTAssertEqual(try displayed(state), before)
        XCTAssertEqual(try displayed(state, offset: .zero), [0, 2, 0, 4, 3, 6])
    }

    func testCornerResizeShrinksAndExpandsInOneDrag() throws {
        var state = try floatingTopRow()
        let before = try displayed(state)
        let next = Edge(x: 1, y: -1).resized(state.selection.bounds, to: CGPoint(x: 1, y: 0),
                                             within: state.raster.bounds)
        try state.reshapeSelection(to: next)
        XCTAssertEqual(try displayed(state), before)
        XCTAssertEqual(try displayed(state, offset: .zero), [1, 2, 0, 4, 3, 6])
    }

    func testFloatingAdditionAndSubtractionAcrossImageEdge() throws {
        var state = try floatingTopRow()
        let before = try displayed(state)
        let right = CGPoint(x: 2, y: 1)
        let added = state.selection.selecting(from: right, to: right, within: state.raster.bounds, operation: .add)
        try state.reshapeSelection(to: added)
        XCTAssertEqual(try displayed(state), before)
        XCTAssertEqual(try displayed(state, offset: CGPoint(x: -1, y: 0)), [2, 3, 6, 4, 5, 0])

        var history = EditHistory(state.raster)
        history.record("Add Selection", state)
        let middle = CGPoint(x: 0, y: 1)
        let subtracted = added.selecting(from: middle, to: middle, within: state.raster.bounds, operation: .subtract)
        try state.reshapeSelection(to: subtracted)
        history.record("Subtract Selection", state)
        XCTAssertEqual(try displayed(state), before)
        XCTAssertEqual(try displayed(state, offset: .zero), [1, 0, 3, 2, 5, 0])
        try history.undo()
        XCTAssertEqual(try displayed(history.current, offset: .zero), [1, 2, 3, 4, 5, 0])
        try history.redo()
        XCTAssertEqual(try displayed(history.current, offset: .zero), [1, 0, 3, 2, 5, 0])
        try state.reshapeSelection(to: Selection())
        XCTAssertNil(state.floating)
        XCTAssertEqual(try numbers(state.raster), before)
    }

    func testEraseFloatingSelectionAndUndo() throws {
        let raster = try numberedRaster()
        let path = CGPath(rect: CGRect(x: 0, y: 0, width: 1, height: 1), transform: nil)
        let offset = CGPoint(x: 1, y: 0)
        let moved = Selection(path: path).moved(by: offset)
        let pixels = FloatingPixels(original: raster, source: path, offset: offset)
        var state = CanvasState(raster: try raster.cutting(path), selection: moved, floating: pixels)
        var history = EditHistory(raster)
        history.record("Move Selected Pixels", state)
        try state.eraseSelection()
        history.record("Erase Selection", state)
        XCTAssertNil(state.floating)
        XCTAssertEqual(try numbers(state.raster), [0, 0, 3, 4, 5, 6])
        try history.undo()
        XCTAssertEqual(history.current.floating?.offset, offset)
        XCTAssertEqual(try numbers(history.current.raster), [0, 2, 3, 4, 5, 6])
        try history.redo()
        XCTAssertNil(history.current.floating)
    }

    func testNewImageSettings() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var settings = NewImageSettings(defaults: defaults)
        XCTAssertEqual(settings.size, CGSize(width: 1200, height: 900))
        XCTAssertEqual(settings.depth, .rgb)
        XCTAssertEqual(settings.preset, .sRGB)
        XCTAssertEqual(settings.background, .white)

        settings.width = "17"
        settings.height = "23"
        settings.depth = .rgba
        settings.preset = .displayP3
        settings.background = .transparent
        let raster = try settings.create(defaults: defaults)
        XCTAssertEqual(raster.bounds.size, CGSize(width: 17, height: 23))
        XCTAssertTrue(raster.matches(.displayP3))
        XCTAssertEqual(raster.bitDepth, .rgba)
        XCTAssertEqual(raster.dpi, DPI())
        XCTAssertEqual(try alpha(raster, x: 16, y: 22), 0)

        settings.depth = .rgb
        XCTAssertEqual(settings.background, .white)
        for invalid in ["", "0", "-1", "1.5", "1000000000000"] {
            settings.width = invalid
            XCTAssertThrowsError(try settings.create(defaults: defaults))
        }
        let restored = NewImageSettings(defaults: defaults)
        XCTAssertEqual(restored.size, raster.bounds.size)
        XCTAssertEqual(restored.depth, .rgba)
        XCTAssertEqual(restored.preset, .displayP3)
        XCTAssertEqual(restored.background, .transparent)
    }

    func testNewImageOpaqueBackgrounds() throws {
        for depth in BitDepth.allCases {
            for color in [NewImageSettings.Background.white, .black] {
                let raster = try Raster(size: CGSize(width: 1, height: 1), depth: depth,
                                        preset: .adobeRGB, background: color)
                XCTAssertEqual(raster.bitDepth, depth)
                XCTAssertTrue(raster.matches(.adobeRGB))
                let data = try XCTUnwrap(raster.image.dataProvider?.data)
                let pixel = Array(UnsafeBufferPointer(start: CFDataGetBytePtr(data), count: 4))
                XCTAssertEqual(pixel, color == .white ? [255, 255, 255, 255] : [0, 0, 0, 255])
            }
        }
    }

    func testSelectionNudgesGroupByLastKeypress() throws {
        let raster = try numberedRaster()
        var history = EditHistory(raster)
        let right = CGPoint(x: 1, y: 0)
        try history.nudge(by: right, pixels: true, secondaryColor: .white, at: 0)
        XCTAssertNil(history.undoName)
        var state = history.current
        try state.invertSelection()
        history.record("Select All", state, changesImage: false)

        try history.nudge(by: right, pixels: false, secondaryColor: .white, at: 1)
        try history.nudge(by: CGPoint(x: 0, y: -10), pixels: false, secondaryColor: .white, at: 1.75)
        try history.nudge(by: right, pixels: false, secondaryColor: .white, at: 2.5)
        let grouped = history.current.selection
        XCTAssertEqual(grouped.bounds.origin, CGPoint(x: 2, y: -10))
        XCTAssertTrue(history.current.raster.image === raster.image)
        XCTAssertNil(history.current.floating)
        XCTAssertFalse(history.isModified)
        XCTAssertEqual(history.undoName, "Move Selection")

        try history.nudge(by: right, pixels: false, secondaryColor: .white, at: 3.5)
        try history.undo()
        XCTAssertEqual(history.current.selection, grouped)
        try history.undo()
        XCTAssertEqual(history.current.selection, state.selection)
        try history.redo()
        XCTAssertEqual(history.current.selection, grouped)
        try history.nudge(by: right, pixels: false, secondaryColor: .white, at: 3.6)
        try history.undo()
        XCTAssertEqual(history.current.selection, grouped)
    }

    func testPixelNudgesRestoreOriginalStateAndSavedCheckpoint() throws {
        let raster = try numberedRaster()
        var history = EditHistory(raster)
        var state = history.current
        state.selection = Selection().selecting(from: .zero, to: .zero, within: raster.bounds, operation: .replace)
        history.record("Rectangle Select", state, changesImage: false)
        let right = CGPoint(x: 1, y: 0)
        try history.nudge(by: right, pixels: true, secondaryColor: .white, at: 1)
        let cut = history.current.raster.image
        XCTAssertEqual(try displayed(history.current), [0, 1, 3, 4, 5, 6])
        try history.nudge(by: right, pixels: true, secondaryColor: .white, at: 1.1)
        XCTAssertTrue(history.current.raster.image === cut)
        XCTAssertEqual(try displayed(history.current), [0, 2, 1, 4, 5, 6])
        XCTAssertTrue(history.isModified)
        XCTAssertEqual(history.undoName, "Move Selected Pixels")
        try history.nudge(by: CGPoint(x: -2, y: 0), pixels: true, secondaryColor: .white, at: 1.2)
        XCTAssertEqual(history.undoName, "Rectangle Select")
        XCTAssertNil(history.redoName)
        XCTAssertNil(history.current.floating)
        XCTAssertTrue(history.current.raster.image === raster.image)
        XCTAssertFalse(history.isModified)

        try history.nudge(by: right, pixels: true, secondaryColor: .white, at: 2)
        history.endNudging()
        history.savedRevision = history.current.revision
        try history.nudge(by: right, pixels: true, secondaryColor: .white, at: 2.1)
        try history.nudge(by: right, pixels: true, secondaryColor: .white, at: 2.2)
        XCTAssertTrue(history.isModified)
        try history.undo()
        XCTAssertFalse(history.isModified)
        XCTAssertEqual(history.current.floating?.offset, right)
        try history.redo()
        XCTAssertEqual(history.current.floating?.offset, CGPoint(x: 3, y: 0))
    }

    func testNudgingFloatingSelectionAndMouseMoveBoundary() throws {
        let state = try floatingTopRow()
        var history = EditHistory(state.raster)
        history.record("Move Selected Pixels", state)
        let right = CGPoint(x: 1, y: 0)
        try history.nudge(by: right, pixels: false, secondaryColor: .white, at: 1)
        XCTAssertNil(history.current.floating)
        XCTAssertEqual(try displayed(history.current), try displayed(state))
        try history.nudge(by: CGPoint(x: -1, y: 0), pixels: false, secondaryColor: .white, at: 1.1)
        XCTAssertNotNil(history.current.floating)
        XCTAssertEqual(history.current.selection, state.selection)
        try history.nudge(by: right, pixels: true, secondaryColor: .white, at: 1.2)
        XCTAssertEqual(try displayed(history.current), [0, 0, 0, 1, 2, 3])
        history.record("Move Selected Pixels", state)
        try history.nudge(by: right, pixels: true, secondaryColor: .white, at: 1.3)
        try history.undo()
        XCTAssertEqual(history.current.selection, state.selection)
        try history.undo()
        XCTAssertEqual(history.current.selection, state.selection.moved(by: right))
    }

    func testSavedCheckpointIgnoresSelectionEdits() throws {
        let raster = try numberedRaster()
        var history = EditHistory(raster)
        XCTAssertFalse(history.isModified)
        var state = history.current
        state.selection = Selection(path: CGPath(rect: raster.bounds, transform: nil))
        history.record("Select All", state, changesImage: false)
        XCTAssertFalse(history.isModified)
        try state.transform(.rotateRight)
        history.record("Rotate Right", state)
        XCTAssertTrue(history.isModified)
        history.savedRevision = history.current.revision
        try state.invertSelection()
        history.record("Invert Selection", state, changesImage: false)
        XCTAssertFalse(history.isModified)
        try state.transform(.flipHorizontal)
        history.record("Flip Horizontal", state)
        XCTAssertTrue(history.isModified)
        try history.undo()
        XCTAssertFalse(history.isModified)
        try history.undo()
        XCTAssertFalse(history.isModified)
        try history.undo()
        XCTAssertTrue(history.isModified)
        try history.redo()
        XCTAssertFalse(history.isModified)
        try history.undo()
        history.record("Flip Vertical", state)
        XCTAssertTrue(history.isModified)
        XCTAssertNil(history.redoName)
    }

    func testClipboardAndSaveCompletingAfterAnotherEdit() throws {
        var history = EditHistory(try numberedRaster(), saved: false)
        XCTAssertTrue(history.isModified)
        let saving = history.current.revision
        var next = history.current
        try next.transform(.rotateLeft)
        history.record("Rotate Left", next)
        history.savedRevision = saving
        XCTAssertTrue(history.isModified)
        try history.undo()
        XCTAssertFalse(history.isModified)
        try history.redo()
        XCTAssertTrue(history.isModified)
    }

    func testDPISaveAndClipboardRoundTrip() throws {
        let dpi = DPI(x: 144, y: 143.25)
        var state = CanvasState(raster: try Raster(numberedRaster().image, dpi: dpi))
        for format in SaveFormat.allCases {
            let options = SaveOptions(format: format, quality: format == .png ? nil : 90)
            let data = try options.encode(state)
            let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
            XCTAssertEqual(try Raster(source: source).dpi, dpi, format.rawValue)
        }
        XCTAssertEqual(try copiedImage(state).dpi, dpi)
        try state.paste(numberedRaster(), at: CGPoint(x: 1, y: 0))
        XCTAssertEqual(try copiedImage(state).dpi, dpi)
        try state.commitPixels()
        XCTAssertEqual(state.raster.dpi, dpi)
    }

    func testDPIEditingAndUndo() throws {
        let image = try numberedRaster().image
        let dpi = DPI(x: 144, y: 300)
        XCTAssertEqual(try Raster(image).dpi, DPI(x: 72, y: 72))
        XCTAssertEqual(try Raster(image, orientation: 6, dpi: dpi).dpi, DPI(x: 300, y: 144))
        var state = CanvasState(raster: try Raster(image, dpi: dpi))
        try state.transform(.rotateRight)
        XCTAssertEqual(state.raster.dpi, DPI(x: 300, y: 144))
        try state.transform(.rotateLeft)
        try state.transform(.flipVertical)
        try state.resizeCanvas(to: CGSize(width: 12, height: 10), anchor: .center)
        state.selection = Selection(path: CGPath(rect: CGRect(x: 1, y: 2, width: 6, height: 6), transform: nil))
        try state.crop()
        try state.convert(to: .rgb)
        state.raster = try state.raster.converted(to: .sRGB)
        XCTAssertEqual(state.raster.dpi, dpi)
        for method in ResizeMethod.allCases {
            var history = EditHistory(state.raster)
            var resized = state
            try resized.resize(to: CGSize(width: 3, height: 3), method: method)
            history.record("Resize", resized)
            XCTAssertEqual(history.current.raster.dpi, DPI(x: 72, y: 72))
            try history.undo()
            XCTAssertEqual(history.current.raster.dpi, dpi)
            try history.redo()
            XCTAssertEqual(history.current.raster.dpi, DPI(x: 72, y: 72))
        }
    }

    func testImageFileTracksExternalChangesAndAtomicSaves() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let options = SaveOptions(format: .png, quality: nil)
        let data = try options.encode(CanvasState(raster: numberedRaster()))
        try data.write(to: url)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let opened = ImageFile(url: url, source: source)
        XCTAssertNotNil(opened.stamp)
        XCTAssertEqual(opened.stamp, FileStamp(url))

        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 100)], ofItemAtPath: url.path)
        let modified = try XCTUnwrap(FileStamp(url))
        XCTAssertNotEqual(opened.stamp, modified)
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 100)], ofItemAtPath: url.path)
        XCTAssertNotEqual(modified, FileStamp(url))

        let saved = ImageFile(url: url, options: options)
        XCTAssertEqual(saved.stamp, FileStamp(url))
        try FileManager.default.removeItem(at: url)
        XCTAssertNotEqual(saved.stamp, FileStamp(url))
    }

    func testPNGOverwriteWarningsUseOriginalFramesAndDepth() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        func openPNG(bits: Int, frames: Int) throws -> ImageFile {
            let data = NSMutableData()
            let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.png" as CFString, frames, nil))
            let info = CGImageAlphaInfo.premultipliedLast.rawValue | (bits == 16 ? CGBitmapInfo.byteOrder16Little.rawValue : 0)
            let context = try XCTUnwrap(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: bits,
                                                  bytesPerRow: 0, space: Preset.sRGB.space, bitmapInfo: info))
            for index in 0..<frames {
                context.setFillColor(red: CGFloat(index), green: 0.1, blue: 0.2, alpha: 1)
                context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
                let delay = [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGDelayTime: 0.1]]
                CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), frames > 1 ? delay as CFDictionary : nil)
            }
            XCTAssertTrue(CGImageDestinationFinalize(destination))
            return ImageFile(url: url, source: try XCTUnwrap(CGImageSourceCreateWithData(data, nil)))
        }
        XCTAssertTrue(try openPNG(bits: 8, frames: 1).sourceWarnings.isEmpty)
        let animated = try openPNG(bits: 8, frames: 2)
        XCTAssertEqual(animated.sourceWarnings.count, 1)
        XCTAssertTrue(animated.sourceWarnings[0].contains("2 frames"))
        let deep = try openPNG(bits: 16, frames: 1)
        XCTAssertEqual(deep.sourceWarnings.count, 1)
        XCTAssertTrue(deep.sourceWarnings[0].contains("16 to 8"))
        let saved = ImageFile(url: url, options: SaveOptions(format: .png, quality: nil))
        XCTAssertTrue(saved.sourceWarnings.isEmpty)
    }

    func testSaveRoutingAndDocumentQuality() throws {
        let state = CanvasState(raster: try numberedRaster())
        let url = URL(fileURLWithPath: "/tmp/test.image")
        for format in SaveFormat.allCases {
            let options = SaveOptions(format: format, quality: format == .png ? nil : 74)
            let data = try options.encode(state)
            let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
            let opened = ImageFile(url: url, source: source)
            XCTAssertEqual(opened.format, format)
            XCTAssertEqual(opened.directSave, format == .png ? options : nil)
            XCTAssertEqual(ImageFile(url: url, options: options).directSave, options)
        }

        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.tiff" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, state.raster.image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let tiff = ImageFile(url: url, source: try XCTUnwrap(CGImageSourceCreateWithData(data, nil)))
        XCTAssertNil(tiff.format)
        XCTAssertNil(tiff.directSave)
    }

    func testSaveKeepsWorkingPixelsAndIncludesOnlyVisibleFloat() throws {
        let state = try floatingTopRow()
        let data = try SaveOptions(format: .png, quality: nil).encode(state)
        let saved = try Raster(source: XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil)))
        XCTAssertEqual(saved.bounds, state.raster.bounds)
        XCTAssertEqual(saved.profileName, state.raster.profileName)
        XCTAssertEqual(try numbers(saved), [0, 0, 0, 2, 3, 6])
        XCTAssertEqual(try alpha(saved, x: 0, y: 0), 0)
        XCTAssertEqual(state.floating?.offset, CGPoint(x: -1, y: 1))
        XCTAssertEqual(try displayed(state, offset: .zero), [1, 2, 3, 4, 5, 6])
    }

    func testSaveAlphaAndJPEGBackground() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 128, height: 64, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: Preset.displayP3.space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 0, alpha: 0.5))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        var state = CanvasState(raster: try Raster(XCTUnwrap(context.makeImage())))
        for format in SaveFormat.allCases {
            let options = SaveOptions(format: format, quality: format == .png ? nil : 90)
            let data = try options.encode(state)
            let saved = try Raster(source: XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil)))
            XCTAssertEqual(saved.bitDepth, format == .jpeg ? .rgb : .rgba)
            XCTAssertEqual(saved.bounds, state.raster.bounds)
            if format == .jpeg {
                let red = try numbers(saved)
                XCTAssertEqual(Int(red[32]), 127, accuracy: 3)
                XCTAssertEqual(Int(red[96]), 255, accuracy: 3)
            } else {
                XCTAssertEqual(Int(try alpha(saved, x: 32, y: 0)), 128, accuracy: 3)
                XCTAssertEqual(Int(try alpha(saved, x: 96, y: 0)), 0, accuracy: 3)
            }
        }
        try state.convert(to: .rgb)
        for format in [SaveFormat.png, .heic] {
            let data = try SaveOptions(format: format, quality: format == .png ? nil : 90).encode(state)
            let saved = try Raster(source: XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil)))
            XCTAssertEqual(saved.bitDepth, .rgb)
        }
    }

    private func copiedImage(_ state: CanvasState) throws -> Raster {
        let data = try state.clipboardPNG()
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let copy = try Raster(source: source)
        XCTAssertEqual(copy.bitDepth, .rgba)
        // Image I/O can rewrite ICC metadata, so compare colorants, tone curves and white point.
        func profile(_ raster: Raster) throws -> ColorSyncProfile {
            let data = try XCTUnwrap(raster.image.colorSpace?.copyICCData())
            return try XCTUnwrap(ColorSyncProfileCreate(data, nil)?.takeRetainedValue())
        }
        let original = try profile(state.raster)
        let decoded = try profile(copy)
        for tag in ["rXYZ", "gXYZ", "bXYZ", "rTRC", "gTRC", "bTRC", "wtpt"] {
            let expected = try XCTUnwrap(ColorSyncProfileCopyTag(original, tag as CFString)?.takeRetainedValue())
            let actual = try XCTUnwrap(ColorSyncProfileCopyTag(decoded, tag as CFString)?.takeRetainedValue())
            XCTAssertEqual(actual as Data, expected as Data, tag)
        }
        return copy
    }

    private func alpha(_ raster: Raster, x: Int, y: Int) throws -> UInt8 {
        let data = try XCTUnwrap(raster.image.dataProvider?.data)
        return CFDataGetBytePtr(data)![y * raster.image.bytesPerRow + x * 4 + 3]
    }

    func testCopyWholeOpaqueImageAndIrregularSelection() throws {
        var state = CanvasState(raster: try numberedRaster())
        try state.convert(to: .rgb)
        XCTAssertEqual(try numbers(copiedImage(state)), [1, 2, 3, 4, 5, 6])
        let bounds = state.raster.bounds
        let corner = CGPoint(x: 1, y: 1)
        state.selection = Selection().selecting(from: CGPoint(x: 1, y: 0), to: CGPoint(x: 2, y: 1),
                                                 within: bounds, operation: .replace)
            .selecting(from: corner, to: corner, within: bounds, operation: .subtract)
        let copy = try copiedImage(state)
        XCTAssertEqual(copy.bounds.size, CGSize(width: 2, height: 2))
        XCTAssertEqual(try numbers(copy), [2, 3, 0, 6])
        XCTAssertEqual(try alpha(copy, x: 0, y: 1), 0)
        XCTAssertEqual(try alpha(copy, x: 1, y: 1), 255)
        XCTAssertEqual(state.raster.bitDepth, .rgb)
        XCTAssertNil(state.floating)
    }

    func testCutSelectionAndUndo() throws {
        for depth in BitDepth.allCases {
            let raster = try Raster(size: CGSize(width: 3, height: 1), depth: depth, preset: .sRGB, background: .white)
            var history = EditHistory(raster)
            XCTAssertFalse(history.current.canCut)
            var state = history.current
            let rect = CGRect(x: 1, y: 0, width: 1, height: 1)
            state.selection = Selection(path: CGPath(rect: rect, transform: nil))
            history.record("Select", state, changesImage: false)
            XCTAssertTrue(state.canCut)
            try state.cutSelection(secondaryColor: .black)
            history.record("Cut", state, affectedBounds: rect)
            XCTAssertEqual(history.undoName, "Cut")
            XCTAssertTrue(state.selection.isEmpty)
            XCTAssertEqual(try numbers(state.raster), [255, 0, 255])
            XCTAssertEqual(try alpha(state.raster, x: 1, y: 0), depth == .rgb ? 255 : 0)
            try history.undo()
            XCTAssertEqual(history.current.selection.bounds, rect)
            XCTAssertEqual(try numbers(history.current.raster), [255, 255, 255])
            XCTAssertFalse(history.isModified)
            try history.redo()
            XCTAssertFalse(history.current.canCut)
            XCTAssertEqual(try numbers(history.current.raster), [255, 0, 255])
        }
    }

    func testCutOffCanvasFloatingPixels() throws {
        var state = try floatingTopRow()
        state.floating?.offset = CGPoint(x: -1, y: 3)
        state.selection = state.selection.moved(by: CGPoint(x: 0, y: 2))
        XCTAssertFalse(state.canErase)
        XCTAssertTrue(state.canCut)
        XCTAssertEqual(try numbers(copiedImage(state)), [1, 2, 3])
        let before = state.raster.image
        try state.cutSelection(secondaryColor: .white)
        XCTAssertNil(state.floating)
        XCTAssertTrue(state.selection.isEmpty)
        XCTAssertTrue(state.raster.image === before)
    }

    func testCopyBeyondCanvasWithAndWithoutFloatingPixels() throws {
        var state = try floatingTopRow()
        let copy = try copiedImage(state)
        XCTAssertEqual(try numbers(copy), [1, 2, 3])
        XCTAssertEqual(state.floating?.offset, CGPoint(x: -1, y: 1))
        try state.commitPixels()
        let clipped = try copiedImage(state)
        XCTAssertEqual(try numbers(clipped), [0, 2, 3])
        XCTAssertEqual(try alpha(clipped, x: 0, y: 0), 0)
        state.selection = state.selection.moved(by: CGPoint(x: 10, y: 10))
        let outside = try copiedImage(state)
        XCTAssertEqual(outside.bounds.size, CGSize(width: 3, height: 1))
        XCTAssertEqual(try alpha(outside, x: 1, y: 0), 0)
    }

    func testCopyPastedTransparencyExcludesCanvas() throws {
        var state = CanvasState(raster: try numberedRaster().converted(to: .adobeRGB))
        try state.convert(to: .rgb)
        let source = try state.raster.cropped(to: CGRect(x: 0, y: 0, width: 1, height: 1))
        let transparent = try source.converted(to: .rgba, floating: nil)
            .resizedCanvas(to: CGSize(width: 2, height: 1), anchor: .right)
        try state.paste(transparent, at: CGPoint(x: 1, y: 1))
        let copy = try copiedImage(state)
        XCTAssertEqual(try alpha(copy, x: 0, y: 0), 0)
        XCTAssertEqual(try alpha(copy, x: 1, y: 0), 255)
        XCTAssertEqual(try alpha(state.raster, x: 1, y: 1), 255)
    }

    func testPasteOriginTracksViewportAndClampsEachAxis() {
        var view = Viewport()
        view.size = CGSize(width: 200, height: 100)
        view.fit(CGRect(x: 0, y: 0, width: 1000, height: 500))
        let size = CGSize(width: 150, height: 80)
        XCTAssertEqual(view.pasteOrigin(for: size), .zero)
        view.magnify(5, at: .zero)
        view.pan(x: -500.2, y: -250.6)
        XCTAssertEqual(view.pasteOrigin(for: size), CGPoint(x: 501, y: 251))
        XCTAssertEqual(view.pasteOrigin(for: CGSize(width: 1200, height: 50)), CGPoint(x: 0, y: 251))
        XCTAssertEqual(view.pasteOrigin(for: CGSize(width: 30, height: 600)), CGPoint(x: 501, y: 0))
        view.pan(x: -1000, y: -500)
        XCTAssertEqual(view.pasteOrigin(for: size), CGPoint(x: 850, y: 420))
        view.pan(x: 1000, y: 500)
        XCTAssertEqual(view.pasteOrigin(for: size), .zero)
    }

    func testOversizedPasteKeepsHiddenPixelsAndRestoresPreviousFloat() throws {
        var state = try floatingTopRow()
        let old = state
        var history = EditHistory(state.raster)
        history.record("Move Selected Pixels", old)
        let large = try numberedRaster().resizedCanvas(to: CGSize(width: 5, height: 3), anchor: .bottomRight)
        try state.paste(large, at: .zero)
        history.record("Paste", state)
        XCTAssertEqual(history.undoName, "Paste")
        XCTAssertEqual(state.selection.bounds, large.bounds)
        XCTAssertEqual(try numbers(state.raster), try displayed(old))
        XCTAssertEqual(try displayed(state), [0, 0, 0, 2, 3, 1])
        let offset = CGPoint(x: -2, y: -1)
        XCTAssertEqual(try displayed(state, offset: offset), [1, 2, 3, 4, 5, 6])
        try history.undo()
        XCTAssertEqual(history.current.selection, old.selection)
        XCTAssertEqual(try displayed(history.current, offset: .zero), [1, 2, 3, 4, 5, 6])
        try history.redo()
        XCTAssertEqual(try displayed(history.current, offset: offset), [1, 2, 3, 4, 5, 6])
    }

    func testTransparentPasteOnOpaqueCanvas() throws {
        var state = CanvasState(raster: try numberedRaster())
        try state.convert(to: .rgb)
        let context = try XCTUnwrap(CGContext(data: nil, width: 2, height: 1, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: Preset.sRGB.space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(try XCTUnwrap(CGColor(colorSpace: Preset.sRGB.space, components: [1, 0, 0, 0.5])))
        context.fill(CGRect(x: 1, y: 0, width: 1, height: 1))
        let paste = try Raster(XCTUnwrap(context.makeImage()))
        let converted = try paste.converted(to: .displayP3)
        let red = try numbers(converted)[1]
        XCTAssertLessThan(red, 128)
        try state.paste(paste, at: CGPoint(x: 1, y: 1))
        XCTAssertEqual(state.selection.bounds, CGRect(x: 1, y: 1, width: 2, height: 1))
        XCTAssertEqual(try numbers(state.raster), [1, 2, 3, 4, 5, 6])
        XCTAssertEqual(try displayed(state, offset: .zero), [1, red + 1, 3, 4, 5, 6])
        try state.commitPixels()
        XCTAssertEqual(state.raster.bitDepth, .rgb)
        XCTAssertEqual(state.raster.profileName, "Display P3")
        XCTAssertEqual(try numbers(state.raster), [1, 2, 3, 4, 5, red + 3])
    }

    func testCanvasSizeAnchors() throws {
        let raster = try numberedRaster()
        let size = CGSize(width: 5, height: 4)
        let settings = ResizeSettings(raster.bounds.size, mode: .canvas)
        XCTAssertEqual(settings.anchor, .center)
        XCTAssertFalse(settings.keepAspectRatio)
        let anchors: [[CanvasAnchor]] = [
            [.topLeft, .top, .topRight], [.left, .center, .right], [.bottomLeft, .bottom, .bottomRight]
        ]
        for (y, row) in anchors.enumerated() {
            for (x, anchor) in row.enumerated() {
                let expanded = try raster.resizedCanvas(to: size, anchor: anchor)
                XCTAssertEqual(expanded.profileName, raster.profileName)
                XCTAssertTrue(expanded.hasAlpha)
                var expected = [UInt8](repeating: 0, count: 20)
                let start = y * 5 + x
                expected[start...start + 2] = [1, 2, 3]
                expected[start + 5...start + 7] = [4, 5, 6]
                XCTAssertEqual(try numbers(expanded), expected, anchor.rawValue)
                let restored = try expanded.resizedCanvas(to: raster.bounds.size, anchor: anchor)
                XCTAssertEqual(try numbers(restored), [1, 2, 3, 4, 5, 6])
            }
        }
        let mixed = try raster.resizedCanvas(to: CGSize(width: 2, height: 3), anchor: .center)
        XCTAssertEqual(try numbers(mixed), [1, 2, 4, 5, 0, 0])
        let data = try XCTUnwrap(mixed.image.dataProvider?.data)
        XCTAssertEqual(CFDataGetBytePtr(data)![2 * mixed.image.bytesPerRow + 3], 0)
    }

    func testCanvasSizeOpaqueFill() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: Preset.sRGB.space,
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor.black)
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        let source = try Raster(XCTUnwrap(context.makeImage()))
        let expanded = try source.resizedCanvas(to: CGSize(width: 2, height: 2), anchor: .bottomRight)
        XCTAssertFalse(expanded.hasAlpha)
        XCTAssertEqual(try numbers(expanded), [255, 255, 255, 0])
    }

    func testCanvasSizeUndoRestoresFloatingPixels() throws {
        var state = try floatingTopRow()
        var history = EditHistory(state.raster)
        history.record("Move Selected Pixels", state)
        let selection = state.selection
        try state.resizeCanvas(to: CGSize(width: 4, height: 2), anchor: .right)
        history.record("Canvas Size", state)
        XCTAssertEqual(history.undoName, "Canvas Size")
        XCTAssertTrue(state.selection.isEmpty)
        XCTAssertNil(state.floating)
        XCTAssertEqual(try numbers(state.raster), [0, 0, 0, 0, 0, 2, 3, 6])
        try history.undo()
        XCTAssertEqual(history.current.selection, selection)
        XCTAssertEqual(try displayed(history.current, offset: .zero), [1, 2, 3, 4, 5, 6])
        try history.redo()
        XCTAssertEqual(try numbers(history.current.raster), [0, 0, 0, 0, 0, 2, 3, 6])
    }

    func testImportSizeUsesCanvasMemoryLimit() throws {
        let width = 4096
        let height = Int(ProcessInfo.processInfo.physicalMemory) / 4 / 4 / width
        try Raster.checkImportSize(width: width, height: height)
        XCTAssertThrowsError(try Raster.checkImportSize(width: width, height: height + 1)) { error in
            XCTAssertEqual((error as? CocoaError)?.code, .fileReadTooLarge)
        }
    }

    func testResizeSettings() {
        var settings = ResizeSettings(CGSize(width: 800, height: 600))
        XCTAssertEqual(settings.method, .bicubic)
        settings.set(.width, to: "400")
        XCTAssertEqual(settings.height, "300")
        settings.changeUnit(to: .percent)
        XCTAssertEqual(settings.width, "50")
        settings.set(.height, to: "12.5")
        XCTAssertEqual(settings.target, CGSize(width: 100, height: 75))
        settings.keepAspectRatio = false
        settings.set(.width, to: "200")
        settings.changeUnit(to: .pixels)
        XCTAssertEqual(settings.target, CGSize(width: 1600, height: 75))
        settings.set(.height, to: "150")
        settings.keepAspectRatio = true
        XCTAssertEqual(settings.width, "200")
        settings.set(.width, to: "999999999999999999999999")
        XCTAssertTrue(settings.tooLarge)
        for invalid in ["", "0", "1.5", "-1", "abc"] {
            settings.set(.width, to: invalid)
            XCTAssertNil(settings.target)
        }
    }

    func testResizeResult() {
        var settings = ResizeSettings(CGSize(width: 1000, height: 1000))
        XCTAssertEqual(settings.result, "100.0 x 100.0 percent · 1.00MP")
        settings.set(.width, to: "500")
        XCTAssertEqual(settings.result, "50.0 x 50.0 percent · 0.25MP")
        settings.changeUnit(to: .percent)
        XCTAssertEqual(settings.result, "500 x 500 pixels · 0.25MP")
        settings.keepAspectRatio = false
        settings.set(.width, to: "0.36")
        XCTAssertEqual(settings.result, "4 x 500 pixels · 0.00MP")
        settings.changeUnit(to: .pixels)
        XCTAssertEqual(settings.result, "0.4 x 50.0 percent · 0.00MP")
        settings.set(.height, to: "")
        XCTAssertEqual(settings.result, "—")
    }

    func testResizeUnitRoundTripPreservesFractionalPercentage() {
        var settings = ResizeSettings(CGSize(width: 4, height: 3))
        settings.changeUnit(to: .percent)
        settings.set(.width, to: "37.5")
        settings.changeUnit(to: .pixels)
        XCTAssertEqual(settings.target, CGSize(width: 2, height: 1))
        settings.changeUnit(to: .percent)
        XCTAssertEqual(settings.width, "37.5")
        XCTAssertEqual(settings.target, CGSize(width: 2, height: 1))
    }

    func testResizeInLinearLight() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: Preset.sRGB.space,
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor.white)
        for x in stride(from: 0, to: 64, by: 2) {
            context.fill(CGRect(x: x, y: 0, width: 1, height: 64))
        }
        let raster = try Raster(XCTUnwrap(context.makeImage()))
        for method in [ResizeMethod.bicubic, .bilinear, .lanczos] {
            let result = try raster.resized(to: CGSize(width: 32, height: 96), method: method)
            XCTAssertEqual(result.bounds.size, CGSize(width: 32, height: 96))
            XCTAssertFalse(result.hasAlpha)
            let sample = try numbers(result)[48 * 32 + 16]
            XCTAssertEqual(Int(sample), 188, accuracy: 1, method.rawValue)
            let bytes = try XCTUnwrap(result.image.dataProvider?.data) as Data
            XCTAssertEqual(bytes[3], 255, method.rawValue)
        }
    }

    func testCropToFloatingSelectionBoundsAndUndo() throws {
        let raster = try numberedRaster()
        let first = Selection().selecting(from: .zero, to: .zero, within: raster.bounds, operation: .replace)
        let right = CGPoint(x: 2, y: 0)
        let source = first.selecting(from: right, to: right, within: raster.bounds, operation: .add)
        let offset = CGPoint(x: 0, y: 1)
        let moved = source.moved(by: offset)
        let pixels = FloatingPixels(original: raster, source: source.path, offset: offset)
        var history = EditHistory(raster)
        history.record("Move Selected Pixels", CanvasState(raster: try raster.cutting(source.path),
                                                          selection: moved, floating: pixels))
        var cropped = history.current
        try cropped.crop()
        history.record("Crop", cropped)
        XCTAssertEqual(cropped.raster.bounds.size, CGSize(width: 3, height: 1))
        XCTAssertEqual(try numbers(cropped.raster), [1, 5, 3])
        XCTAssertEqual(cropped.raster.profileName, "Display P3")
        XCTAssertTrue(cropped.selection.isEmpty)
        XCTAssertNil(cropped.floating)
        try history.undo()
        XCTAssertEqual(history.current.raster.bounds, raster.bounds)
        XCTAssertEqual(history.current.selection, moved)
        XCTAssertEqual(history.current.floating?.offset, offset)
        try history.redo()
        XCTAssertEqual(try numbers(history.current.raster), [1, 5, 3])
    }

    func testResizeAndUndo() throws {
        let raster = try numberedRaster()
        var history = EditHistory(raster)
        let selection = Selection(path: CGPath(rect: raster.bounds, transform: nil))
        history.record("Select All", CanvasState(raster: raster, selection: selection))
        var next = history.current
        try next.resize(to: CGSize(width: 6, height: 2), method: .nearest)
        history.record("Resize", next)
        XCTAssertTrue(history.current.selection.isEmpty)
        XCTAssertEqual(try numbers(next.raster), [1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6])
        try history.undo()
        XCTAssertTrue(history.current.raster.image === raster.image)
        XCTAssertEqual(history.current.selection, selection)
        try history.redo()
        XCTAssertEqual(history.current.raster.bounds.size, CGSize(width: 6, height: 2))
        for method in ResizeMethod.allCases {
            let result = try raster.resized(to: CGSize(width: 7, height: 5), method: method)
            XCTAssertEqual(result.profileName, "Display P3")
            XCTAssertTrue(result.hasAlpha)
        }
    }

    func testImageTransforms() throws {
        let raster = try numberedRaster()
        XCTAssertEqual(try numbers(raster.transformed(by: .rotateRight)), [4, 1, 5, 2, 6, 3])
        XCTAssertEqual(try numbers(raster.transformed(by: .rotateLeft)), [3, 6, 2, 5, 1, 4])
        XCTAssertEqual(try numbers(raster.transformed(by: .flipHorizontal)), [3, 2, 1, 6, 5, 4])
        XCTAssertEqual(try numbers(raster.transformed(by: .flipVertical)), [4, 5, 6, 1, 2, 3])
    }

    func testUndoRotationRestoresFloatingSelection() throws {
        let raster = try numberedRaster()
        var history = EditHistory(raster)
        let source = Selection().selecting(from: .zero, to: .zero, within: raster.bounds, operation: .replace)
        history.record("Rectangle Select", CanvasState(raster: raster, selection: source))
        let offset = CGPoint(x: 1, y: 0)
        let moved = source.moved(by: offset)
        let pixels = FloatingPixels(original: raster, source: source.path, offset: offset)
        history.record("Move Selected Pixels", CanvasState(raster: try raster.cutting(source.path),
                                                          selection: moved, floating: pixels))
        var rotated = history.current
        try rotated.transform(.rotateRight)
        history.record("Rotate Right", rotated)
        XCTAssertEqual(history.undoName, "Rotate Right")
        XCTAssertTrue(history.current.selection.isEmpty)
        XCTAssertNil(history.current.floating)
        XCTAssertEqual(history.current.raster.profileName, "Display P3")
        XCTAssertEqual(try numbers(history.current.raster), [4, 0, 5, 1, 6, 3])

        try history.undo()
        XCTAssertEqual(history.undoName, "Move Selected Pixels")
        XCTAssertEqual(history.redoName, "Rotate Right")
        XCTAssertEqual(history.current.selection, moved)
        XCTAssertEqual(history.current.floating?.offset, offset)
        XCTAssertEqual(try numbers(history.current.raster), [0, 2, 3, 4, 5, 6])
        try history.redo()
        XCTAssertTrue(history.current.selection.isEmpty)
        XCTAssertEqual(try numbers(history.current.raster), [4, 0, 5, 1, 6, 3])
        try history.undo()
        try history.undo()
        XCTAssertEqual(history.current.selection, source)
        XCTAssertTrue(history.current.raster.image === raster.image)
        history.record("Clear Selection", CanvasState(raster: raster))
        XCTAssertNil(history.redoName)
    }

    func testBitDepthCompositesOverWhiteAndKeepsProfile() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 3, height: 1, bitsPerComponent: 8,
                                              bytesPerRow: 12, space: Preset.displayP3.space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let pixels: [UInt8] = [0, 0, 0, 0, 128, 0, 0, 128, 12, 34, 56, 255]
        pixels.withUnsafeBytes { context.data!.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        var state = CanvasState(raster: try Raster(XCTUnwrap(context.makeImage())))
        XCTAssertEqual(state.raster.bitDepth, .rgba)
        try state.convert(to: .rgb)
        XCTAssertEqual(state.raster.bitDepth, .rgb)
        XCTAssertEqual(state.raster.profileName, "Display P3")
        let opaque = state.raster.image
        let data = try XCTUnwrap(opaque.dataProvider?.data)
        XCTAssertEqual(Array((data as Data).prefix(12)), [255, 255, 255, 255, 255, 127, 127, 255, 12, 34, 56, 255])
        try state.convert(to: .rgba)
        XCTAssertEqual(state.raster.bitDepth, .rgba)
        XCTAssertTrue(state.raster.image === opaque)
    }

    func testBitDepthConversionWithFloatingSelectionAndUndo() throws {
        var state = try floatingTopRow()
        let selection = state.selection
        var history = EditHistory(state.raster)
        history.record("Move Selected Pixels", state)
        try state.convert(to: .rgb)
        history.record("Convert to 24bpp", state)
        XCTAssertNil(state.floating)
        XCTAssertEqual(state.selection, selection)
        XCTAssertEqual(try numbers(state.raster), [255, 255, 255, 2, 3, 6])
        try history.undo()
        XCTAssertEqual(history.current.raster.bitDepth, .rgba)
        XCTAssertEqual(try displayed(history.current, offset: .zero), [1, 2, 3, 4, 5, 6])
        try history.redo()
        XCTAssertEqual(history.current.raster.bitDepth, .rgb)

        let source = CGPath(rect: CGRect(x: 0, y: 1, width: 3, height: 1), transform: nil)
        let offset = CGPoint(x: -1, y: 0)
        state.floating = FloatingPixels(original: state.raster, source: source, offset: offset)
        state.raster = try state.raster.cutting(source)
        try state.convert(to: .rgba)
        XCTAssertEqual(state.floating?.offset, offset)
        XCTAssertEqual(state.selection, selection)
        XCTAssertEqual(try displayed(state, offset: .zero), [255, 255, 255, 2, 3, 6])
    }

    func testFloatingPixelsAndProfiles() throws {
        for alpha in [CGImageAlphaInfo.premultipliedLast, .noneSkipLast] {
            let context = try XCTUnwrap(CGContext(data: nil, width: 3, height: 2, bitsPerComponent: 8,
                                                  bytesPerRow: 0, space: Preset.displayP3.space,
                                                  bitmapInfo: alpha.rawValue))
            context.setFillColor(CGColor.black)
            context.fill(CGRect(x: 0, y: 0, width: 3, height: 2))
            context.setFillColor(try XCTUnwrap(CGColor(colorSpace: Preset.displayP3.space, components: [1, 0, 0, 1])))
            context.fill(CGRect(x: 0, y: 1, width: 1, height: 1))
            let original = try Raster(XCTUnwrap(context.makeImage()))
            XCTAssertEqual(original.profileName, "Display P3")
            XCTAssertEqual(try original.converted(to: .adobeRGB).profileName, "Adobe RGB")
            let path = CGPath(rect: CGRect(x: 0, y: 0, width: 1, height: 1), transform: nil)
            let base = try original.cutting(path)
            var pixels = FloatingPixels(original: original, source: path)
            pixels.offset = CGPoint(x: 1, y: 0)
            func pixel(_ raster: Raster, _ x: Int, _ y: Int) throws -> [UInt8] {
                let data = try XCTUnwrap(raster.image.dataProvider?.data)
                let start = raster.image.bytesPerRow * y + 4 * x
                return Array((data as Data)[start..<start + 4])
            }
            XCTAssertEqual(try pixel(base.merging(pixels), 1, 0), [255, 0, 0, 255])
            pixels.offset = CGPoint(x: 2, y: 1)
            let result = try base.merging(pixels)
            XCTAssertEqual(try pixel(result, 0, 0), original.hasAlpha ? [0, 0, 0, 0] : [255, 255, 255, 255])
            XCTAssertEqual(try pixel(result, 1, 0), [0, 0, 0, 255])
            XCTAssertEqual(try pixel(result, 2, 1), [255, 0, 0, 255])
        }
    }
}
