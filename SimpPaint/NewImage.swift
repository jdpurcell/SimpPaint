import SwiftUI

struct NewImageSettings {
    enum Background: String {
        case white = "White", black = "Black", transparent = "Transparent"
    }

    var width: String
    var height: String
    var depth: BitDepth {
        didSet {
            if depth == .rgb && background == .transparent { background = .white }
        }
    }
    var preset: Preset
    var background: Background

    init(defaults: UserDefaults = .standard) {
        let values = defaults.dictionary(forKey: "newImage") as? [String: String] ?? [:]
        width = values["width"] ?? "1200"
        height = values["height"] ?? "900"
        depth = BitDepth(rawValue: values["depth"] ?? "") ?? .rgb
        preset = Preset(rawValue: values["preset"] ?? "") ?? .sRGB
        background = Background(rawValue: values["background"] ?? "") ?? .white
    }

    var size: CGSize? {
        guard width.allSatisfy(\.isNumber), height.allSatisfy(\.isNumber),
              let w = Int(width), let h = Int(height), w > 0, h > 0 else { return nil }
        return CGSize(width: w, height: h)
    }

    func create(defaults: UserDefaults = .standard) throws -> Raster {
        guard let size, !size.exceedsCanvasMemoryLimit else { throw CocoaError(.featureUnsupported) }
        let raster = try Raster(size: size, depth: depth, preset: preset, background: background)
        defaults.set(["width": String(raster.image.width), "height": String(raster.image.height),
                      "depth": depth.rawValue, "preset": preset.rawValue, "background": background.rawValue],
                     forKey: "newImage")
        return raster
    }
}

struct NewImageDialog: View {
    @Environment(\.dismiss) private var dismiss
    @State private var settings = NewImageSettings()
    @State private var failed = false
    let apply: (Raster) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New").font(.headline)
            Form {
                TextField("Width:", text: $settings.width)
                TextField("Height:", text: $settings.height)
                Picker("Bit depth:", selection: $settings.depth) {
                    ForEach(BitDepth.allCases, id: \.self) { Text($0.label) }
                }
                Picker("Color space:", selection: $settings.preset) {
                    ForEach(Preset.allCases, id: \.self) { Text($0.rawValue) }
                }
                Picker("Background color:", selection: $settings.background) {
                    Text("White").tag(NewImageSettings.Background.white)
                    Text("Black").tag(NewImageSettings.Background.black)
                    if settings.depth == .rgba {
                        Text("Transparent").tag(NewImageSettings.Background.transparent)
                    }
                }
            }
            if settings.size?.exceedsCanvasMemoryLimit == true {
                Text("These dimensions require too much memory.").foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create") {
                    do {
                        let raster = try settings.create()
                        dismiss()
                        apply(raster)
                    } catch { failed = true }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(settings.size?.exceedsCanvasMemoryLimit != false)
            }
        }
        .frame(width: 300)
        .padding(24)
        .alert("Couldn’t create the image.", isPresented: $failed) { Button("OK") {} }
    }
}
