import SwiftUI
import UniformTypeIdentifiers

@main
struct SimpPaintApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        // Finder can send files before the first editor window exists.
        appDelegate.openWindow = openWindow
        return WindowGroup(id: "editor", for: UUID.self) { $id in
            EditorView(importID: id)
        }
        .defaultSize(width: 950, height: 680)
        .commands { EditorCommands() }
    }
}

@MainActor
private final class RecentDocuments: ObservableObject {
    static let shared = RecentDocuments()
    @Published private(set) var urls = NSDocumentController.shared.recentDocumentURLs

    func note(_ url: URL) {
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
        urls = NSDocumentController.shared.recentDocumentURLs
    }

    func clear() {
        NSDocumentController.shared.clearRecentDocuments(nil)
        urls = []
    }

    func title(for url: URL) -> String {
        let name = url.lastPathComponent
        guard urls.contains(where: { $0 != url && $0.lastPathComponent == name }) else { return name }
        return name + " — " + url.deletingLastPathComponent().path
    }
}

struct EditorCommands: Commands {
    @ObservedObject private var recent = RecentDocuments.shared
    private let zoomStep: CGFloat = 1.25
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(Editor.self) private var editor

    var body: some Commands {
        CommandGroup(replacing: .saveItem) {}
        CommandGroup(replacing: .newItem) {
            Button("New…") {
                if let editor {
                    editor.showNewDialog = true
                } else {
                    Editor.openWindow(for: .newDialog, using: openWindow)
                }
            }
            .keyboardShortcut("n")
            Button("New from Clipboard") {
                Editor.importImage(into: editor) { $0.clipboard(using: openWindow) }
            }
            .keyboardShortcut("n", modifiers: [.command, .option])
            Button("Open…") {
                Editor.importImage(into: editor) { $0.open(using: openWindow) }
            }
            .keyboardShortcut("o")
            Menu("Open Recent") {
                ForEach(recent.urls, id: \.self) { url in
                    Button(recent.title(for: url)) {
                        Editor.importImage(into: editor) { $0.open(url, using: openWindow) }
                    }
                }
                if !recent.urls.isEmpty { Divider() }
                Button("Clear Menu") { recent.clear() }
                    .disabled(recent.urls.isEmpty)
            }
            Divider()
            Button("New Window") { openWindow(id: "editor") }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("Close Window") { NSApp.keyWindow?.performClose(nil) }
                .keyboardShortcut("w")
                .modifierKeyAlternate(.option) {
                    Button("Close All") {
                        for window in NSApp.windows where window.delegate is EditorWindowDelegate {
                            window.performClose(nil)
                        }
                    }
                    .keyboardShortcut("w", modifiers: [.command, .option])
                }
                .disabled(editor == nil)
            Divider()
            Button("Save") { editor?.save() }
                .keyboardShortcut("s")
                .disabled(editor?.canSave != true)
            Button("Save As…") { editor?.save(as: true) }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(editor?.canSave != true)
        }
        CommandGroup(replacing: .undoRedo) {
            let undo = editor?.history?.undoName
            let redo = editor?.history?.redoName
            Button(undo.map { "Undo " + $0 } ?? "Undo") { editor?.canvas?.undo() }
                .keyboardShortcut("z").disabled(undo == nil)
            Button(redo.map { "Redo " + $0 } ?? "Redo") { editor?.canvas?.redo() }
                .keyboardShortcut("z", modifiers: [.command, .shift]).disabled(redo == nil)
        }
        CommandGroup(replacing: .pasteboard) {
            Button("Cut") {
                if let field = NSApp.keyWindow?.firstResponder as? NSTextView {
                    field.cut(nil)
                } else {
                    editor?.canvas?.cut()
                }
            }
            .keyboardShortcut("x")
            .disabled(editor?.history?.current.canCut != true && !(NSApp.keyWindow?.firstResponder is NSTextView))
            Button("Copy") {
                if let field = NSApp.keyWindow?.firstResponder as? NSTextView {
                    field.copy(nil)
                } else {
                    editor?.copyImage()
                }
            }
            .keyboardShortcut("c")
            .disabled(editor?.loaded != true)
            Button("Paste") {
                if let field = NSApp.keyWindow?.firstResponder as? NSTextView {
                    field.paste(nil)
                } else {
                    editor?.paste()
                }
            }
            .keyboardShortcut("v")
            .disabled(editor?.loaded != true)
            Divider()
            Button("Invert Selection") { editor?.canvas?.invertSelection() }.keyboardShortcut("i")
                .disabled(editor?.loaded != true)
            Button("Erase Selection") {
                if let field = NSApp.keyWindow?.firstResponder as? NSTextView {
                    field.deleteBackward(nil)
                } else {
                    editor?.canvas?.eraseSelection()
                }
            }
            .keyboardShortcut(.delete, modifiers: [])
            .disabled(editor?.history?.current.canErase != true || editor?.resizeMode != nil || editor?.saveRequest != nil)
            Button("Select All") {
                if let field = NSApp.keyWindow?.firstResponder as? NSTextView {
                    field.selectAll(nil)
                } else {
                    editor?.canvas?.selectAll()
                }
            }
            .keyboardShortcut("a")
            .disabled(editor?.loaded != true)
            Button("Deselect") { editor?.canvas?.deselect() }.keyboardShortcut("d")
                .disabled(editor?.selectionBounds == nil)
        }
        CommandGroup(before: .toolbar) {
            Group {
                Button("Zoom In") { editor?.canvas?.zoom(by: zoomStep) }.keyboardShortcut("+")
                Button("Zoom Out") { editor?.canvas?.zoom(by: 1 / zoomStep) }.keyboardShortcut("-")
                Button("Zoom to Fit") { editor?.canvas?.zoom(to: nil) }.keyboardShortcut("0")
                Button("Zoom to 100%") { editor?.canvas?.zoom(to: 1) }.keyboardShortcut("1")
                Button("Zoom to 200%") { editor?.canvas?.zoom(to: 2) }.keyboardShortcut("2")
            }
            .disabled(editor?.loaded != true)
        }
        CommandMenu("Image") {
            Button("Crop") { editor?.canvas?.crop() }
                .keyboardShortcut("k")
                .disabled(editor?.history?.current.cropBounds.isEmpty ?? true)
            Button("Resize…") { editor?.resizeMode = .image }
                .keyboardShortcut("i", modifiers: [.command, .option])
                .disabled(editor?.loaded != true)
            Button("Canvas Size…") { editor?.resizeMode = .canvas }
                .keyboardShortcut("c", modifiers: [.command, .option])
                .disabled(editor?.loaded != true)
            Divider()
            ForEach(ImageTransform.allCases, id: \.self) { operation in
                Button(operation.rawValue) { editor?.canvas?.transform(operation) }
                    .disabled(editor?.loaded != true)
            }
        }
        CommandMenu("Effects") {
            Button("Blur…") { editor?.showEffect(.blur) }
                .disabled(editor?.history?.current.canFilterCanvas != true)
            Button("Grayscale") { editor?.canvas?.grayscale() }
                .disabled(editor?.history?.current.canApplyEffect != true)
            Button("Pixelate…") { editor?.showEffect(.pixelate) }
                .disabled(editor?.history?.current.canFilterCanvas != true)
        }
    }
}

