import Photos
import SwiftUI
import UIKit

/// The instant reel: newest screenshots first, ordered multi-select badges,
/// the live Agent Toolkit savings pill, the target agent selector, and
/// one-tap delivery. Metadata loads without image bytes, so the reel is
/// on screen the moment the app opens. Delivery chrome adapts to width
/// and Dynamic Type: the primary action always fits, secondaries never
/// crowd, and every touch target stays at least 44 pt.
struct ScreenshotReelView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var store = ScreenshotLibraryStore()
    @State private var target = MobileAgentPreferences.loadTarget()
    @State private var savings: DeckAgentSavings?
    @State private var prepared: MobileBatchExporter.ExportedBatch?
    @State private var preparedKey: BatchCacheKey?
    @State private var preparing = false
    @State private var studioSubject: ScreenshotLibraryStore.Screenshot?
    @State private var sharePresented = false
    @State private var sharedItems: [Any] = []
    @State private var deckSubject: MobileBatchExporter.ExportedBatch?
    @State private var notice: String?

    // Live Settings values: every export reads these at export time, so a
    // toggle in Settings reaches the very next delivery without a relaunch.
    @AppStorage(AgentToolkitSettings.includeMetadataKey) private var includeMetadata = true

    @Binding var settingsPresented: Bool

    var body: some View {
        content
            .onChange(of: settingsPresented) { _, shown in
                guard !shown else { return }
                target = MobileAgentPreferences.loadTarget()
                prepared = nil
                preparedKey = nil
                Task { await refreshSavings() }
            }
            .task { await store.loadLatest() }
            .task(id: store.orderedSelection) { await refreshSavings() }
            .sheet(item: $studioSubject) { screenshot in
                MarkupStudioView(screenshot: screenshot) {
                    Task { await store.refresh() }
                }
            }
            .sheet(isPresented: $sharePresented) {
                ShareSheet(items: sharedItems)
            }
            .sheet(item: $deckSubject) { batch in
                DeckSendSheet(batch: batch)
            }
            .overlay(alignment: .bottom) {
                if let notice {
                    noticeView(notice)
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        if store.authorization == .denied || store.authorization == .restricted {
            accessRecovery
        } else if store.screenshots.isEmpty {
            emptyState
        } else {
            reel
        }
    }

    /// Denied or restricted photo access gets a real recovery path, never a
    /// misleading empty screenshot state.
    private var accessRecovery: some View {
        ContentUnavailableView {
            Label("Photos Access Needed", systemImage: "lock.shield")
        } description: {
            Text("BetterShot Mobile needs Photos access to show your screenshot reel. Nothing is ever written back to your library.")
        } actions: {
            Button("Open Settings") {
                openSettings()
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No Screenshots", systemImage: "photo.stack")
        } description: {
            Text("Take a screenshot and it appears here instantly. Photos access stays on device.")
        } actions: {
            Button {
                Task { await store.loadLatest() }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
        }
    }

    private var reel: some View {
        VStack(spacing: 12) {
            targetBar
            if store.authorization == .limited {
                limitedBanner
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(store.screenshots) { screenshot in
                        ScreenshotCard(
                            screenshot: screenshot,
                            badge: store.badge(for: screenshot.id),
                            load: { await store.image(for: screenshot, targetSize: cardSize) }
                        ) {
                            store.toggle(screenshot.id)
                        }
                    }
                }
                .padding(.horizontal)
            }
            if let savings {
                savingsPill(savings)
            }
            deliveryBar
        }
        .padding(.vertical, 8)
    }

    private var targetBar: some View {
        HStack {
            Menu {
                Picker("Target Agent", selection: $target) {
                    ForEach(AgentToolkitSettings.Target.allCases, id: \.self) { item in
                        Text(item.displayName).tag(item)
                    }
                }
            } label: {
                Label(target.displayName, systemImage: "brain")
                    .font(.subheadline.weight(.semibold))
            }
            .accessibilityLabel("Target Agent")
            .onChange(of: target) { _, newValue in
                MobileAgentPreferences.storeTarget(newValue)
                prepared = nil
                preparedKey = nil
            }
            Spacer()
            Button {
                Task { await store.refresh() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .accessibilityLabel("Refresh screenshots")
            .frame(minWidth: 44, minHeight: 44)
            if !store.orderedSelection.isEmpty {
                Button("Clear") {
                    store.clearSelection()
                }
                .font(.subheadline)
            }
        }
        .padding(.horizontal)
    }

    /// A clear banner for limited photo access, with the recovery path one
    /// tap away.
    private var limitedBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "photo.badge.checkmark")
                .foregroundStyle(.secondary)
            Text("Limited Photos access: only screenshots you selected appear.")
                .font(.footnote)
            Spacer()
            Button("Open Settings") {
                openSettings()
            }
            .font(.footnote.weight(.semibold))
        }
        .padding(.horizontal)
        .accessibilityElement(children: .combine)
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
    }

    private var compactDeliveryBar: some View {
        HStack(spacing: 12) {
            copyButton
            shareButton
            sendButton
            markupButton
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
                Button {
                    studioSubject = store.selected.first ?? store.screenshots.first
                } label: {
                    Label("Markup", systemImage: "pencil.tip")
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
        .disabled(store.orderedSelection.isEmpty || preparing)
    }

    private var copyButton: some View {
        Button {
            Task { await copyBundle() }
        } label: {
            Label("Copy Bundle", systemImage: "doc.on.doc")
        }
        .disabled(store.orderedSelection.isEmpty || preparing)
    }

    private var shareButton: some View {
        Button {
            Task { await presentShare() }
        } label: {
            Label("Share", systemImage: "square.and.arrow.up")
        }
        .disabled(store.orderedSelection.isEmpty || preparing)
    }

    private var sendButton: some View {
        Button {
            Task { await presentDeckSend() }
        } label: {
            Label("Send", systemImage: "macbook.and.iphone")
        }
        .disabled(store.orderedSelection.isEmpty || preparing)
    }

    private var markupButton: some View {
        Button {
            studioSubject = store.selected.first ?? store.screenshots.first
        } label: {
            Label("Markup", systemImage: "pencil.tip")
        }
        .disabled(store.screenshots.isEmpty)
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }

    private func savingsPill(_ savings: DeckAgentSavings) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkle.magnifyingglass")
            Text(pillText(savings))
                .monospacedDigit()
        }
        .font(.footnote.weight(.semibold))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .liquidGlass()
        .clipShape(Capsule())
        .accessibilityLabel(savings.accessibilitySummary ?? "")
        .transition(reduceMotion ? .opacity : .scale.combined(with: .opacity))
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

    private var cardSize: CGSize {
        CGSize(width: 148, height: 264)
    }

    /// The shared pill shape: `11.4 MB → 310 KB · -97%`, original size into
    /// the Agent Toolkit savings summary.
    private func pillText(_ savings: DeckAgentSavings) -> String {
        guard let summary = savings.summary else { return "" }
        return "\(DeckAgentSavings.compactSizeText(savings.originalBytes)) → \(summary)"
    }

    /// The prepared batch's images as share items, so the share sheet
    /// carries exactly what Copy and Send carry.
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

    /// Prepares (or reuses) the compact batch for the current selection,
    /// with every live preference applied. Redaction failures propagate:
    /// the batch is never built unredacted.
    private func currentBatch() async throws -> MobileBatchExporter.ExportedBatch? {
        let options = MobileAgentPreferences.ExportOptions.live()
        let key = BatchCacheKey(selection: store.orderedSelection, target: target, options: options)
        if let prepared, preparedKey == key {
            return prepared
        }
        guard !store.orderedSelection.isEmpty else { return nil }
        let inputs = await selectedInputs(options: options)
        guard let batch = try await MobileBatchExporter.export(inputs, target: key.target, options: options) else { return nil }
        prepared = batch
        preparedKey = key
        return batch
    }

    private func selectedInputs(options: MobileAgentPreferences.ExportOptions) async -> [MobileBatchExporter.Input] {
        var inputs: [MobileBatchExporter.Input] = []
        for screenshot in store.selected {
            guard let data = await store.imageData(for: screenshot),
                  let image = UIImage(data: data) else { continue }
            inputs.append(MobileBatchExporter.Input(
                id: screenshot.id, image: image, originalBytes: data.count,
                pins: [], redact: options.autoRedact, includeOCR: options.includeOCR))
        }
        return inputs
    }

    /// The shared failure copy for a fail-closed redaction stop.
    private static let redactionNotice = "Auto-redaction failed; nothing was exported"

    private func refreshSavings() async {
        guard !store.orderedSelection.isEmpty else {
            savings = nil
            return
        }
        preparing = true
        defer { preparing = false }
        do {
            if let batch = try await currentBatch() {
                savings = DeckAgentSavings(
                    urls: store.orderedSelection.map { URL(fileURLWithPath: $0) },
                    originalBytes: batch.originalBytes,
                    compactBytes: batch.compactBytes)
            } else {
                savings = nil
            }
        } catch is MobileSmartRedactor.RedactionError {
            savings = nil
            notice = Self.redactionNotice
        } catch {
            savings = nil
        }
    }

    private func copyBundle() async {
        preparing = true
        defer { preparing = false }
        do {
            guard let batch = try await currentBatch() else {
                notice = "Copy needs a selection"
                return
            }
            let written = AgentCaptureBatch.write(batch.pasteItems, metadata: includeMetadata)
            notice = written ? "AI bundle copied" : "Copy failed"
        } catch is MobileSmartRedactor.RedactionError {
            notice = Self.redactionNotice
        } catch {
            notice = "Copy failed"
        }
    }

    private func presentShare(proofCard: Bool = false) async {
        preparing = true
        defer { preparing = false }
        do {
            if proofCard {
                let options = MobileAgentPreferences.ExportOptions.live()
                sharedItems = try await ProofCardRenderer.shareItems(for: selectedInputs(options: options),
                                                                     target: target, options: options)
            } else {
                guard let batch = try await currentBatch() else {
                    notice = "Share needs a selection"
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

    private func presentDeckSend() async {
        preparing = true
        defer { preparing = false }
        do {
            guard let batch = try await currentBatch() else {
                notice = "Send needs a selection"
                return
            }
            deckSubject = batch
        } catch is MobileSmartRedactor.RedactionError {
            notice = Self.redactionNotice
        } catch {
            notice = "Send failed"
        }
    }
}

/// One reel card: thumbnail, ordered selection badge, and a 44 pt minimum
/// touch target.
private struct ScreenshotCard: View {
    let screenshot: ScreenshotLibraryStore.Screenshot
    let badge: Int?
    let load: () async -> UIImage?
    let onTap: () -> Void

    @State private var thumbnail: UIImage?

    var body: some View {
        Button(action: onTap) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if let thumbnail {
                        Image(uiImage: thumbnail)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Rectangle()
                            .fill(.quaternary)
                    }
                }
                .frame(width: 148, height: 264)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                if let badge {
                    Text("\(badge)")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(minWidth: 24, minHeight: 24)
                        .background(Circle().fill(.red))
                        .padding(6)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Screenshot, \(badge.map { "badge \($0)" } ?? "unselected")")
        .task { thumbnail = await load() }
    }
}

/// UIKit share sheet wrapper.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
