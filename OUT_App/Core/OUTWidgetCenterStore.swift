import Foundation
import Combine
import SwiftUI

#if canImport(WidgetKit)
import WidgetKit
#endif

/// Gestionnaire centralisé des widgets d'activité OUT (préférences, journal horodaté et synchronisation WidgetKit).
@MainActor
final class OUTWidgetCenterStore: ObservableObject {
    @Published var customization: OUTWidgetCustomization {
        didSet {
            guard !isApplyingNormalization, oldValue != customization else { return }
            persistCustomizationAndNotify()
        }
    }

    @Published private(set) var recentActivities: [OUTActivityEventItem]
    @Published private(set) var liveSnapshot: OUTWidgetSnapshot

    var onCustomizationChanged: ((OUTWidgetCustomization) -> Void)?

    private var isApplyingNormalization = false
    private var lastWidgetReloadAt: CFAbsoluteTime = 0
    private let maxStoredEvents = 24

    init() {
        var loadedCustom = OUTWidgetSharedStorage.loadCustomization()
        loadedCustom.normalizeKinds()
        self.customization = loadedCustom
        self.recentActivities = OUTWidgetSharedStorage.loadEvents()
        self.liveSnapshot = OUTWidgetSharedStorage.loadSnapshot()
    }

    func setWidget(_ kind: OUTActivityWidgetKind, enabled: Bool) {
        var copy = customization
        copy.setEnabled(kind, enabled)
        customization = copy
    }

    func toggleWidget(_ kind: OUTActivityWidgetKind) {
        setWidget(kind, enabled: !customization.isEnabled(kind))
    }

    func moveWidgets(from source: IndexSet, to destination: Int) {
        var ordered = customization.normalizedOrderedKinds
        ordered.move(fromOffsets: source, toOffset: destination)
        var copy = customization
        copy.orderedKinds = ordered
        customization = copy
    }

    func moveWidget(_ kind: OUTActivityWidgetKind, direction: Int) {
        var ordered = customization.normalizedOrderedKinds
        guard let currentIdx = ordered.firstIndex(of: kind) else { return }
        let targetIdx = currentIdx + direction
        guard targetIdx >= 0, targetIdx < ordered.count else { return }
        ordered.swapAt(currentIdx, targetIdx)
        var copy = customization
        copy.orderedKinds = ordered
        customization = copy
    }

    func resetDefaults() {
        customization = .default
    }

    func recordActivity(
        title: String,
        subtitle: String,
        detail: String? = nil,
        category: OUTActivityEventItem.Category,
        status: OUTActivityEventItem.Status
    ) {
        let entry = OUTActivityEventItem(
            title: title,
            subtitle: subtitle,
            detail: detail,
            timestamp: Date(),
            category: category,
            status: status
        )

        var updated = recentActivities
        updated.insert(entry, at: 0)
        if updated.count > maxStoredEvents {
            updated = Array(updated.prefix(maxStoredEvents))
        }
        recentActivities = updated
        OUTWidgetSharedStorage.saveEvents(updated)
        liveSnapshot.recentEvents = Array(updated.prefix(6))
        liveSnapshot.updatedAt = Date()
        persistSnapshot(forceReload: status != .running)
    }

    func clearHistory() {
        recentActivities = []
        OUTWidgetSharedStorage.saveEvents([])
        liveSnapshot.recentEvents = []
        liveSnapshot.updatedAt = Date()
        persistSnapshot(forceReload: true)
    }

