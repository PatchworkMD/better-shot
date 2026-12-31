import PencilKit
import SwiftUI
import UIKit

/// The Apple Pencil markup studio: PencilKit ink with a finger/pencil
/// policy, smart arrow, circle, and redaction shape tools, spatial voice
/// pins numbered in speaking order (each carrying a 2x detail inset), and
/// one-tap delivery of the finished capture. Delivery goes
/// through the same exporter pipeline every time — Copy, Share, and Send —
/// so redaction, metadata stripping, and insets always apply.
struct MarkupStudioView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let screenshot: ScreenshotLibraryStore.Screenshot
    let store: ScreenshotLibraryStore

    @State private var drawing = PKDrawing()
    @State private var annotations: [MarkupAnnotations.Shape] = []
    @State private var tool: MarkupTool = .pen
    @State private var penColor: PenColor = .red
    /// Live from Settings: pencil-only inking keeps palms off the canvas.
    @AppStorage(MobileAgentPreferences.pencilOnlyKey) private var pencilOnly =
        MobileAgentPreferences.pencilOnlyDefault
    @State private var pins: [VoicePin] = []
    @StateObject private var recorder = VoicePinRecorder()
    @State private var subjectImage: UIImage?
    @State private var lastStrokeCentroid: CGPoint?
    @State private var preparing = false
    @State private var sharePresented = false
    @State private var sharedItems: [Any] = []
    @State private var deckBatch: MobileBatchExporter.ExportedBatch?
    @State private var notice: String?
    @State private var clearPresented = false
    @State private var imageLoadFailed = false
    @State private var undoHistory: [Edit] = []

    private enum Edit {
        case ink(PKDrawing, centroid: CGPoint?)
        case shape(centroid: CGPoint?)
        case voicePin(centroid: CGPoint?)
        case clear(UndoSnapshot)
    }

    private struct UndoSnapshot {
        var drawing: PKDrawing
        var annotations: [MarkupAnnotations.Shape]
        var pins: [VoicePin]
        var centroid: CGPoint?
    }

    private var hasMarkup: Bool {
        !drawing.strokes.isEmpty || !annotations.isEmpty || !pins.isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            canvasArea
            toolBar
            if !pins.isEmpty {
                pinStrip
            }
            deliveryBar
        }
        .navigationBarTitleDisplayMode(.inline)
        .navigationTitle("Markup Studio")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    clearPresented = true
                } label: {
                    Label("Clear", systemImage: "trash")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .disabled(!hasMarkup)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    dismiss()
                } label: {
                    Text("Done").frame(minWidth: 44, minHeight: 44)
                }
            }
        }
        .alert("Clear Markup?", isPresented: $clearPresented) {
            Button("Clear", role: .destructive) { clearMarkup() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This clears the ink, shapes, and Voice Pins on this screenshot. You can undo it.")
        }
        .task { await loadSubject() }
        .onDisappear { recorder.cancel() }
        .sheet(isPresented: $sharePresented) {
            ShareSheet(items: sharedItems)
        }
        .sheet(item: $deckBatch) { batch in
            DeckSendSheet(batch: batch)
        }
        .overlay(alignment: .bottom) {
            if let notice {
                noticeView(notice)
            }
        }
    }

    // MARK: Canvas

    private var canvasArea: some View {
        GeometryReader { proxy in
            ZStack {
                if let subjectImage {
                    canvasStack(image: subjectImage, container: proxy.size)
                } else if imageLoadFailed {
                    VStack(spacing: 0) {
                        Text("Screenshot unavailable on this device.")
                        Button {
                            Task { await loadSubject() }
                        } label: {
                            Text("Retry").frame(minWidth: 44, minHeight: 44)
                        }
                    }
                    .foregroundStyle(.white)
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .background(.black.opacity(0.9))
    }

    /// The canvas and every annotation live in the image's own coordinate
    /// space, scaled as one group to fit the available area. One space
    /// means ink, shapes, pins, and the exported bitmap all agree, and
    /// touch handling still lands exactly where it looks.
    private func canvasStack(image: UIImage, container: CGSize) -> some View {
        let scale = min(container.width / max(image.size.width, 1),
                        container.height / max(image.size.height, 1))
        let scaledSize = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        return ZStack {
            Image(uiImage: image)
                .resizable()
                .frame(width: image.size.width, height: image.size.height)
            Canvas { context, size in
                context.withCGContext {
                    MarkupAnnotations.render(annotations: annotations, in: $0,
                                             pixelsWide: size.width, pixelsHigh: size.height)
                }
            }
            .frame(width: image.size.width, height: image.size.height)
            .allowsHitTesting(false)
            PencilCanvasRepresentable(
                drawing: $drawing,
                tool: tool,
                penColor: penColor,
                pencilOnly: pencilOnly,
                onUndoCheckpoint: { record(.ink($0, centroid: lastStrokeCentroid)) },
                onStrokeChanged: { lastStrokeCentroid = $0 })
                .frame(width: image.size.width, height: image.size.height)
            ShapeCaptureLayer(tool: tool, imageSize: image.size) { shape in
                record(.shape(centroid: lastStrokeCentroid))
                annotations.append(shape)
                let anchor: CGPoint
                switch shape {
                case .arrow(let arrow): anchor = arrow.to
                case .circle(let circle): anchor = circle.center
                case .redaction(let box): anchor = CGPoint(x: box.rect.midX, y: box.rect.midY)
                }
                lastStrokeCentroid = CGPoint(x: anchor.x * image.size.width, y: anchor.y * image.size.height)
            }
            .frame(width: image.size.width, height: image.size.height)
            pinOverlay(image: image)
        }
        .scaleEffect(scale)
        .frame(width: scaledSize.width, height: scaledSize.height)
    }

    private func pinOverlay(image: UIImage) -> some View {
        ZStack {
            ForEach(pins) { pin in
                VoicePinBadge(number: pin.n)
                    .position(x: pin.x * image.size.width, y: pin.y * image.size.height)
            }
        }
        .frame(width: image.size.width, height: image.size.height)
        .allowsHitTesting(false)
    }

    // MARK: Tools

    private var toolBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                tools
                toolOptions
            }
            VStack(spacing: 0) {
                tools
                toolOptions
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .liquidGlass()
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
    }

    private var tools: some View {
        HStack(spacing: 2) {
            toolButton(.pen, label: "Pen", icon: "pencil.tip")
            toolButton(.eraser, label: "Eraser", icon: "eraser")
            toolButton(.arrow, label: "Arrow", icon: "arrow.up.right")
            toolButton(.circle, label: "Circle", icon: "circle")
            toolButton(.redact, label: "Redact Box", icon: "rectangle.inset.filled")
            micButton
        }
    }

    private var toolOptions: some View {
        HStack(spacing: 2) {
            Button {
                undo()
            } label: {
                Image(systemName: "arrow.uturn.backward")
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Undo")
            .disabled(undoHistory.isEmpty)
            if tool == .pen {
                colorButton(.red)
                colorButton(.amber)
                colorButton(.blue)
            }
            Button {
                pencilOnly.toggle()
            } label: {
                Group {
                    if dynamicTypeSize.isAccessibilitySize {
                        Image(systemName: pencilOnly ? "pencil.tip" : "hand.draw")
                    } else {
                        Text(pencilOnly ? "Pencil" : "Finger")
                    }
                }
                .font(.footnote.weight(.semibold))
                .padding(.horizontal, 6)
                .frame(minWidth: 52, minHeight: 44)
                .background(.quaternary, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Drawing input")
            .accessibilityValue(pencilOnly ? "Pencil only" : "Finger or Pencil")
            .accessibilityHint("Switch drawing input")
        }
    }

    private func toolButton(_ tool: MarkupTool, label: String, icon: String) -> some View {
        Button {
            self.tool = tool
        } label: {
            Image(systemName: icon)
                .frame(minWidth: 44, minHeight: 44)
                .background {
                    if self.tool == tool {
                        Circle().fill(Color.accentColor.opacity(0.18))
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(self.tool == tool ? Color.accentColor : Color.primary)
        .accessibilityLabel(label)
        .accessibilityAddTraits(self.tool == tool ? .isSelected : [])
    }

    private func colorButton(_ color: PenColor) -> some View {
        Button {
            penColor = color
        } label: {
            Circle()
                .fill(Color(color.uiColor))
                .frame(width: 20, height: 20)
                .padding(3)
                .overlay {
                    if penColor == color {
                        Circle().strokeBorder(.primary, lineWidth: 2)
                    }
                }
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(color.rawValue) pen")
        .accessibilityAddTraits(penColor == color ? .isSelected : [])
    }

    private var micButton: some View {
        Button {
            Task { await toggleRecording() }
        } label: {
            Image(systemName: recorder.state == .recording ? "stop.circle.fill" : "mic.circle")
                .font(.title2)
                .foregroundStyle(recorder.state == .recording ? .red : .primary)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(recorder.state == .recording ? "Stop Voice Pin" : "Add Voice Pin")
        .disabled(subjectImage == nil)
    }

    // MARK: Pins

    private var pinStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(pins) { pin in
                    pinEditor(pin)
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 6)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func pinEditor(_ pin: VoicePin) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Pin \(pin.n)")
                .font(.caption.weight(.semibold))
            TextField("Transcript", text: pinTextBinding(pin))
                .textFieldStyle(.roundedBorder)
                .frame(width: 220)
                .frame(minHeight: 44)
        }
        .padding(8)
        .liquidGlass()
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func pinTextBinding(_ pin: VoicePin) -> Binding<String> {
        Binding(
            get: {
                pins.first { $0.id == pin.id }?.text ?? ""
            },
            set: { newValue in
                if let index = pins.firstIndex(where: { $0.id == pin.id }) {
                    pins[index].text = newValue
                }
            }
        )
    }

    // MARK: Delivery

    /// Adaptive delivery chrome: the full labeled bar when it fits, and a
    /// stacked layout — primary full-width CTA plus a compact secondary
    /// menu — when width or Dynamic Type crowds it. Touch targets stay at
    /// 44 pt minimum either way.
    private var deliveryBar: some View {
        ViewThatFits(in: .horizontal) {
            compactDeliveryBar
            compactDeliveryBar.labelStyle(.iconOnly)
        }
        .padding(.horizontal)
        .padding(.vertical, 3)
    }

    private var compactDeliveryBar: some View {
        HStack(spacing: 12) {
            copyButton
            shareButton
            sendButton
            Menu {
                proofCardButton
            } label: {
                Image(systemName: "ellipsis.circle")
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityLabel("More Actions")
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
    }

    private var proofCardButton: some View {
        Button {
            Task { await presentShare(proofCard: true) }
        } label: {
            Label("Share Proof Card", systemImage: "doc.richtext")
        }
        .disabled(preparing || subjectImage == nil)
    }

    private var copyButton: some View {
        Button {
            Task { await copyBundle() }
        } label: {
            Label("Copy Bundle", systemImage: "doc.on.doc")
                .frame(minWidth: 44, minHeight: 44)
        }
        .disabled(preparing || subjectImage == nil)
    }

    private var shareButton: some View {
        Button {
            Task { await presentShare() }
        } label: {
            Label("Share", systemImage: "square.and.arrow.up")
                .frame(minWidth: 44, minHeight: 44)
        }
        .disabled(preparing || subjectImage == nil
                  || (pins.isEmpty && annotations.isEmpty && drawing.strokes.isEmpty))
    }

    private var sendButton: some View {
        Button {
            Task { await presentDeckSend() }
        } label: {
            Label("Send", systemImage: "macbook.and.iphone")
                .frame(minWidth: 44, minHeight: 44)
        }
        .disabled(preparing || subjectImage == nil)
    }

    private func noticeView(_ text: String) -> some View {
        Text(text)
            .font(.footnote.weight(.medium))
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .liquidGlass()
            .clipShape(Capsule())
            .padding(.bottom, 12)
            .task {
                try? await Task.sleep(for: .seconds(2))
                notice = nil
            }
    }

    // MARK: Actions

    private func record(_ edit: Edit) {
        if undoHistory.count == 40 { undoHistory.removeFirst() }
        undoHistory.append(edit)
    }

    private func undo() {
        guard let edit = undoHistory.popLast() else { return }
        switch edit {
        case .ink(let previous, let centroid):
            drawing = previous
            lastStrokeCentroid = centroid
        case .shape(let centroid):
            annotations.removeLast()
            lastStrokeCentroid = centroid
        case .voicePin(let centroid):
            pins.removeLast()
            lastStrokeCentroid = centroid
        case .clear(let previous):
            drawing = previous.drawing
            annotations = previous.annotations
            pins = previous.pins
            lastStrokeCentroid = previous.centroid
        }
    }

    private func clearMarkup() {
        guard hasMarkup else { return }
        record(.clear(UndoSnapshot(drawing: drawing, annotations: annotations,
                                   pins: pins, centroid: lastStrokeCentroid)))
        drawing = PKDrawing()
        annotations = []
        pins = []
        lastStrokeCentroid = nil
    }

    private func loadSubject() async {
        guard subjectImage == nil else { return }
        imageLoadFailed = false
        let image = await store.fullImage(for: screenshot)
        guard !Task.isCancelled else { return }
        subjectImage = image
        imageLoadFailed = image == nil
    }

    private func toggleRecording() async {
        if recorder.state == .recording {
            if let transcript = await recorder.stop(), !transcript.isEmpty {
                addPin(text: transcript)
            } else {
                notice = "No speech captured"
            }
        } else {
            await recorder.start()
            if recorder.state == .denied {
                notice = "Microphone or speech access denied"
            } else if recorder.state == .unavailable {
                notice = "On-device speech unavailable"
            }
        }
    }

    private func addPin(text: String) {
        let aspect = subjectAspect
        let location: CGPoint
        if let centroid = lastStrokeCentroid, let subjectImage {
            let width = max(subjectImage.size.width, 1)
            let height = max(subjectImage.size.height, 1)
            location = CGPoint(x: centroid.x / width, y: centroid.y / height)
        } else {
            location = CGPoint(x: 0.5, y: 0.5)
        }
        let pin = VoicePin(n: pins.count + 1, x: location.x, y: location.y,
                           aspectRatio: aspect, text: text)
        record(.voicePin(centroid: lastStrokeCentroid))
        pins.append(pin)
        lastStrokeCentroid = nil
    }

    private var subjectAspect: Double {
        guard let subjectImage,
              subjectImage.size.height > 0 else { return 1 }
        return subjectImage.size.width / subjectImage.size.height
    }

    /// Full-resolution compose: screenshot, vector shapes, and PencilKit
    /// ink, with pin coordinates converted to the image's normalized
    /// space.
    private func compose(image: UIImage) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: image.size, format: format)
        return renderer.image { context in
            image.draw(at: .zero)
            MarkupAnnotations.render(annotations: annotations,
                                      in: context.cgContext,
                                      pixelsWide: Double(image.size.width),
                                      pixelsHigh: Double(image.size.height))
            let ink = drawing.image(from: CGRect(origin: .zero, size: image.size), scale: 1)
            ink.draw(at: .zero)
        }
    }

    /// The single delivery pipeline: live target, live preferences, redacted
    /// and inset through `MobileBatchExporter`. Throws when redaction
    /// cannot be verified, so nothing leaves unredacted.
    private func exportBatch() async throws -> MobileBatchExporter.ExportedBatch? {
        let options = MobileAgentPreferences.ExportOptions.live()
        guard let input = exportInput(options: options) else { return nil }
        return try await MobileBatchExporter.export([input], target: MobileAgentPreferences.loadTarget(),
                                                    options: options)
    }

    private func exportInput(options: MobileAgentPreferences.ExportOptions) -> MobileBatchExporter.Input? {
        guard let subjectImage else { return nil }
        let composed = compose(image: subjectImage)
        return MobileBatchExporter.Input(
            id: screenshot.id,
            image: composed,
            originalBytes: composed.jpegData(compressionQuality: 0.95)?.count ?? 0,
            pins: pins,
            redact: options.autoRedact,
            includeOCR: options.includeOCR)
    }

    /// The shared failure copy for a fail-closed redaction stop.
    private static let redactionNotice = "Auto-redaction failed; nothing was exported"

    private func copyBundle() async {
        preparing = true
        defer { preparing = false }
        do {
            guard let batch = try await exportBatch() else {
                notice = "Copy needs the screenshot"
                return
            }
            let written = AgentCaptureBatch.write(batch.pasteItems, metadata: MobileAgentPreferences.ExportOptions.live().includeMetadata)
            notice = written ? "AI bundle copied" : "Copy failed"
        } catch is MobileSmartRedactor.RedactionError {
            notice = Self.redactionNotice
        } catch {
            notice = "Copy failed"
        }
    }

    private func presentDeckSend() async {
        preparing = true
        defer { preparing = false }
        do {
            guard let batch = try await exportBatch() else {
                notice = "Send needs the screenshot"
                return
            }
            deckBatch = batch
        } catch is MobileSmartRedactor.RedactionError {
            notice = Self.redactionNotice
        } catch {
            notice = "Send failed"
        }
    }

    /// Share runs through the exporter too — the same redaction, metadata
    /// strip, voice pins, and 2x insets as Copy and Send — so the share
    /// sheet never carries raw composed pixels.
    private func presentShare(proofCard: Bool = false) async {
        preparing = true
        defer { preparing = false }
        do {
            if proofCard {
                let options = MobileAgentPreferences.ExportOptions.live()
                guard let input = exportInput(options: options) else {
                    notice = "Share needs the screenshot"
                    return
                }
                sharedItems = try await ProofCardRenderer.shareItems(for: [input],
                                                                     target: MobileAgentPreferences.loadTarget(),
                                                                     options: options)
            } else {
                guard let batch = try await exportBatch() else {
                    notice = "Share needs the screenshot"
                    return
                }
                sharedItems = shareItems(for: batch)
            }
            sharePresented = true
        } catch is MobileSmartRedactor.RedactionError {
            notice = Self.redactionNotice
        } catch {
            notice = proofCard ? "Proof Card failed" : "Share failed"
        }
    }

    /// The share sheet's items: the prepared batch's images, never raw
    /// `compose(image:)` output.
    private func shareItems(for batch: MobileBatchExporter.ExportedBatch) -> [Any] {
        var items: [Any] = []
        for item in batch.pasteItems {
            if case .capture(let capture) = item {
                for part in capture.image.parts {
                    if let image = UIImage(data: part.bytes) {
                        items.append(image)
                    }
                }
            }
        }
        return items
    }
}

/// Numbered voice pin badge over the canvas.
private struct VoicePinBadge: View {
    let number: Int

    var body: some View {
        Text("\(number)")
            .font(.caption.weight(.bold))
            .foregroundStyle(.white)
            .frame(minWidth: 28, minHeight: 28)
            .background(Circle().fill(.red))
            .overlay {
                Circle().strokeBorder(.white, lineWidth: 2)
            }
            .accessibilityLabel("Voice pin \(number)")
    }
}