enum Tool: String, CaseIterable {
    case select = "Rectangle Select", move = "Move Selected Pixels"
    case brush = "Brush", eraser = "Eraser", picker = "Color Picker", fill = "Flood Fill", line = "Line"
    case rectangle = "Rectangle", oval = "Oval"

    var symbol: String {
        switch self {
        case .select: "rectangle.dashed"
        case .move: "arrow.up.and.down.and.arrow.left.and.right"
        case .brush: "paintbrush"
        case .eraser: "eraser"
        case .picker: "eyedropper"
        case .line: "line.diagonal"
        case .rectangle: "rectangle"
        case .oval: "oval"
        case .fill:
            if #available(macOS 26, *) { "paint.bucket.classic" } else { "drop.fill" }
        }
    }

    var shortcut: KeyEquivalent {
        switch self {
        case .select: "s"
        case .move: "m"
        case .brush: "b"
        case .eraser: "e"
        case .picker: "i"
        case .fill: "f"
        case .line: "l"
        case .rectangle: "r"
        case .oval: "o"
        }
    }

    var showsSelectionBounds: Bool { self == .select || self == .move }

    var optionRange: ClosedRange<Int> {
        switch self {
        case .fill: 0...100
        case .line, .rectangle, .oval: 1...100
        default: 1...200
        }
    }
}

@MainActor @Observable
final class Editor {
    weak var canvas: CanvasView?
    var history: EditHistory? {
        didSet {
            canvas?.window?.isDocumentEdited = history?.isModified == true
        }
    }
    var showNewDialog = false
    var resizeMode: ResizeMode?
    var title = "SimpPaint"
    private var file: ImageFile? {
        didSet { canvas?.window?.representedURL = file?.url }
    }
    var saveRequest: SaveRequest?
    typealias EncodedImage = (options: SaveOptions, data: Data)
    var acceptedSave: EncodedImage?
    private var saveDialog: CheckedContinuation<EncodedImage?, Never>?
    private var saving: Task<Bool, Never>?
    var canSave: Bool { loaded && saving == nil && resizeMode == nil && !showNewDialog }
    var needsReview: Bool { history?.isModified == true || saving != nil }
    var tool = Tool.select {
        didSet { if tool != oldValue { history?.endNudging() } }
    }
    var primaryColor = NSColor.black
    var secondaryColor = NSColor.white
    var dimensions = ""
    var profile = ""
    var zoom: CGFloat = 1
    var mouse: CGPoint?
    var shapeMeasurement: ShapeMeasurement?
    var selectionBounds: CGRect?
    var error: String?
    var loaded: Bool { !dimensions.isEmpty }

