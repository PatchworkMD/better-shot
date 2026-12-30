import Photos
import SwiftUI
import UIKit

/// The instant reel: newest screenshots first, ordered multi-select badges,
/// the live Agent Toolkit savings pill, the target agent selector, and
/// one-tap delivery. Metadata loads without image bytes, so the reel is
/// on screen the moment the app opens.
struct ScreenshotReelView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var store = ScreenshotLibraryStore()
    @State private var target = MobileAgentPreferences.loadTarget()
    @State private var savings: DeckAgentSavings?
    @State private var prepared: MobileBatchExporter.ExportedBatch?
    @State private var preparedKey: [String] = []
    @State private var preparing = false
    @State private var studioSubject: ScreenshotLibraryStore.Screenshot?
    @State private var sharePresented = false
    @State private var deckSubject: MobileBatchExporter.ExportedBatch?
    @State private var notice: String?

    var body: some View {
        content
            .task { await store.loadLatest() }
            .task(id: store.orderedSelection) { await refreshSavings() }
            .sheet(item: $studioSubject) { screenshot in
                MarkupStudioView(screenshot: screenshot, target: target) {
                    Task { await store.loadLatest() }
                }
            }
            .sheet(isPresented: $sharePresented) {
                ShareSheet(items: shareItems())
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
        if store.screenshots.isEmpty {
            emptyState
        } else {
            reel
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No Screenshots", systemImage: "photo.stack")
        } description: {
            Text("Take a screenshot and it appears here instantly. Photos access stays on device.")
        }
    }

    private var reel: some View {
        VStack(spacing: 12) {
            targetBar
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
                preparedKey = []
            }
            Spacer()
            if !store.orderedSelection.isEmpty {
                Button("Clear") {
                    store.clearSelection()
                }
                .font(.subheadline)
            }
        }
        .padding(.horizontal)
    }

    private var deliveryBar: some View {
        HStack(spacing: 12) {
            Button {
                Task { await copyBundle() }
            } label: {
                Label("Copy Bundle", systemImage: "doc.on.doc")
            }
            .disabled(store.orderedSelection.isEmpty || preparing)

            Button {
                Task { await presentShare() }
            } label: {
                Label("Share", systemImage: "square.and.arrow.up")
            }
            .disabled(store.orderedSelection.isEmpty || preparing)

            Button {
                Task { await presentDeckSend() }
            } label: {
                Label("Send", systemImage: "macbook.and.iphone")
            }
            .disabled(store.orderedSelection.isEmpty || preparing)

            Button {
                studioSubject = store.selected.first ?? store.screenshots.first
            } label: {
                Label("Markup", systemImage: "pencil.tip")
            }
            .disabled(store.screenshots.isEmpty)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .padding(.horizontal)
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

    private func shareItems() -> [Any] {
        var items: [Any] = []
        if let prepared {
            for item in prepared.pasteItems {
                if case .capture(let capture) = item {
                    for part in capture.image.parts {
                        if let image = UIImage(data: part.bytes) {
                            items.append(image)
                        }
                    }
                }
            }
        }
        return items
    }

    /// Prepares (or reuses) the compact batch for the current selection.
    private func currentBatch() async -> MobileBatchExporter.ExportedBatch? {
        if let prepared, preparedKey == store.orderedSelection {
            return prepared
        }
        guard !store.orderedSelection.isEmpty else { return nil }
        var inputs: [MobileBatchExporter.Input] = []
        for screenshot in store.selected {
            guard let data = await store.imageData(for: screenshot),
                  let image = UIImage(data: data) else { continue }
            inputs.append(MobileBatchExporter.Input(
                id: screenshot.id, image: image, originalBytes: data.count,
                pins: [], redact: true, includeOCR: true))
        }
        guard let batch = await MobileBatchExporter.export(inputs, target: target) else { return nil }
        prepared = batch
        preparedKey = store.orderedSelection
        return batch
    }

    private func refreshSavings() async {
        guard !store.orderedSelection.isEmpty else {
            savings = nil
            return
        }
        preparing = true
        defer { preparing = false }
        if let batch = await currentBatch() {
            savings = DeckAgentSavings(
                urls: store.orderedSelection.map { URL(fileURLWithPath: $0) },
                originalBytes: batch.originalBytes,
                compactBytes: batch.compactBytes)
        }
    }

    private func copyBundle() async {
        preparing = true
        defer { preparing = false }
        guard let batch = await currentBatch() else {
            notice = "Copy needs a selection"
            return
        }
        let written = AgentCaptureBatch.write(batch.pasteItems, metadata: true)
        notice = written ? "AI bundle copied" : "Copy failed"
    }

    private func presentShare() async {
        preparing = true
        defer { preparing = false }
        guard await currentBatch() != nil else {
            notice = "Share needs a selection"
            return
        }
        sharePresented = true
    }

    private func presentDeckSend() async {
        preparing = true
        defer { preparing = false }
        guard let batch = await currentBatch() else {
            notice = "Send needs a selection"
            return
        }
        deckSubject = batch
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
