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
    let store: ScreenshotLibraryStore
    let settingsPresented: Bool
    let markupRequest: UUID?

    @State private var target = MobileAgentPreferences.loadTarget()
    @State private var prepared: MobileBatchExporter.ExportedBatch?
    @State private var preparedKey: BatchCacheKey?
    @State private var preparing = false
    @State private var presentation: Presentation?
    @State private var notice: String?

    private enum Presentation: Identifiable {
        case markup(ScreenshotLibraryStore.Screenshot)
        case share([Any])
        case deck(MobileBatchExporter.ExportedBatch)

        var id: String {
            switch self {
            case .markup(let screenshot): "markup:\(screenshot.id)"
            case .share: "share"
            case .deck: "deck"
            }
        }
    }

    // Live Settings values: every export reads these at export time, so a
    // toggle in Settings reaches the very next delivery without a relaunch.
    @AppStorage(AgentToolkitSettings.includeMetadataKey) private var includeMetadata = true

    @AppStorage(MobileAgentPreferences.autoRedactKey) private var autoRedact = true

    var body: some View {
        content
            .onChange(of: settingsPresented) { _, shown in
                guard !shown else { return }
                target = MobileAgentPreferences.loadTarget()
            }
            .task(id: selectionKey()) { await refreshSavingsForSelection() }
            .task(id: markupRequest) { handleMarkupRequest() }
            .onChange(of: store.hasAccess) { _, allowed in
                if allowed { handleMarkupRequest() }
            }
            .sheet(item: $presentation) { item in
                switch item {
                case .markup(let screenshot):
                    NavigationStack {
                        MarkupStudioView(screenshot: screenshot, store: store)
                    }
                case .share(let items):
                    ShareSheet(items: items)
                case .deck(let batch):
                    DeckSendSheet(batch: batch)
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        if !store.hasAccess {
            accessRecovery
        } else if store.screenshots.isEmpty {
            emptyState
        } else {
            reel
        }
    }

    private var accessRecovery: some View {
        ContentUnavailableView {
            Label("Photos Access Needed", systemImage: "lock.shield")
        } description: {
            Text("Allow Photos access to show your screenshot reel. BetterShot never writes to your library.")
        } actions: {
            if store.authorization == .notDetermined {
                Button {
                    Task { await store.requestAccess() }
                } label: {
                    Text("Enable Photos Access").frame(minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
            } else if store.authorization != .restricted {
                Button {
                    openSettings()
                } label: {
                    Text("Open Settings").frame(minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No Screenshots", systemImage: "photo.stack")
        } description: {
            Text(store.authorization == .limited
                 ? "Allow more photos in Settings to see screenshots outside your selection."
                 : "Take a screenshot and it will appear here automatically.")
        } actions: {
            if store.authorization == .limited {
                Button {
                    openSettings()
                } label: {
                    Text("Open Settings").frame(minHeight: 44)
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private var reel: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 12) {
                    if let screenshot = store.selected.first ?? store.screenshots.first {
                        heroStage(screenshot, height: min(420, max(140, proxy.size.height * 0.48)))
                    }
                    filmstrip
                    targetBar
                    if store.authorization == .limited {
                        limitedBanner
                    }
                }
                .frame(maxWidth: 820)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity)
            }
            .overlay(alignment: .bottom) {
                if let notice {
                    noticeView(notice)
                        .allowsHitTesting(false)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                deliveryBar
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity)
                    .background(.regularMaterial)
            }
        }
    }

    private func heroStage(_ screenshot: ScreenshotLibraryStore.Screenshot, height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                openMarkup(screenshot)
            } label: {
                ScreenshotPreview {
                    await store.image(for: screenshot, targetSize: CGSize(width: 1600, height: 1600))
                }
                .id(screenshot.id)
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 18))
                .clipShape(RoundedRectangle(cornerRadius: 18))
                .contentShape(RoundedRectangle(cornerRadius: 18))
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "pencil.tip")
                        .padding(10)
                        .background(.regularMaterial, in: Circle())
                        .padding(10)
                        .accessibilityHidden(true)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open screenshot in Markup Studio")
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { heroStatus; Spacer(minLength: 8); savingsBadgeSlot }
                VStack(alignment: .leading, spacing: 6) {
                    heroStatus
                    savingsBadgeSlot
                }
            }
            .font(.footnote.weight(.semibold))
        }
        .padding(.horizontal)
    }

    private var heroStatus: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { shieldBadge; selectionBadge }
            VStack(alignment: .leading, spacing: 4) { shieldBadge; selectionBadge }
        }
    }

    private var shieldBadge: some View {
        Label(autoRedact ? "Auto-Redact On" : "Auto-Redact Off",
              systemImage: autoRedact ? "checkmark.shield.fill" : "shield.slash")
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(autoRedact ? Color.green : Color.secondary)
    }

    private var selectionBadge: some View {
        Text("\(store.orderedSelection.count) selected")
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.quaternary, in: Capsule())
    }

    private var savingsBadgeSlot: some View {
        savingsStatus
            .frame(minHeight: 26, alignment: .leading)
    }

    @ViewBuilder
    private var savingsStatus: some View {
        if let batch = prepared, preparedKey == selectionKey() {
            let savings = DeckAgentSavings(
                urls: store.orderedSelection.map { URL(fileURLWithPath: $0) },
                originalBytes: batch.originalBytes, compactBytes: batch.compactBytes)
            if let summary = savings.summary {
                Text("\(DeckAgentSavings.compactSizeText(savings.originalBytes)) → \(summary)")
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.quaternary, in: Capsule())
                    .accessibilityLabel(savings.accessibilitySummary ?? summary)
            }
        }
    }

    private var filmstrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 8) {
                ForEach(store.screenshots) { screenshot in
                    ScreenshotCard(
                        screenshot: screenshot, badge: store.badge(for: screenshot.id),
                        load: { await store.image(for: screenshot, targetSize: CGSize(width: 240, height: 320)) }
                    ) {
                        store.toggle(screenshot.id)
                        impact()
                    }
                }
            }
            .padding(.horizontal)
        }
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
                    .frame(minHeight: 44)
            }
            .accessibilityLabel("Target Agent")
            .accessibilityValue(target.displayName)
            .onChange(of: target) { _, newValue in
                MobileAgentPreferences.storeTarget(newValue)
            }
            Spacer()
            if !store.orderedSelection.isEmpty {
                Button {
                    store.clearSelection()
                } label: {
                    Text("Clear").frame(minWidth: 44, minHeight: 44)
                }
                .font(.subheadline)
                .accessibilityLabel("Clear selection")
            }
        }
        .padding(.horizontal)
    }

    private var limitedBanner: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                Label("Only screenshots allowed in Photos settings appear.", systemImage: "photo.badge.checkmark")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer(minLength: 8)
                Button {
                    openSettings()
                } label: {
                    Text("Open Settings")
                        .lineLimit(1)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .font(.footnote.weight(.semibold))
            }
            VStack(alignment: .leading, spacing: 2) {
                Label("Only screenshots allowed in Photos settings appear.", systemImage: "photo.badge.checkmark")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button {
                    openSettings()
                } label: {
                    Text("Open Settings")
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .font(.footnote.weight(.semibold))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal)
    }

    private var deliveryBar: some View {
        ViewThatFits(in: .horizontal) {
            deliveryRow(copyTitle: "Copy AI Bundle", showOtherTitles: true)
            deliveryRow(copyTitle: "Copy AI Bundle", showOtherTitles: false)
            deliveryRow(copyTitle: "Copy", showOtherTitles: false)
            deliveryRow(copyTitle: nil, showOtherTitles: false)
        }
        .padding(.horizontal, 12)
    }

    private func deliveryRow(copyTitle: String?, showOtherTitles: Bool) -> some View {
        let copyDisabled = store.orderedSelection.isEmpty || preparing
        return HStack(spacing: 12) {
            copyButton(title: copyTitle)
                .labelStyle(ReelActionLabelStyle(iconOnly: copyTitle == nil,
                                                 isPrimary: true,
                                                 isEnabled: !copyDisabled))
            markupButton
                .labelStyle(ReelActionLabelStyle(iconOnly: !showOtherTitles))
            shareButton
                .labelStyle(ReelActionLabelStyle(iconOnly: !showOtherTitles))
            sendButton
                .labelStyle(ReelActionLabelStyle(iconOnly: !showOtherTitles))
            Menu {
                proofCardButton
            } label: {
                Group {
                    if preparing {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel("Preparing export")
                    } else {
                        Image(systemName: "ellipsis.circle")
                            .accessibilityLabel("More Actions")
                    }
                }
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .buttonStyle(.plain)
    }

    private var proofCardButton: some View {
        Button {
            Task { await presentShare(proofCard: true) }
        } label: {
            Label("Share Proof Card", systemImage: "doc.richtext")
        }
        .disabled(store.orderedSelection.isEmpty || preparing)
    }

    private func copyButton(title: String?) -> some View {
        Button {
            Task { await copyBundle() }
        } label: {
            Label(title ?? "Copy AI Bundle", systemImage: "doc.on.doc")
        }
        .accessibilityLabel("Copy AI Bundle")
        .disabled(store.orderedSelection.isEmpty || preparing)
    }

    private var shareButton: some View {
        Button {
            Task { await presentShare() }
        } label: {
            Label("Share", systemImage: "square.and.arrow.up")
        }
        .accessibilityLabel("Share")
        .disabled(store.orderedSelection.isEmpty || preparing)
    }

    private var sendButton: some View {
        Button {
            Task { await presentDeckSend() }
        } label: {
            Label("Send", systemImage: "macbook.and.iphone")
        }
        .accessibilityLabel("Send")
        .disabled(store.orderedSelection.isEmpty || preparing)
    }

    private var markupButton: some View {
        Button {
            if let screenshot = store.selected.first ?? store.screenshots.first {
                openMarkup(screenshot)
            }
        } label: {
            Label("Markup", systemImage: "pencil.tip")
        }
        .accessibilityLabel("Markup")
        .disabled(store.screenshots.isEmpty)
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }

    private func openMarkup(_ screenshot: ScreenshotLibraryStore.Screenshot) {
        impact()
        presentation = .markup(screenshot)
    }

    private func handleMarkupRequest() {
        guard let markupRequest, markupRequest == MobileShortcutRoute.shared.markupRequest,
              store.hasAccess else { return }
        store.refresh()
        MobileShortcutRoute.shared.markupRequest = nil
        if let newest = store.screenshots.first {
            openMarkup(newest)
        } else {
            notice = "Take a screenshot to open it in Markup Studio."
        }
    }

    private func impact() {
        guard !reduceMotion else { return }
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
    }

    private func noticeView(_ text: String) -> some View {
        Text(text)
            .font(.footnote.weight(.medium))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .liquidGlass()
            .clipShape(Capsule())
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
            .task(id: text) {
                try? await Task.sleep(for: .seconds(2.5))
                if !Task.isCancelled { notice = nil }
            }
    }

    /// Snapshots the current selection, target, and live preferences so every
    /// async result can be checked against the state it was built for.
    private func selectionKey() -> BatchCacheKey {
        BatchCacheKey(selection: store.orderedSelection, target: target,
                      options: MobileAgentPreferences.ExportOptions.live())
    }

    private func isCurrent(_ key: BatchCacheKey) -> Bool {
        key == selectionKey()
    }

    /// `.task(id:)` cancels this pass whenever the selection changes, so the
    /// short debounce coalesces rapid multi-select taps into one settled export.
    private func refreshSavingsForSelection() async {
        guard !Task.isCancelled else { return }
        do {
            try await Task.sleep(for: .milliseconds(200))
        } catch {
            return
        }
        guard !Task.isCancelled else { return }
        await refreshSavings()
    }

    /// Prepares (or reuses) the compact batch for the current selection,
    /// with every live preference applied. Redaction failures propagate:
    /// the batch is never built unredacted. Stale runs throw cancellation
    /// before committing cache state.
    private func currentBatch() async throws -> MobileBatchExporter.ExportedBatch? {
        try Task.checkCancellation()
        let options = MobileAgentPreferences.ExportOptions.live()
        let key = BatchCacheKey(selection: store.orderedSelection, target: target, options: options)
        if let prepared, preparedKey == key {
            return prepared
        }
        guard !key.selection.isEmpty else { return nil }
        let inputs = try await selectedInputs(options: options)
        try Task.checkCancellation()
        let exported = try await MobileBatchExporter.export(inputs, target: key.target, options: options)
        try Task.checkCancellation()
        guard isCurrent(key) else { throw CancellationError() }
        guard let batch = exported else { return nil }
        prepared = batch
        preparedKey = key
        return batch
    }

    private func selectedInputs(options: MobileAgentPreferences.ExportOptions) async throws -> [MobileBatchExporter.Input] {
        try Task.checkCancellation()
        var inputs: [MobileBatchExporter.Input] = []
        for screenshot in store.selected {
            try Task.checkCancellation()
            guard let data = await store.imageData(for: screenshot) else { continue }
            try Task.checkCancellation()
            guard let image = UIImage(data: data) else { continue }
            inputs.append(MobileBatchExporter.Input(
                id: screenshot.id, image: image, originalBytes: data.count,
                pins: [], redact: options.autoRedact, includeOCR: options.includeOCR))
        }
        try Task.checkCancellation()
        return inputs
    }

    /// The shared failure copy for a fail-closed redaction stop.
    private static let redactionNotice = "Auto-redaction failed; nothing was exported"

    private func refreshSavings() async {
        let key = selectionKey()
        do {
            _ = try await currentBatch()
        } catch is MobileSmartRedactor.RedactionError {
            guard !Task.isCancelled, isCurrent(key) else { return }
            notice = Self.redactionNotice
        } catch {
            // Delivery actions report errors when explicitly requested.
        }
    }

    private func copyBundle() async {
        let key = selectionKey()
        preparing = true
        defer {
            preparing = false
        }
        do {
            guard let batch = try await currentBatch() else {
                guard isCurrent(key) else { return }
                notice = "Copy needs a selection"
                return
            }
            guard isCurrent(key) else { return }
            let written = AgentCaptureBatch.write(batch.pasteItems, metadata: includeMetadata)
            notice = written ? "AI bundle copied" : "Copy failed"
            if !reduceMotion {
                UINotificationFeedbackGenerator().notificationOccurred(written ? .success : .error)
            }
        } catch is CancellationError {
            return
        } catch is MobileSmartRedactor.RedactionError {
            guard isCurrent(key) else { return }
            notice = Self.redactionNotice
        } catch {
            guard isCurrent(key) else { return }
            notice = "Copy failed"
        }
    }

    private func presentShare(proofCard: Bool = false) async {
        let key = selectionKey()
        preparing = true
        defer {
            preparing = false
        }
        do {
            let items: [Any]
            if proofCard {
                let options = key.options
                let inputs = try await selectedInputs(options: options)
                items = try await ProofCardRenderer.shareItems(for: inputs,
                                                               target: key.target, options: options)
            } else {
                guard let batch = try await currentBatch() else {
                    guard isCurrent(key) else { return }
                    notice = "Share needs a selection"
                    return
                }
                items = batch.shareItems
            }
            guard isCurrent(key) else { return }
            impact()
            presentation = .share(items)
        } catch is CancellationError {
            return
        } catch is MobileSmartRedactor.RedactionError {
            guard isCurrent(key) else { return }
            notice = Self.redactionNotice
        } catch {
            guard isCurrent(key) else { return }
            notice = proofCard ? "Proof Card failed" : "Share failed"
        }
    }

    private func presentDeckSend() async {
        let key = selectionKey()
        preparing = true
        defer {
            preparing = false
        }
        do {
            guard let batch = try await currentBatch() else {
                guard isCurrent(key) else { return }
                notice = "Send needs a selection"
                return
            }
            guard isCurrent(key) else { return }
            presentation = .deck(batch)
        } catch is CancellationError {
            return
        } catch is MobileSmartRedactor.RedactionError {
            guard isCurrent(key) else { return }
            notice = Self.redactionNotice
        } catch {
            guard isCurrent(key) else { return }
            notice = "Send failed"
        }
    }
}

private struct ReelActionLabelStyle: LabelStyle {
    var iconOnly: Bool
    var isPrimary = false
    var isEnabled = true

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon
            if !iconOnly {
                configuration.title
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, iconOnly ? 0 : 12)
        .frame(minWidth: 44, minHeight: 44)
        .foregroundStyle(isPrimary && isEnabled ? Color.white : Color.primary)
        .background(isPrimary && isEnabled ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary),
                    in: RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
    }
}

private struct ScreenshotPreview: View {
    let load: () async -> UIImage?
    @State private var image: UIImage?
    @State private var finished = false

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else if finished {
                Image(systemName: "photo").foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
        .accessibilityHidden(true)
        .task {
            let loaded = await load()
            guard !Task.isCancelled else { return }
            image = loaded
            finished = true
        }
    }
}

private struct ScreenshotCard: View {
    let screenshot: ScreenshotLibraryStore.Screenshot
    let badge: Int?
    let load: () async -> UIImage?
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            ScreenshotPreview(load: load)
                .frame(width: 56, height: 76)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay {
                    if badge != nil {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(Color.accentColor, lineWidth: 2)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if let badge {
                        Text("\(badge)")
                            .font(.caption2.bold())
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .frame(minWidth: 20, minHeight: 20)
                            .background(Color.accentColor, in: Circle())
                            .overlay {
                                Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1)
                            }
                            .padding(4)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Screenshot, \(screenshot.createdAt.formatted(date: .abbreviated, time: .shortened))")
        .accessibilityValue(badge.map { "Selection \($0)" } ?? "Unselected")
        .accessibilityAddTraits(badge == nil ? [] : .isSelected)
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