    enum PendingImport {
        case newDialog
        case image(Raster, file: ImageFile? = nil, saved: Bool = true)
    }

    // Pass only the ID through SwiftUI's scene restoration data, never the image bytes.
    private static var pendingImports: [UUID: PendingImport] = [:]

    static func openWindow(for content: PendingImport, using openWindow: OpenWindowAction) {
        let id = UUID()
        pendingImports[id] = content
        openWindow(id: "editor", value: id)
    }

    func show(_ content: PendingImport, using openWindow: OpenWindowAction) {
        if loaded || canvas == nil {
            Self.openWindow(for: content, using: openWindow)
        } else {
            load(content)
        }
    }

    private func load(_ content: PendingImport) {
        switch content {
        case .newDialog:
            showNewDialog = true
        case let .image(raster, file, saved):
            canvas?.load(raster, saved: saved)
            self.file = file
            title = file?.url.lastPathComponent ?? "Untitled"
        }
    }

    func loadImport(_ id: UUID) {
        guard let content = Self.pendingImports.removeValue(forKey: id) else { return }
        load(content)
    }

    func showEffect(_ effect: SliderEffect) {
        guard let canvas, let window = canvas.window, let state = history?.current else { return }
        // A standalone panel keeps the preview undimmed and can be dragged off the image.
        let panel = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        panel.title = effect.rawValue
        panel.isMovableByWindowBackground = true
        let content = NSHostingView(rootView: EffectDialog(effect: effect, original: state, preview: { [weak panel] result in
            if panel?.isVisible == true { canvas.effectPreview = result }
        }, apply: { result in
            self.history?.record(effect.rawValue, result, affectedBounds: state.selection.bounds)
        }))
        panel.contentView = content
        panel.setContentSize(content.fittingSize)
        panel.setFrameTopLeftPoint(NSPoint(x: window.frame.maxX - panel.frame.width - 16,
                                           y: window.contentLayoutRect.maxY + window.frame.minY - 16))
        NSApp.runModal(for: panel)
        panel.orderOut(nil)
        canvas.effectPreview = nil
    }

    static func importImage(into editor: Editor?, _ action: (Editor) -> Void) {
        if let editor {
            action(editor)
            return
        }

        // Without a window, import first so cancelling Open leaves no empty window.
        let target = Editor()
        action(target)
        if let error = target.error {
            let alert = NSAlert()
            alert.messageText = error
            alert.runModal()
        }
    }

    static let imageTypes = CGImageSourceCopyTypeIdentifiers() as! [String]

    func open(using openWindow: OpenWindowAction) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = Self.imageTypes.compactMap { UTType($0) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        open(url, using: openWindow)
    }

    func open(_ url: URL, using openWindow: OpenWindowAction) {
        do {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let file = ImageFile(url: url, source: source)
            show(.image(try Raster(source: source), file: file), using: openWindow)
            RecentDocuments.shared.note(url)
        } catch { self.error = error.localizedDescription }
    }

