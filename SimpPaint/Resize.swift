import SwiftUI

enum ResizeMode: String, Identifiable {
    case image = "Resize", canvas = "Canvas Size"
    var id: Self { self }
}

enum CanvasAnchor: String, CaseIterable {
    case topLeft = "Top Left", top = "Top", topRight = "Top Right"
    case left = "Left", center = "Center", right = "Right"
    case bottomLeft = "Bottom Left", bottom = "Bottom", bottomRight = "Bottom Right"

    func origin(from original: CGSize, to target: CGSize) -> CGPoint {
        let index = Self.allCases.firstIndex(of: self)!
        // Leave any odd extra pixel on the right or bottom when centering.
        return CGPoint(x: Int(target.width - original.width) * (index % 3) / 2,
                       y: Int(target.height - original.height) * (index / 3) / 2)
    }
}

enum ResizeMethod: String, CaseIterable {
    case bicubic = "Bicubic", bilinear = "Bilinear", lanczos = "Lanczos", nearest = "Nearest Neighbor"
}

extension CGSize {
    var exceedsCanvasMemoryLimit: Bool {
        // Leave room for the source, filter intermediates, and undo history.
        width * height * 4 > CGFloat(ProcessInfo.processInfo.physicalMemory) / 4
    }
}

struct ResizeSettings {
    enum Unit: String, CaseIterable { case pixels = "Pixels", percent = "Percent" }
    enum Dimension { case width, height }

    let mode: ResizeMode
    let original: CGSize
    private(set) var width: String
    private(set) var height: String
    private(set) var unit = Unit.pixels
    private var lastEdited = Dimension.width
    private var alternateValues: (width: String, height: String)?
    var keepAspectRatio = true {
        didSet {
            if keepAspectRatio {
                alternateValues = nil
                linkDimensions()
            }
        }
    }
    var method = ResizeMethod.bicubic
    var anchor = CanvasAnchor.center

    init(_ size: CGSize, mode: ResizeMode = .image) {
        self.mode = mode
        keepAspectRatio = mode == .image
        original = size
        width = String(Int(size.width))
        height = String(Int(size.height))
    }

    private func value(_ text: String) -> CGFloat? {
        let separator = Locale.current.decimalSeparator ?? "."
        let normalized = text.replacingOccurrences(of: separator, with: ".")
        guard normalized.allSatisfy({ $0.isNumber || (unit == .percent && $0 == ".") }),
              let number = Double(normalized), number.isFinite, number > 0 else { return nil }
        return CGFloat(number)
    }

    var target: CGSize? {
        guard let w = value(width), let h = value(height) else { return nil }
        if unit == .pixels { return CGSize(width: w, height: h) }
        return CGSize(width: max(1, (original.width * w / 100).rounded()),
                      height: max(1, (original.height * h / 100).rounded()))
    }

    var result: String {
        guard let size = target, !tooLarge else { return "—" }
        let megapixels = String(format: "%.2fMP", size.width * size.height / 1_000_000)
        if unit == .percent {
            return "\(Int(size.width)) x \(Int(size.height)) pixels · \(megapixels)"
        }
        let percentages = String(format: "%.1f x %.1f", size.width * 100 / original.width,
                                 size.height * 100 / original.height)
        return "\(percentages) percent · \(megapixels)"
    }

    var tooLarge: Bool {
        target?.exceedsCanvasMemoryLimit == true
    }

    mutating func set(_ dimension: Dimension, to text: String) {
        alternateValues = nil
        lastEdited = dimension
        if dimension == .width { width = text } else { height = text }
        if keepAspectRatio { linkDimensions() }
    }

    private mutating func linkDimensions() {
        let fromWidth = lastEdited == .width
        let source = fromWidth ? width : height
        guard let number = value(source) else { return }
        let ratio = fromWidth ? original.height / original.width : original.width / original.height
        let linked = unit == .percent ? source : Self.format(max(1, (number * ratio).rounded()))
        if fromWidth { height = linked } else { width = linked }
    }

    private static func format(_ number: CGFloat) -> String {
        Double(number).formatted(.number.grouping(.never).precision(.fractionLength(0...6)))
    }

    mutating func changeUnit(to newUnit: Unit) {
        guard newUnit != unit, let size = target, !tooLarge else { return }
        // Preserve the user's exact percentages across a round trip through whole pixels.
        let previous = alternateValues
        alternateValues = (width, height)
        unit = newUnit
        if let previous {
            (width, height) = previous
        } else if unit == .pixels {
            width = Self.format(size.width)
            height = Self.format(size.height)
        } else {
            width = Self.format(size.width * 100 / original.width)
            height = Self.format(size.height * 100 / original.height)
            if keepAspectRatio {
                // The longer axis loses less precision when rounded to whole pixels.
                if original.width >= original.height { height = width } else { width = height }
            }
        }
    }
}

struct ResizeDialog: View {
    @Environment(\.dismiss) private var dismiss
    @State var settings: ResizeSettings
    let apply: (CGSize, ResizeSettings) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(settings.mode.rawValue).font(.headline)
            HStack(spacing: 10) {
                VStack(spacing: 8) {
                    dimensionField("Width:", .width)
                    dimensionField("Height:", .height)
                }
                Picker("Units", selection: Binding(get: { settings.unit }, set: { settings.changeUnit(to: $0) })) {
                    ForEach(ResizeSettings.Unit.allCases, id: \.self) { Text($0.rawValue) }
                }
                .labelsHidden()
                .frame(width: 112)
                .disabled(settings.target == nil || settings.tooLarge)
            }
            Toggle("Keep aspect ratio", isOn: $settings.keepAspectRatio)
                .padding(.leading, 66)
            HStack(spacing: 10) {
                if settings.mode == .canvas {
                    Text("Anchor:").frame(width: 56, alignment: .trailing)
                    anchorGrid
                } else {
                    Text("Method:").frame(width: 56, alignment: .trailing)
                    Picker("Method", selection: $settings.method) {
                        ForEach(ResizeMethod.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    .labelsHidden()
                }
            }
            HStack(spacing: 10) {
                Text("Result:").frame(width: 56, alignment: .trailing)
                Text(settings.result).monospacedDigit()
            }
            if settings.tooLarge {
                Text("These dimensions require too much memory.").foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Resize") {
                    guard let size = settings.target else { return }
                    dismiss()
                    apply(size, settings)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(settings.target == nil || settings.tooLarge || settings.target == settings.original)
            }
            .padding(.top, 4)
        }
        .frame(width: 300)
        .padding(24)
    }

    private var anchorGrid: some View {
        Grid(horizontalSpacing: 4, verticalSpacing: 4) {
            ForEach(0..<3) { row in
                GridRow {
                    ForEach(0..<3) { column in
                        let anchor = CanvasAnchor.allCases[row * 3 + column]
                        let selected = settings.anchor == anchor
                        Button { settings.anchor = anchor } label: {
                            RoundedRectangle(cornerRadius: 4)
                                .fill(selected ? Color.accentColor : Color.primary.opacity(0.09))
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(anchor.rawValue)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
        }
    }

    private func dimensionField(_ label: String, _ dimension: ResizeSettings.Dimension) -> some View {
        HStack(spacing: 10) {
            Text(label).frame(width: 56, alignment: .trailing)
            TextField(label, text: Binding(
                get: { dimension == .width ? settings.width : settings.height },
                set: { settings.set(dimension, to: $0) }
            ))
            .labelsHidden()
        }
    }
}
