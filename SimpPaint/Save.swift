import SwiftUI
import UniformTypeIdentifiers
import ImageIO

enum SaveFormat: String, CaseIterable {
    case png = "PNG", jpeg = "JPEG", heic = "HEIC"

    var type: UTType {
        switch self {
        case .png: .png
        case .jpeg: .jpeg
        case .heic: .heic
        }
    }

    var qualityKey: String { "saveQuality.\(rawValue)" }

    var lastQuality: Int {
        UserDefaults.standard.object(forKey: qualityKey) as? Int ?? (self == .jpeg ? 95 : 90)
    }
}

struct SaveOptions: Equatable {
    let format: SaveFormat
    let quality: Int?

    func encode(_ state: CanvasState) throws -> Data {
        let image = try state.raster.imageForSaving(floating: state.floating, flatten: format == .jpeg)
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, format.type.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        var properties = state.raster.dpi.properties
        if let quality { properties[kCGImageDestinationLossyCompressionQuality] = Double(quality) / 100 }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        return data as Data
    }
}

// Atomic saves can replace the file even when its size and modification date match.
struct FileStamp: Equatable {
    let device: dev_t
    let inode: ino_t
    let size: off_t
    let seconds: Int
    let nanoseconds: Int

    init?(_ url: URL) {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        device = info.st_dev
        inode = info.st_ino
        size = info.st_size
        seconds = info.st_mtimespec.tv_sec
        nanoseconds = info.st_mtimespec.tv_nsec
    }
}

struct ImageFile {
    let url: URL
    let format: SaveFormat?
    var quality: Int?
    var stamp: FileStamp?
    var sourceWarnings: [String] = []

    init(url: URL, source: CGImageSource) {
        self.url = url
        stamp = FileStamp(url)
        let type = CGImageSourceGetType(source) as String?
        format = SaveFormat.allCases.first { $0.type.identifier == type }
        guard let format else { return }
        let count = CGImageSourceGetCount(source)
        if count > 1 {
            if format == .png {
                sourceWarnings.append("Only the first of \(count) frames will be saved. The animation will be lost.")
            } else {
                sourceWarnings.append("Only the first of \(count) images will be saved.")
            }
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        if let depth = properties?[kCGImagePropertyDepth] as? Int, depth > 8 {
            sourceWarnings.append("Color depth will be reduced from \(depth) to 8 bits per channel.")
        }
    }

    init(url: URL, options: SaveOptions) {
        self.url = url
        stamp = FileStamp(url)
        format = options.format
        quality = options.quality
    }

    var directSave: SaveOptions? {
        guard let format, format == .png || quality != nil else { return nil }
        return SaveOptions(format: format, quality: quality)
    }
}

// Serialize estimates so rapid slider changes can't start multiple full-size encodes at once.
private actor SaveEncoder {
    func encode(_ state: CanvasState, options: SaveOptions) throws -> Data {
        try Task.checkCancellation()
        return try options.encode(state)
    }
}

struct SaveRequest: Identifiable {
    let id = UUID()
    let state: CanvasState
    let format: SaveFormat
    let overwrite: URL?
}

struct SaveDialog: View {
    let request: SaveRequest
    let accept: (SaveOptions, Data) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var format: SaveFormat
    @State private var jpeg = String(SaveFormat.jpeg.lastQuality)
    @State private var heic = String(SaveFormat.heic.lastQuality)
    @State private var encoder = SaveEncoder()
    @State private var estimate: (options: SaveOptions, data: Data)?
    @State private var failure: String?

    init(request: SaveRequest, accept: @escaping (SaveOptions, Data) -> Void) {
        self.request = request
        self.accept = accept
        _format = State(initialValue: request.format)
    }

    private var quality: Binding<String> { format == .jpeg ? $jpeg : $heic }

    private var options: SaveOptions? {
        if format == .png { return SaveOptions(format: format, quality: nil) }
        guard let value = Int(quality.wrappedValue), (0...100).contains(value) else { return nil }
        return SaveOptions(format: format, quality: value)
    }

    var body: some View {
        let current = options
        let data = estimate?.options == current ? estimate?.data : nil
        VStack(alignment: .leading, spacing: 16) {
            Text(request.overwrite == nil ? "Save As" : "Save").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 12) {
                GridRow {
                    Text("Format:").gridColumnAlignment(.trailing)
                    Picker("Format", selection: $format) {
                        ForEach(SaveFormat.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    .labelsHidden()
                    .disabled(request.overwrite != nil)
                }
                if format != .png {
                    GridRow {
                        Text("Quality:")
                        HStack(spacing: 6) {
                            Slider(value: Binding(get: { Double(current?.quality ?? 0) },
                                                  set: { quality.wrappedValue = String(Int($0.rounded())) }),
                                   in: 0...100)
                                .accessibilityLabel("Quality")
                            TextField("Quality", text: quality)
                                .labelsHidden()
                                .multilineTextAlignment(.trailing)
                                .frame(width: 44)
                            Text("%")
                        }
                    }
                }
                GridRow {
                    Text("Size:")
                    if let data {
                        Text(data.count.formatted(.byteCount(style: .file))).monospacedDigit()
                    } else {
                        Text(current == nil || failure != nil ? "—" : "Calculating…").foregroundStyle(.secondary)
                    }
                }
            }
            if let failure { Text(failure).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    guard let current, let data else { return }
                    accept(current, data)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(data == nil)
            }
            .padding(.top, 4)
        }
        .frame(width: 300)
        .padding(24)
        .task(id: current) {
            estimate = nil
            failure = nil
            guard let current else { return }
            do {
                if current.quality != nil { try await Task.sleep(for: .milliseconds(150)) }
                let bytes = try await encoder.encode(request.state, options: current)
                if !Task.isCancelled { estimate = (current, bytes) }
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }
}