    func receiveDrop(_ url: URL, using openWindow: OpenWindowAction) {
        guard loaded else { return open(url, using: openWindow) }
        guard let window = canvas?.window else { return }
        let alert = NSAlert()
        alert.messageText = "What would you like to do with “\(url.lastPathComponent)”?"
        alert.addButton(withTitle: "Open in New Window").keyEquivalent = "\r"
        alert.addButton(withTitle: "Paste")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: window) { response in
            switch response {
            case .alertFirstButtonReturn:
                self.open(url, using: openWindow)
            case .alertSecondButtonReturn:
                do { self.canvas?.pasteImage(try Raster(contentsOf: url)) }
                catch { self.error = error.localizedDescription }
            default: break
            }
        }
    }

    @discardableResult
    func save(as saveAs: Bool = false) -> Task<Bool, Never>? {
        guard canSave, let state = history?.current else { return nil }
        history?.endNudging()
        let task = Task {
            defer { saving = nil }
            do {
                let original = saveAs || file?.format == nil ? nil : file
                let overwrite = try await confirmOverwrite(original)
                let image: EncodedImage
                if let options = overwrite?.directSave {
                    let data = try await Task.detached(priority: .userInitiated) {
                        try options.encode(state)
                    }.value
                    image = (options, data)
                } else {
                    let accepted = await withCheckedContinuation { continuation in
                        saveDialog = continuation
                        saveRequest = SaveRequest(state: state, format: file?.format ?? .png, overwrite: overwrite?.url)
                    }
                    guard let accepted else { return false }
                    image = accepted
                }

                // The file may have changed during encoding or while the options sheet was open.
                let url: URL
                if let confirmed = try await confirmOverwrite(overwrite) {
                    url = confirmed.url
                } else {
                    guard let chosen = await chooseDestination(for: image.options.format) else { return false }
                    url = chosen
                }
                file = try await Task.detached(priority: .userInitiated) {
                    try image.data.write(to: url, options: .atomic)
                    return ImageFile(url: url, options: image.options)
                }.value
                title = url.lastPathComponent
                RecentDocuments.shared.note(url)
                if overwrite?.directSave == nil, let quality = image.options.quality {
                    UserDefaults.standard.set(quality, forKey: image.options.format.qualityKey)
                }
                history?.savedRevision = state.revision
                return true
            } catch is CancellationError {
                return false
            } catch {
                self.error = error.localizedDescription
                return false
            }
        }
        saving = task
        return task
    }

    // A nil target routes the save through the destination picker. Keep approval local
    // to this save so cancelling a later sheet never suppresses the next warning.
    private func confirmOverwrite(_ target: ImageFile?) async throws -> ImageFile? {
        guard var target else { return nil }
        while true {
            let current = FileStamp(target.url)
            guard current != target.stamp || !target.sourceWarnings.isEmpty else { return target }
            guard let window = canvas?.window else { throw CancellationError() }
            let alert = NSAlert()
            var details = target.sourceWarnings
            if current == nil {
                alert.messageText = "“\(title)” is no longer available at its original location."
                details.append("Save to the original location or choose a new one.")
            } else {
                if current != target.stamp {
                    alert.messageText = "“\(title)” has changed on disk."
                    details.insert("Overwriting will discard the changes on disk.", at: 0)
                } else {
                    alert.messageText = "Overwriting “\(title)” will discard image data."
                }
                details.append("Choose Save As to keep both versions.")
            }
            alert.informativeText = details.joined(separator: "\n\n")
            alert.addButton(withTitle: "Save As…")
            alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
            alert.addButton(withTitle: current == nil ? "Save Anyway" : "Overwrite").hasDestructiveAction = true
            switch await alert.beginSheetModal(for: window) {
            case .alertFirstButtonReturn: return nil
            case .alertThirdButtonReturn:
                target.stamp = current
                target.sourceWarnings.removeAll()
            default: throw CancellationError()
            }
        }
    }

    func finishSaveDialog() {
        saveDialog?.resume(returning: acceptedSave)
        saveDialog = nil
        acceptedSave = nil
    }

    private func chooseDestination(for format: SaveFormat) async -> URL? {
        guard let window = canvas?.window else { return nil }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.type]
        panel.directoryURL = file?.url.deletingLastPathComponent()
        let name = file?.url.deletingPathExtension().lastPathComponent ?? title
        let suffix = format == .jpeg ? "jpg" : format.type.preferredFilenameExtension!
        panel.nameFieldStringValue = name + "." + suffix
        guard await panel.beginSheetModal(for: window) == .OK else { return nil }
        return panel.url
    }

    func confirmClose(in window: NSWindow) async -> Bool {
        if let saving, !(await saving.value) { return false }
        guard history?.isModified == true else { return true }
        guard window.attachedSheet == nil else { return false }
        window.makeKeyAndOrderFront(nil)
        let alert = NSAlert()
        alert.messageText = "Do you want to save the changes you made to “\(title)”?"
        alert.informativeText = "Your changes will be lost if you don’t save them."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Don’t Save").keyEquivalent = "d"
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        switch await alert.beginSheetModal(for: window) {
        case .alertFirstButtonReturn:
            guard let task = save(), await task.value else { return false }
            return history?.isModified != true
        case .alertSecondButtonReturn:
            return true
        default:
            return false
        }
    }

    func clipboard(using openWindow: OpenWindowAction) {
        guard let raster = clipboardImage() else { return }
        show(.image(raster, saved: false), using: openWindow)
    }

    @discardableResult
    func copyImage() -> Bool {
        guard resizeMode == nil, saveRequest == nil, let state = history?.current else { return false }
        do {
            let png = try state.clipboardPNG()
            let board = NSPasteboard.general
            board.clearContents()
            if board.setData(png, forType: .png) { return true }
            error = "Couldn’t copy the image to the clipboard."
        } catch { self.error = error.localizedDescription }
        return false
    }

    func paste() {
        guard loaded, resizeMode == nil, saveRequest == nil, let raster = clipboardImage() else { return }
        canvas?.pasteImage(raster)
    }

    private func clipboardImage() -> Raster? {
        let board = NSPasteboard.general
        do {
            // Finder also supplies the document icon as image data.
            if board.types?.contains(.fileURL) == true {
                guard board.pasteboardItems?.count == 1 else {
                    error = "The clipboard must contain a single image."
                    return nil
                }
                let files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
                guard let url = files?.first as? URL else { throw CocoaError(.fileReadCorruptFile) }
                return try Raster(contentsOf: url)
            }
            for type in board.types ?? [] where UTType(type.rawValue)?.conforms(to: .image) == true {
                guard let data = board.data(forType: type),
                      let source = CGImageSourceCreateWithData(data as CFData, nil) else { continue }
                do { return try Raster(source: source) }
                catch let error as CocoaError where error.code == .fileReadTooLarge { throw error }
                catch { continue }
            }
            guard let representation = NSImage(pasteboard: board) else { throw CocoaError(.fileReadCorruptFile) }
            for rep in representation.representations {
                try Raster.checkImportSize(width: rep.pixelsWide, height: rep.pixelsHigh)
            }
            guard let image = representation.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let dpi = DPI(x: CGFloat(image.width) * 72 / representation.size.width,
                          y: CGFloat(image.height) * 72 / representation.size.height)
            return try Raster(image, dpi: dpi)
        } catch CocoaError.fileReadCorruptFile {
            error = board.types?.contains(.fileURL) == true
                ? "The copied file isn’t a readable image."
                : "The clipboard doesn’t contain a readable image."
            return nil
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }
}