    func syncRuntimeState(
        isFTPConnected: Bool,
        ftpServerLabel: String,
        wifiIPv4: String?,
        isVPNActive: Bool,
        localItems: [LocalFileItem],
        localTotalBytes: Int64,
        activeTask: FTPTransferTask?
    ) {
        let activeSummary: OUTWidgetSnapshot.ActiveTransferSummary?
        if let activeTask {
            let bytesText: String
            if let total = activeTask.totalBytes, total > 0 {
                bytesText = "\(OUTFormatters.formatSize(activeTask.bytesTransferred)) / \(OUTFormatters.formatSize(total))"
            } else {
                bytesText = OUTFormatters.formatSize(activeTask.bytesTransferred)
            }
            activeSummary = OUTWidgetSnapshot.ActiveTransferSummary(
                filename: activeTask.filename,
                isUpload: activeTask.direction == .upload,
                serverLabel: ftpServerLabel,
                progress: activeTask.progress,
                progressPercent: activeTask.progressPercent,
                bytesText: bytesText,
                speedText: OUTFormatters.formatSpeed(activeTask.bytesPerSecond),
                etaText: activeTask.formattedRemainingTime,
                queueSummary: activeTask.queueSummary
            )
        } else {
            activeSummary = nil
        }

        let sortedRecentLocal = localItems
            .filter { !$0.isDirectory }
            .sorted { ($0.modifiedDate ?? .distantPast) > ($1.modifiedDate ?? .distantPast) }

        let next = OUTWidgetSnapshot(
            updatedAt: Date(),
            isFTPConnected: isFTPConnected,
            ftpServerLabel: ftpServerLabel,
            wifiIPv4: wifiIPv4,
            isVPNActive: isVPNActive,
            localFilesCount: localItems.count,
            localTotalSizeText: OUTFormatters.formatSize(localTotalBytes),
            latestLocalFilename: sortedRecentLocal.first?.name,
            activeTransfer: activeSummary,
            recentEvents: Array(recentActivities.prefix(6)),
            nextCalendarEvents: liveSnapshot.nextCalendarEvents,
            todayMenu: liveSnapshot.todayMenu,
            torrentActiveDownloadsCount: liveSnapshot.torrentActiveDownloadsCount,
            latestTorrentDownloadName: liveSnapshot.latestTorrentDownloadName
        )

        guard next != liveSnapshot else { return }
        let transferPhaseChanged = (liveSnapshot.activeTransfer == nil) != (next.activeTransfer == nil)
            || liveSnapshot.isFTPConnected != next.isFTPConnected
            || liveSnapshot.localFilesCount != next.localFilesCount
        liveSnapshot = next
        persistSnapshot(forceReload: transferPhaseChanged)
    }

    func syncUpcomingCalendarEvents(_ summaries: [OUTWidgetSnapshot.UpcomingCalendarSummary]) {
        let trimmed = Array(summaries.prefix(4))
        guard liveSnapshot.nextCalendarEvents != trimmed else { return }
        liveSnapshot.nextCalendarEvents = trimmed
        liveSnapshot.updatedAt = Date()
        persistSnapshot(forceReload: true)
    }

    func syncCantineMenu(_ menu: OUTWidgetSnapshot.CantineTodaySummary?) {
        guard liveSnapshot.todayMenu != menu else { return }
        liveSnapshot.todayMenu = menu
        liveSnapshot.updatedAt = Date()
        persistSnapshot(forceReload: true)
    }

    func syncTorrentDownloads(activeCount: Int, latestName: String?) {
        guard liveSnapshot.torrentActiveDownloadsCount != activeCount
                || liveSnapshot.latestTorrentDownloadName != latestName else {
            return
        }
        liveSnapshot.torrentActiveDownloadsCount = activeCount
        liveSnapshot.latestTorrentDownloadName = latestName
        liveSnapshot.updatedAt = Date()
        persistSnapshot(forceReload: true)
    }

    private func persistCustomizationAndNotify() {
        var clean = customization
        clean.normalizeKinds()
        if clean != customization {
            isApplyingNormalization = true
            customization = clean
            isApplyingNormalization = false
        }
        OUTWidgetSharedStorage.saveCustomization(clean)
        onCustomizationChanged?(clean)
        persistSnapshot(forceReload: true)
    }

    private func persistSnapshot(forceReload: Bool) {
        OUTWidgetSharedStorage.saveSnapshot(liveSnapshot)
        #if canImport(WidgetKit)
        let now = CFAbsoluteTimeGetCurrent()
        if forceReload || (now - lastWidgetReloadAt) >= 4.0 {
            lastWidgetReloadAt = now
            WidgetCenter.shared.reloadAllTimelines()
        }
        #endif
    }
}
