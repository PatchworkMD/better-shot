import PencilKit
import Photos
import SwiftUI
import UIKit

/// The Apple Pencil markup studio: PencilKit ink with a finger/pencil
/// policy, smart arrow, circle, and redaction shape tools, spatial voice
/// pins numbered in speaking order (each carrying a 2x detail inset), and
/// one-tap delivery of the finished capture. Direct manipulation, no
/// modal dialogs; every touch target is at least 44 pt. Delivery goes
/// through the same exporter pipeline every time — Copy, Share, and Send —
/// so redaction, metadata stripping, and insets always apply.
struct MarkupStudioView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let screenshot: ScreenshotLibraryStore.Screenshot
    var onChange: (() -> Void)? = nil

    @State private var drawing = PKDrawing()
    @State private var annotations: [MarkupAnnotations.Shape] = []
    @State private var tool: MarkupTool = .pen
    @State private var penColor: PenColor = .red
    /// Live from Settings: pencil-only inking keeps palms off the canvas.
    @AppStorage(MobileAgentPreferences.pencilOnlyKey) private var pencilOnly = true
    @State private var pins: [VoicePin] = []
    @StateObject private var recorder = VoicePinRecorder()
    @State private var subjectImage: UIImage?
    @State private var lastStrokeCentroid: CGPoint?
    @State private var preparing = false
    @State private var sharePresented = false
    @State private var sharedItems: [Any] = []
    @State private var deckBatch: MobileBatchExporter.ExportedBatch?
    @State private var notice: String?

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
            ToolbarItem(placement: .topBarTrailing) {
                Button("Done") {
                    onChange?()
                    dismiss()
                }
            }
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
            PencilCanvasRepresentable(
                drawing: $drawing,
                tool: tool,
                penColor: penColor,
                pencilOnly: pencilOnly,
                onStrokeEnded: { centroid in
                    lastStrokeCentroid = centroid
                })
                .frame(width: image.size.width, height: image.size.height)
            ShapeCaptureLayer(tool: tool, imageSize: image.size, annotations: $annotations)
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
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                toolButton(.pen, label: "Pen", icon: "pencil.tip")
                if tool == .pen {
                    colorButton(.red)
                    colorButton(.amber)
                    colorButton(.blue)
                }
                toolButton(.eraser, label: "Erase", icon: "eraser")
                toolButton(.arrow, label: "Arrow", icon: "arrow.up.right")
                toolButton(.circle, label: "Circle", icon: "circle")
                toolButton(.redact, label: "Redact", icon: "rectangle.inset.filled")
                Divider().frame(height: 24)
                Toggle(isOn: $pencilOnly) {
                    Label("Pencil Only", systemImage: "pencil.and.scribble")
                }
                .toggleStyle(.button)
                .accessibilityLabel("Pencil Only")
                micButton
            }
            .padding(.horizontal)
            .padding(.vertical, 10)
        }
    }

    private func toolButton(_ tool: MarkupTool, label: String, icon: String) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
                self.tool = tool
            }
        } label: {
            Label(label, systemImage: icon)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .tint(self.tool == tool ? .red : .accentColor)
        .accessibilityAddTraits(self.tool == tool ? .isSelected : [])
    }

    private func colorButton(_ color: PenColor) -> some View {
        Button {
            penColor = color
        } label: {
            Circle()
                .fill(Color(color.uiColor))
                .frame(width: 24, height: 24)
                .overlay {
                    Circle().strokeBorder(.white, lineWidth: penColor == color ? 2 : 0)
                }
                .frame(minWidth: 44, minHeight: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(color.rawValue) pen")
    }

    private var micButton: some View {
        Button {
            Task { await toggleRecording() }
        } label: {
            Image(systemName: recorder.state == .recording ? "stop.circle.fill" : "mic.circle")
                .font(.title2)
                .foregroundStyle(recorder.state == .recording ? .red : .accentColor)
                .frame(minWidth: 44, minHeight: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(recorder.state == .recording ? "Stop Voice Pin" : "Add Voice Pin")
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
        .frame(height: 72)
    }

    private func pinEditor(_ pin: VoicePin) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Pin \(pin.n)")
                .font(.caption.weight(.semibold))
            TextField("Transcript", text: pinTextBinding(pin))
                .textFieldStyle(.roundedBorder)
                .frame(width: 220)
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
            stackedDeliveryBar
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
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
                    .accessibilityLabel("More Actions")
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
    }

    private var stackedDeliveryBar: some View {
        VStack(spacing: 10) {
            copyButton
                .frame(maxWidth: .infinity)
            Menu {
                Button {
                    Task { await presentShare() }
                } label: {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                Button {
                    Task { await presentDeckSend() }
                } label: {
                    Label("Send", systemImage: "macbook.and.iphone")
                }
                proofCardButton
            } label: {
                Label("More Actions", systemImage: "ellipsis.circle")
                    .frame(maxWidth: .infinity)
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
        }
        .disabled(preparing || subjectImage == nil)
    }

    private var shareButton: some View {
        Button {
            Task { await presentShare() }
        } label: {
            Label("Share", systemImage: "square.and.arrow.up")
        }
        .disabled(preparing || subjectImage == nil
                  || (pins.isEmpty && annotations.isEmpty && drawing.strokes.isEmpty))
    }

    private var sendButton: some View {
        Button {
            Task { await presentDeckSend() }
        } label: {
            Label("Send", systemImage: "macbook.and.iphone")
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

    private func loadSubject() async {
        guard subjectImage == nil else { return }
        subjectImage = await ScreenshotStoreBridge.fullImage(for: screenshot)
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
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
            pins.append(pin)
        }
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

/// Loads full-resolution markup subjects from the photo library without
/// ever writing back.
@MainActor
enum ScreenshotStoreBridge {
    static func fullImage(for screenshot: ScreenshotLibraryStore.Screenshot) async -> UIImage? {
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = false
        options.deliveryMode = .highQualityFormat
        return await withCheckedContinuation { continuation in
            let manager = PHCachingImageManager()
            manager.requestImage(for: screenshot.asset,
                                 targetSize: CGSize(width: 8192, height: 8192),
                                 contentMode: .aspectFit,
                                 options: options) { image, _ in
                continuation.resume(returning: image)
            }
        }
    }
}