private struct ColorSwatches: View {
    @Bindable var editor: Editor
    @State private var swapHovered = false

    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                swatch($editor.secondaryColor, "Secondary Color").offset(x: 6, y: 6)
                swatch($editor.primaryColor, "Primary Color").offset(x: -6, y: -6)
            }
            .frame(width: 34, height: 34)
            Button {
                (editor.primaryColor, editor.secondaryColor) = (editor.secondaryColor, editor.primaryColor)
            } label: {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 24)
                    .background(swapHovered && editor.loaded ? Color.accentColor.opacity(0.15) : .clear,
                                in: RoundedRectangle(cornerRadius: 4))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { swapHovered = $0 }
            .keyboardShortcut("x", modifiers: [])
            .accessibilityLabel("Swap Colors")
            .help("Swap Colors (X)")
        }
    }

    private func swatch(_ color: Binding<NSColor>, _ label: String) -> some View {
        DrawingColorWell(color: color, label: label)
            .frame(width: 22, height: 22)
            .clipShape(Circle())
            .contentShape(Circle())
            .overlay {
                Circle()
                    .fill(Color(nsColor: color.wrappedValue))
                    .overlay(Circle().strokeBorder(Color(white: 0.45), lineWidth: 1))
                    .allowsHitTesting(false)
            }
            .help(label)
    }
}

private struct DrawingColorWell: NSViewRepresentable {
    @Binding var color: NSColor
    let label: String

    func makeCoordinator() -> Coordinator { Coordinator($color) }

    func makeNSView(context: Context) -> NSColorWell {
        let well = NSColorWell(frame: .zero)
        well.colorWellStyle = .minimal
        well.supportsAlpha = false
        well.setAccessibilityLabel(label)
        well.target = context.coordinator
        well.action = #selector(Coordinator.changed(_:))
        return well
    }

    func updateNSView(_ well: NSColorWell, context: Context) {
        well.isEnabled = context.environment.isEnabled
        if well.color != color { well.color = color }
    }

    final class Coordinator: NSObject {
        @Binding var color: NSColor

        init(_ color: Binding<NSColor>) { _color = color }

        @objc func changed(_ sender: NSColorWell) {
            color = sender.color.withAlphaComponent(1)
        }
    }
}

// Monitor just the controls' bounds so clicks and drags still reach the native controls.
private struct ToolScrollTarget: NSViewRepresentable {
    @Binding var value: Int
    let range: ClosedRange<Int>

