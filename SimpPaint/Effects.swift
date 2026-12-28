import SwiftUI

enum Blur {
    static func radius(for strength: Int) -> Double {
        guard strength > 0 else { return 0 }
        let t = Double(strength - 1) / 99
        return pow(0.5 + 9.5 * t, 2)
    }
}

enum SliderEffect: String {
    case blur = "Blur", pixelate = "Pixelate"

    var label: String { self == .blur ? "Strength" : "Size" }
    var minimum: Int { self == .blur ? 0 : 1 }
    var preference: String { self == .blur ? "blurStrength" : "pixelateSize" }
}

// Serialize previews so a moving slider never queues multiple full-size renders in parallel.
private actor EffectRenderer {
    func render(_ original: CanvasState, effect: SliderEffect, value: Int) throws -> CanvasState {
        try Task.checkCancellation()
        var result = original
        switch effect {
        case .blur: try result.blur(strength: value)
        case .pixelate: try result.pixelate(size: value)
        }
        return result
    }
}

struct EffectDialog: View {
    let effect: SliderEffect
    let original: CanvasState
    let preview: (CanvasState?) -> Void
    let apply: (CanvasState) -> Void
    @State private var text = ""
    @State private var renderer = EffectRenderer()
    @State private var rendered: (value: Int, state: CanvasState)?
    @State private var pendingApply: Int?
    @State private var failure: String?

    private var value: Int? {
        guard let value = Int(text), (effect.minimum...100).contains(value) else { return nil }
        return value
    }

    private func finish(_ result: CanvasState, value: Int) {
        apply(result)
        UserDefaults.standard.set(value, forKey: effect.preference)
        NSApp.stopModal(withCode: .OK)
    }

    var body: some View {
        let current = value
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Text(effect.label + ":")
                Slider(value: Binding(get: { Double(current ?? effect.minimum) },
                                      set: { text = String(Int($0.rounded())) }),
                       in: Double(effect.minimum)...100)
                    .accessibilityLabel(effect.label)
                TextField(effect.label, text: $text)
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 44)
            }
            .disabled(pendingApply != nil)
            if let failure {
                Text(failure)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel") {
                    pendingApply = nil
                    NSApp.stopModal(withCode: .cancel)
                }
                .keyboardShortcut(.cancelAction)
                Button("Apply") {
                    guard let current else { return }
                    if let rendered, rendered.value == current {
                        finish(rendered.state, value: current)
                    } else {
                        pendingApply = current
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(current == nil || current == effect.minimum || pendingApply != nil || failure != nil)
            }
        }
        .frame(width: 300)
        .padding(24)
        .onAppear {
            text = String(UserDefaults.standard.object(forKey: effect.preference) as? Int ?? 10)
        }
        .task(id: current) {
            failure = nil
            rendered = nil
            guard let current, current > effect.minimum else {
                preview(nil)
                return
            }
            do {
                let result = try await renderer.render(original, effect: effect, value: current)
                guard !Task.isCancelled else { return }
                if pendingApply == current {
                    finish(result, value: current)
                    return
                }
                preview(result)
                rendered = (current, result)
            } catch {
                guard !Task.isCancelled else { return }
                pendingApply = nil
                preview(nil)
                failure = error.localizedDescription
            }
        }
    }
}