    final class Coordinator {
        var scroll = ToolScroll()
        var monitor: Any?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let coordinator = context.coordinator
        coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak view, weak coordinator] event in
            guard let coordinator, let view, let window = view.window, event.window === window, window.attachedSheet == nil,
                  view.bounds.contains(view.convert(event.locationInWindow, from: nil)) else { return event }
            if event.phase.contains(.began) { coordinator.scroll = ToolScroll() }
            let next = coordinator.scroll.adjust(value, in: range, delta: event.scrollingDeltaY,
                                                 precise: event.hasPreciseScrollingDeltas,
                                                 inverted: event.isDirectionInvertedFromDevice,
                                                 momentum: !event.momentumPhase.isEmpty)
            if next != value { value = next }
            return nil
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        if let monitor = coordinator.monitor { NSEvent.removeMonitor(monitor) }
    }
}

private struct ToolGrid: Layout {
    private let spacing: CGFloat = 5

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let button = subviews[0].sizeThatFits(.unspecified)
        let count = subviews.count
        let height = proposal.height ?? .infinity
        let capacity = (height + spacing) / (button.height + spacing)
        let maxRows = max(1, Int(min(CGFloat(count), capacity)))
        let columns = (count + maxRows - 1) / maxRows
        let rows = (count + columns - 1) / columns
        return CGSize(width: CGFloat(columns) * (button.width + spacing) - spacing,
                      height: CGFloat(rows) * (button.height + spacing) - spacing)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let button = subviews[0].sizeThatFits(.unspecified)
        let columns = Int((bounds.width + spacing) / (button.width + spacing))
        for (index, subview) in subviews.enumerated() {
            let x = bounds.minX + CGFloat(index % columns) * (button.width + spacing)
            let y = bounds.minY + CGFloat(index / columns) * (button.height + spacing)
            subview.place(at: CGPoint(x: x, y: y), proposal: .unspecified)
        }
    }
}

struct EditorView: View {
    @Environment(\.openWindow) private var openWindow
    let importID: UUID?
    @State private var editor = Editor()
    @State private var hoveredTool: Tool?
    @AppStorage("brushSize") private var brushSize = 5
    @AppStorage("eraserSize") private var eraserSize = 20
    @AppStorage("pickerSize") private var pickerSize = 1
    @AppStorage("fillTolerance") private var fillTolerance = 0
    @AppStorage("lineSize") private var lineSize = 5
    @AppStorage("shapeSize") private var shapeSize = 5
    @AppStorage("shapeStyle") private var shapeStyle = ShapeStyleOption.outline
    private let barHeight: CGFloat = 32

    private func toolBackground(_ tool: Tool) -> Color {
        guard editor.loaded else { return .clear }
        if editor.tool == tool { return .accentColor.opacity(0.50) }
        return hoveredTool == tool ? .accentColor.opacity(0.15) : .clear
    }

    private var toolValue: Binding<Int>? {
        switch editor.tool {
        case .select, .move: nil
        case .brush: $brushSize
        case .eraser: $eraserSize
        case .picker: $pickerSize
        case .fill: $fillTolerance
        case .line: $lineSize
        case .rectangle, .oval: shapeStyle == .solid ? nil : $shapeSize
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                VStack(spacing: 11) {
                    ToolGrid {
                        ForEach(Tool.allCases, id: \.self) { tool in
                            Button { editor.tool = tool } label: {
                                Image(systemName: tool.symbol)
                                    .font(.system(size: 17))
                                    .frame(width: 34, height: 34)
                                    .background(toolBackground(tool), in: RoundedRectangle(cornerRadius: 7))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .onHover { inside in
                                if inside { hoveredTool = tool }
                                else if hoveredTool == tool { hoveredTool = nil }
                            }
                            .keyboardShortcut(tool.shortcut, modifiers: [])
                            .help("\(tool.rawValue) (\(tool.shortcut.character.uppercased()))")
                            .accessibilityLabel(tool.rawValue)
                            .accessibilityAddTraits(editor.tool == tool ? .isSelected : [])
                        }
                    }
                    ColorSwatches(editor: editor)
                }
                .disabled(!editor.loaded)
                .padding(7)
                .frame(maxHeight: .infinity, alignment: .top)
                Divider()
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        if editor.tool == .rectangle || editor.tool == .oval {
                            Picker("Style:", selection: $shapeStyle) {
                                ForEach(ShapeStyleOption.allCases, id: \.self) { style in
                                    Text(style.rawValue)
                                }
                            }
                            .fixedSize()
                        }
                        if let value = toolValue {
                            let filling = editor.tool == .fill
                            let range = editor.tool.optionRange
                            let label = filling ? "Tolerance" : editor.tool.rawValue + " Size"
                            Text(filling ? "Tolerance:" : "Size:")
                            HStack(spacing: 8) {
                                Slider(value: Binding(get: { Double(value.wrappedValue) },
                                                      set: { value.wrappedValue = Int($0.rounded()) }),
                                       in: Double(range.lowerBound)...Double(range.upperBound))
                                    .frame(maxWidth: 160)
                                    .accessibilityLabel(label)
                                TextField(label, value: Binding(get: { value.wrappedValue },
                                          set: { value.wrappedValue = min(range.upperBound, max(range.lowerBound, $0)) }),
                                          format: .number)
                                    .labelsHidden()
                                    .multilineTextAlignment(.trailing)
                                    .frame(width: 44)
                                    .onSubmit { editor.canvas?.window?.makeFirstResponder(editor.canvas) }
                                if filling { Text("%") }
                                Stepper(label, value: value, in: range)
                                    .labelsHidden()
                            }
                            .background(ToolScrollTarget(value: value, range: range).id(editor.tool))
                        }
                        Spacer()
                    }
                    .font(.system(size: 12).monospacedDigit())
                    .controlSize(.small)
                    .padding(.horizontal, 12)
                    .frame(height: barHeight)
                    Divider()
                    CanvasHost(editor: editor, tool: editor.tool, toolValue: toolValue,
                               shapeStyle: shapeStyle, importID: importID) { url in
                        editor.receiveDrop(url, using: openWindow)
                    }
                }
            }
            Divider()
            StatusBar(editor: editor)
                .frame(height: barHeight)
        }
        .frame(minWidth: 480, minHeight: 320)
        .navigationTitle(editor.title)
        .focusedSceneValue(editor)
        .sheet(isPresented: $editor.showNewDialog) {
            NewImageDialog { raster in
                editor.show(.image(raster), using: openWindow)
            }
        }
        .sheet(item: $editor.saveRequest, onDismiss: editor.finishSaveDialog) { request in
            SaveDialog(request: request) { options, data in
                editor.acceptedSave = (options, data)
            }
        }
        .sheet(item: $editor.resizeMode) { mode in
            if let raster = editor.history?.current.raster {
                ResizeDialog(settings: ResizeSettings(raster.bounds.size, mode: mode)) { size, settings in
                    editor.canvas?.resize(to: size, settings: settings)
                }
            }
        }
        .alert("SimpPaint", isPresented: Binding(get: { editor.error != nil }, set: { if !$0 { editor.error = nil } })) {
            Button("OK") {}
        } message: { Text(editor.error ?? "") }
    }
}

private struct StatusBar: View {
    let editor: Editor
    @State private var converting = false
    @State private var choosingBitDepth = false

    var body: some View {
        HStack(spacing: 18) {
            if editor.loaded {
                Label(editor.dimensions, systemImage: "rectangle")
                if let measurement = editor.shapeMeasurement {
                    switch measurement {
                    case .line(let length):
                        Label(String(length), systemImage: "ruler")
                            .help("Line length in pixels")
                    case .dimensions(let size):
                        Label("\(Int(size.width))\u{00A0}× \(Int(size.height))", systemImage: "ruler")
                            .help("Shape size in pixels")
                    }
                } else if editor.tool.showsSelectionBounds, let bounds = editor.selectionBounds {
                    let origin = "\(Int(bounds.minX)), \(Int(bounds.minY))"
                    let size = "\(Int(bounds.width)) × \(Int(bounds.height))"
                    Label {
                        ViewThatFits(in: .horizontal) {
                            Text("\(origin)  ·  \(size)")
                            Text("\(origin)\n\(size)").font(.caption.monospacedDigit())
                        }
                    } icon: {
                        Image(systemName: "rectangle.dashed")
                    }
                    .help("Selection origin and size in pixels")
                }
                if let mouse = editor.mouse, let bounds = editor.history?.current.raster.bounds {
                    let coordinates = "\(Int(mouse.x)), \(Int(mouse.y))"
                    Label {
                        Text(coordinates).foregroundStyle(bounds.contains(mouse) ? .primary : .secondary)
                    } icon: {
                        Image(systemName: "cursorarrow")
                    }
                }
                Spacer()
                Button(editor.profile) { converting = true }
                    .help("Convert Color Space")
                    .confirmationDialog("Convert Color Space", isPresented: $converting, titleVisibility: .visible) {
                        ForEach(Preset.allCases, id: \.self) { preset in
                            Button(preset.rawValue) { editor.canvas?.convert(to: preset) }
                                .disabled(editor.history?.current.raster.matches(preset) == true)
                        }
                        Button("Cancel", role: .cancel) {}
                    }
                if let depth = editor.history?.current.raster.bitDepth {
                    Button(depth.rawValue) { choosingBitDepth = true }
                        .fixedSize()
                        .help("Convert Bit Depth")
                        .confirmationDialog("Bit Depth", isPresented: $choosingBitDepth, titleVisibility: .visible) {
                            ForEach(BitDepth.allCases, id: \.self) { option in
                                Button(option.label) { editor.canvas?.convert(to: option) }
                                    .disabled(option == depth)
                            }
                            Button("Cancel", role: .cancel) {}
                        }
                }
                ZStack(alignment: .trailing) {
                    Text(Viewport.maximumScale * 2, format: .percent.precision(.fractionLength(2))).hidden()
                    Text(editor.zoom, format: .percent.precision(.fractionLength(2)))
                }
                .fixedSize()
            } else {
                Spacer()
            }
        }
        .font(.system(size: 12).monospacedDigit())
        .controlSize(.small)
        .padding(.horizontal, 12)
    }
}

struct CanvasHost: NSViewRepresentable {
    let editor: Editor
    let tool: Tool
    let toolValue: Binding<Int>?
    let shapeStyle: ShapeStyleOption
    let importID: UUID?
    let onFileDrop: (URL) -> Void

    func makeNSView(context: Context) -> CanvasView {
        let view = CanvasView(editor: editor, importID: importID, onFileDrop: onFileDrop)
        editor.canvas = view
        return view
    }

    func updateNSView(_ view: CanvasView, context: Context) {
        view.shapeStyle = shapeStyle
        view.adjustTipSize = nil
        if let toolValue, tool == .fill {
            view.fillTolerance = toolValue.wrappedValue
        } else if let toolValue {
            view.tipSize = toolValue.wrappedValue
            let range = tool.optionRange
            view.adjustTipSize = { delta in
                toolValue.wrappedValue = min(range.upperBound, max(range.lowerBound, toolValue.wrappedValue + delta))
            }
        }
        view.tool = tool
    }
}

// Keep SwiftUI's window delegate in charge of everything except the close decision.
@MainActor
final class EditorWindowDelegate: NSObject, NSWindowDelegate {
    private weak var original: NSWindowDelegate?
    let editor: Editor
    private var reviewing = false

    init(window: NSWindow, editor: Editor) {
        original = window.delegate
        self.editor = editor
    }

    override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || original?.responds(to: selector) == true
    }

    override func forwardingTarget(for selector: Selector!) -> Any? {
        original
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard !reviewing else { return false }
        guard editor.needsReview else { return original?.windowShouldClose?(sender) ?? true }
        Task {
            if await review(sender) { sender.close() }
        }
        return false
    }

    func review(_ window: NSWindow) async -> Bool {
        guard !reviewing else { return false }
        reviewing = true
        defer { reviewing = false }
        return await editor.confirmClose(in: window)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var pendingURLs: [URL] = []
    var openWindow: OpenWindowAction? {
        didSet {
            guard oldValue == nil, openWindow != nil, !pendingURLs.isEmpty else { return }
            // Wait until SwiftUI has finished evaluating App.body before opening windows.
            Task { @MainActor in
                let urls = pendingURLs
                pendingURLs.removeAll()
                application(NSApp, open: urls)
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let openWindow, pendingURLs.isEmpty else {
            pendingURLs.append(contentsOf: urls)
            return
        }
        let window = application.mainWindow
        let editor = window?.attachedSheet == nil ? (window?.delegate as? EditorWindowDelegate)?.editor : nil
        for url in urls where url.isFileURL {
            Editor.importImage(into: editor) { $0.open(url, using: openWindow) }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // SwiftUI hides trailing dividers before AppKit adds its Full Screen command.
        NotificationCenter.default.addObserver(self, selector: #selector(separateFullScreen),
                                               name: NSMenu.didAddItemNotification, object: nil)
    }

    @objc private func separateFullScreen(_ notification: Notification) {
        guard let menu = notification.object as? NSMenu,
              let index = notification.userInfo?["NSMenuItemIndex"] as? Int, index > 0,
              menu.item(at: index)?.action == #selector(NSWindow.toggleFullScreen(_:)),
              menu.item(at: index - 1)?.keyEquivalent == "2" else { return }
        menu.insertItem(.separator(), at: index)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        var reviewed = Set<UUID>()
        func nextDocument() -> (NSWindow, EditorWindowDelegate)? {
            for window in sender.windows {
                guard let delegate = window.delegate as? EditorWindowDelegate,
                      delegate.editor.needsReview,
                      let revision = delegate.editor.history?.current.revision,
                      !reviewed.contains(revision) else { continue }
                return (window, delegate)
            }
            return nil
        }

        guard nextDocument() != nil else { return .terminateNow }
        Task {
            // A sheet on one window still allows changes in other windows.
            while let (window, delegate) = nextDocument() {
                guard await delegate.review(window) else {
                    sender.reply(toApplicationShouldTerminate: false)
                    return
                }
                if let revision = delegate.editor.history?.current.revision {
                    reviewed.insert(revision)
                }
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
