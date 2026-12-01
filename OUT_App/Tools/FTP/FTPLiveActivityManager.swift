import Foundation
import SwiftUI

#if canImport(ActivityKit)
import ActivityKit
#endif

/// Résultat final transmis à la Live Activity à la fin d'un transfert ou d'un lot.
enum FTPTransferLiveOutcome: Equatable {
    case completed(summary: String)
    case cancelled
    case failed
}

/// État de diagnostic des Live Activities (utile sur écran verrouillé / iPhone sans Dynamic Island).
struct FTPLiveActivityDiagnostic: Equatable {
    enum Level: Equatable {
        case active
        case ready
        case disabledInSettings
        case extensionMissing
        case failed(String)
        case unsupportedOS
    }

    let level: Level
    let isExtensionPresent: Bool
    let areActivitiesEnabled: Bool
    let activeCount: Int
    let statusTitle: String
    let detailMessage: String

    var isHealthy: Bool {
        switch level {
        case .active, .ready:
            return true
        default:
            return false
        }
    }
}

/// Pilote les Live Activities (écran verrouillé + Dynamic Island, iOS 16.2+) sans jamais bloquer les transferts.
@MainActor
final class FTPLiveActivityManager {
    private var lastUpdateAt: CFAbsoluteTime = 0
    private var transferStartedAt: CFAbsoluteTime = 0
    private var latestTask: FTPTransferTask?
    private var latestServerLabel: String = ""
    private var isForeground: Bool = true
    private var activeSessionID: UUID?
    private var testActivityTask: Task<Void, Never>?
    private var lastRequestError: String?
    private var customization: OUTWidgetCustomization = OUTWidgetSharedStorage.loadCustomization()

    var onDiagnosticChanged: ((FTPLiveActivityDiagnostic) -> Void)?
    var onLog: ((FTPLogEntry.Direction, String) -> Void)?

    /// Met à jour les préférences visuelles des widgets et rafraîchit immédiatement l'Activité en direct en cours.
    func updateCustomization(_ next: OUTWidgetCustomization) {
        customization = next
        guard #available(iOS 16.2, *) else { return }
        #if canImport(ActivityKit)
        guard let activity = Self.activeActivity else { return }
        if let latestTask {
            let state = makeContentState(from: latestTask, serverLabel: latestServerLabel, phase: .transferring, statusNote: nil)
            lastUpdateAt = CFAbsoluteTimeGetCurrent()
            pushUpdate(state: state)
            return
        }
        var current = activity.content.state
        current.accentThemeRaw = next.accentTheme.rawValue
        current.surfaceStyleRaw = next.surfaceStyle.rawValue
        current.showSpeed = next.showSpeed
        current.showETA = next.showETA
        current.showServer = next.showServer
        current.showQueue = next.showQueue
        pushUpdate(state: current)
        #endif
    }

    #if canImport(ActivityKit)
    @available(iOS 16.2, *)
    private static var activeActivity: Activity<FTPTransferActivityAttributes>?

    @available(iOS 16.2, *)
    private static var endCleanupTask: Task<Void, Never>?
    #endif

    static func isWidgetExtensionEmbedded() -> Bool {
        guard let plugInsURL = Bundle.main.builtInPlugInsURL else { return false }
        let extURL = plugInsURL.appendingPathComponent("OUTLiveActivity.appex")
        return FileManager.default.fileExists(atPath: extURL.path)
    }

    func currentDiagnostic() -> FTPLiveActivityDiagnostic {
        let extPresent = Self.isWidgetExtensionEmbedded()
        guard #available(iOS 16.2, *) else {
            return FTPLiveActivityDiagnostic(
                level: .unsupportedOS,
                isExtensionPresent: extPresent,
                areActivitiesEnabled: false,
                activeCount: 0,
                statusTitle: "iOS 16.2 requis",
                detailMessage: "Les Activités en direct nécessitent iOS 16.2 ou plus récent."
            )
        }

        #if canImport(ActivityKit)
        let enabled = ActivityAuthorizationInfo().areActivitiesEnabled
        let count = Activity<FTPTransferActivityAttributes>.activities.count

        if !extPresent {
            return FTPLiveActivityDiagnostic(
                level: .extensionMissing,
                isExtensionPresent: false,
                areActivitiesEnabled: enabled,
                activeCount: count,
                statusTitle: "Extension absente de l'app",
                detailMessage: "OUTLiveActivity.appex n'est pas installée (souvent supprimée par Sideloadly/AltStore). Signez et conservez les extensions lors de l'installation de l'IPA."
            )
        }

        if !enabled {
            return FTPLiveActivityDiagnostic(
                level: .disabledInSettings,
                isExtensionPresent: true,
                areActivitiesEnabled: false,
                activeCount: count,
                statusTitle: "Désactivée dans Réglages",
                detailMessage: "Active Réglages > OUT > Activités en direct, puis Réglages > Face ID et code > Activités en direct pour l'écran verrouillé."
            )
        }

        if let err = lastRequestError {
            return FTPLiveActivityDiagnostic(
                level: .failed(err),
                isExtensionPresent: true,
                areActivitiesEnabled: true,
                activeCount: count,
                statusTitle: "Refusée par iOS",
                detailMessage: "\(err). Vérifie que l'extension OUTLiveActivity est bien signée et autorisée sur l'écran verrouillé (Réglages > Face ID et code)."
            )
        }

        if Self.activeActivity != nil || count > 0 {
            return FTPLiveActivityDiagnostic(
                level: .active,
                isExtensionPresent: true,
                areActivitiesEnabled: true,
                activeCount: max(1, count),
                statusTitle: "Active sur l'écran verrouillé",
                detailMessage: "Verrouille l'iPhone ou reviens sur l'écran d'accueil : la progression s'affiche sur l'écran verrouillé (vérifie aussi Réglages > Face ID et code > Activités en direct)."
            )
        }

        return FTPLiveActivityDiagnostic(
            level: .ready,
            isExtensionPresent: true,
            areActivitiesEnabled: true,
            activeCount: 0,
            statusTitle: "Prête",
            detailMessage: "S'affiche automatiquement sur l'écran verrouillé dès qu'un transfert FTP démarre."
        )
        #else
        return FTPLiveActivityDiagnostic(
            level: .unsupportedOS,
            isExtensionPresent: extPresent,
            areActivitiesEnabled: false,
            activeCount: 0,
            statusTitle: "Indisponible",
            detailMessage: "Framework ActivityKit indisponible."
        )
        #endif
    }

    func notifyDiagnostic() {
        onDiagnosticChanged?(currentDiagnostic())
    }

    func handleScenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .active:
            isForeground = true
            if latestTask == nil {
                dismissCompletedActivitiesImmediately()
            } else if let task = latestTask {
                startActivityNowIfPermitted(task: task, serverLabel: latestServerLabel)
                forceSyncIfActive(task: task)
            }
            notifyDiagnostic()
        case .inactive:
            isForeground = false
            if let task = latestTask {
                startActivityNowIfPermitted(task: task, serverLabel: latestServerLabel)
                forceSyncIfActive(task: task)
            }
        case .background:
            isForeground = false
            if let task = latestTask {
                forceSyncIfActive(task: task)
            }
        @unknown default:
            break
        }
    }

    func handleTaskChanged(task: FTPTransferTask?, serverLabel: String, isBatchSession: Bool) {
        _ = isBatchSession
        guard #available(iOS 16.2, *) else { return }

        guard let task else {
            latestTask = nil
            activeSessionID = nil
            notifyDiagnostic()
            return
        }

        testActivityTask?.cancel()
        testActivityTask = nil

        if activeSessionID == nil {
            activeSessionID = task.id
            transferStartedAt = CFAbsoluteTimeGetCurrent()
            lastRequestError = nil
        }

        latestTask = task
        latestServerLabel = serverLabel

        #if canImport(ActivityKit)
        if Self.activeActivity != nil {
            let state = makeContentState(from: task, serverLabel: serverLabel, phase: .transferring, statusNote: nil)
            lastUpdateAt = CFAbsoluteTimeGetCurrent()
            pushUpdate(state: state)
            notifyDiagnostic()
            return
        }
        #endif

        // Démarre immédiatement pendant que l'app est au premier plan (.active),
        // afin que la Live Activity soit déjà enregistrée avant le verrouillage de l'écran.
        startActivityNowIfPermitted(task: task, serverLabel: serverLabel)
        notifyDiagnostic()
    }

    func handleProgressUpdate(task: FTPTransferTask, serverLabel: String) {
        guard #available(iOS 16.2, *) else { return }
        latestTask = task
        latestServerLabel = serverLabel

        #if canImport(ActivityKit)
        if Self.activeActivity == nil, isForeground {
            startActivityNowIfPermitted(task: task, serverLabel: serverLabel)
        }
        guard Self.activeActivity != nil else { return }
        let now = CFAbsoluteTimeGetCurrent()
        // Limite les mises à jour IPC ActivityKit à ~1 Hz pour économiser la batterie et éviter le throttling iOS
        guard (now - lastUpdateAt) >= 0.9 else { return }
        lastUpdateAt = now
        let state = makeContentState(from: task, serverLabel: serverLabel, phase: .transferring, statusNote: nil)
        pushUpdate(state: state)
        #endif
    }

    func handleTransferEnded(outcome: FTPTransferLiveOutcome) {
        testActivityTask?.cancel()
        testActivityTask = nil

        let finalTask = latestTask
        let serverLabel = latestServerLabel
        let elapsed = CFAbsoluteTimeGetCurrent() - transferStartedAt
        latestTask = nil
        activeSessionID = nil

        guard #available(iOS 16.2, *) else { return }
        #if canImport(ActivityKit)
        guard let activity = Self.activeActivity else {
            notifyDiagnostic()
            return
        }
        Self.activeActivity = nil

        let currentState = activity.content.state
        let phase: FTPTransferActivityPhase
        let note: String
        let finalProgress: Double?
        let finalPercent: Int?
        let finalBytesText: String

        switch outcome {
        case .completed(let summary):
            phase = .completed
            note = summary
            finalProgress = 1.0
            finalPercent = 100
            if let total = finalTask?.totalBytes, total > 0 {
                let sz = OUTFormatters.formatSize(total)
                finalBytesText = "\(sz) / \(sz)"
            } else {
                finalBytesText = currentState.bytesText
            }
        case .cancelled:
            phase = .cancelled
            note = "Transfert annulé"
            finalProgress = currentState.progress
            finalPercent = currentState.progressPercent
            finalBytesText = currentState.bytesText
        case .failed:
            phase = .failed
            note = "Erreur de transfert"
            finalProgress = currentState.progress
            finalPercent = currentState.progressPercent
            finalBytesText = currentState.bytesText
        }

        let finalState = FTPTransferActivityAttributes.ContentState(
            filename: finalTask?.filename ?? currentState.filename,
            isUpload: (finalTask?.direction == .upload) ? true : currentState.isUpload,
            serverLabel: serverLabel.isEmpty ? currentState.serverLabel : serverLabel,
            queueSummary: finalTask?.queueSummary ?? currentState.queueSummary,
            progress: finalProgress,
            progressPercent: finalPercent,
            bytesText: finalBytesText,
            speedText: "",
            etaText: nil,
            phase: phase,
            statusNote: note,
            accentThemeRaw: customization.accentTheme.rawValue,
            surfaceStyleRaw: customization.surfaceStyle.rawValue,
            showSpeed: customization.showSpeed,
            showETA: customization.showETA,
            showServer: customization.showServer,
            showQueue: customization.showQueue
        )

        let dismissalPolicy: ActivityUIDismissalPolicy
        if case .cancelled = outcome {
            dismissalPolicy = .immediate
        } else if isForeground && elapsed < 1.5 {
            dismissalPolicy = .immediate
        } else {
            let lingerSeconds: TimeInterval = isForeground ? 4.0 : 15.0
            dismissalPolicy = .after(Date().addingTimeInterval(lingerSeconds))
        }

        Self.endCleanupTask?.cancel()
        Self.endCleanupTask = Task {
            let content = ActivityContent(state: finalState, staleDate: nil)
            await activity.end(content, dismissalPolicy: dismissalPolicy)
        }
        notifyDiagnostic()
        #endif
    }

    /// Lance une activité de démonstration de 15 s pour vérifier l'affichage sur l'écran verrouillé.
    func runLockScreenSelfTest() {
        guard latestTask == nil else {
            notifyDiagnostic()
            return
        }
        guard #available(iOS 16.2, *) else {
            notifyDiagnostic()
            return
        }

        testActivityTask?.cancel()
        lastRequestError = nil

        let demoID = UUID()
        activeSessionID = demoID
        transferStartedAt = CFAbsoluteTimeGetCurrent()
        let demoTask = FTPTransferTask(
            id: demoID,
            filename: "Test écran verrouillé OUT.bin",
            direction: .download,
            bytesTransferred: 12_000_000,
            totalBytes: 100_000_000,
            queueSummary: "Test",
            startedAt: transferStartedAt,
            bytesPerSecond: 6_200_000,
            estimatedRemainingSeconds: 14
        )
        startActivityNowIfPermitted(task: demoTask, serverLabel: "Verrouille l'iPhone maintenant")
        notifyDiagnostic()

        #if canImport(ActivityKit)
        guard Self.activeActivity != nil else {
            activeSessionID = nil
            return
        }

        testActivityTask = Task { [weak self] in
            for step in 1...15 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, let self, self.activeSessionID == demoID else { return }
                let transferred = Int64(12_000_000 + step * 5_800_000)
                let remaining = max(0, 15 - step)
                let tickTask = FTPTransferTask(
                    id: demoID,
                    filename: "Test écran verrouillé OUT.bin",
                    direction: .download,
                    bytesTransferred: min(transferred, 100_000_000),
                    totalBytes: 100_000_000,
                    queueSummary: "Test",
                    startedAt: self.transferStartedAt,
                    bytesPerSecond: 5_800_000,
                    estimatedRemainingSeconds: remaining > 0 ? remaining : nil
                )
                self.lastUpdateAt = CFAbsoluteTimeGetCurrent()
                let state = self.makeContentState(
                    from: tickTask,
                    serverLabel: "Test écran verrouillé",
                    phase: .transferring,
                    statusNote: nil
                )
                self.pushUpdate(state: state)
            }
            guard !Task.isCancelled, let self, self.activeSessionID == demoID else { return }
            self.activeSessionID = nil
            if let activity = Self.activeActivity {
                Self.activeActivity = nil
                let doneState = FTPTransferActivityAttributes.ContentState(
                    filename: "Test écran verrouillé OUT.bin",
                    isUpload: false,
                    serverLabel: "OUT",
                    queueSummary: "Test",
                    progress: 1.0,
                    progressPercent: 100,
                    bytesText: "100 Mo / 100 Mo",
                    speedText: "",
                    etaText: nil,
                    phase: .completed,
                    statusNote: "Affichage écran verrouillé OK",
                    accentThemeRaw: self.customization.accentTheme.rawValue,
                    surfaceStyleRaw: self.customization.surfaceStyle.rawValue,
                    showSpeed: self.customization.showSpeed,
                    showETA: self.customization.showETA,
                    showServer: self.customization.showServer,
                    showQueue: self.customization.showQueue
                )
                let content = ActivityContent(state: doneState, staleDate: nil)
                await activity.end(content, dismissalPolicy: .after(Date().addingTimeInterval(6.0)))
            }
            self.notifyDiagnostic()
        }
        #endif
    }

    private func startActivityNowIfPermitted(task: FTPTransferTask, serverLabel: String) {
        guard #available(iOS 16.2, *) else { return }
        #if canImport(ActivityKit)
        guard Self.activeActivity == nil else { return }

        guard Self.isWidgetExtensionEmbedded() else {
            lastRequestError = "Extension OUTLiveActivity.appex manquante dans l'application."
            onLog?(.err, "Live Activity impossible : \(lastRequestError!)")
            return
        }

        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            lastRequestError = "Activités en direct désactivées dans Réglages > OUT."
            onLog?(.info, lastRequestError!)
            return
        }

        // Annule un éventuel end() précédent avant de nettoyer et de créer la nouvelle activité
        Self.endCleanupTask?.cancel()
        Self.endCleanupTask = nil
        for existing in Activity<FTPTransferActivityAttributes>.activities {
            Task {
                await existing.end(existing.content, dismissalPolicy: .immediate)
            }
        }

        let attributes = FTPTransferActivityAttributes(sessionID: (activeSessionID ?? task.id).uuidString)
        let state = makeContentState(from: task, serverLabel: serverLabel, phase: .transferring, statusNote: nil)
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(35))

        do {
            let created = try Activity.request(attributes: attributes, content: content, pushType: nil)
            Self.activeActivity = created
            lastUpdateAt = CFAbsoluteTimeGetCurrent()
            lastRequestError = nil
            onLog?(.info, "Activité en direct démarrée (\(task.filename)).")
        } catch {
            lastRequestError = error.localizedDescription
            onLog?(.err, "Échec démarrage Activité en direct : \(error.localizedDescription)")
        }
        #endif
    }

    private func forceSyncIfActive(task: FTPTransferTask) {
        guard #available(iOS 16.2, *) else { return }
        #if canImport(ActivityKit)
        guard Self.activeActivity != nil else { return }
        lastUpdateAt = CFAbsoluteTimeGetCurrent()
        let state = makeContentState(from: task, serverLabel: latestServerLabel, phase: .transferring, statusNote: nil)
        pushUpdate(state: state)
        #endif
    }

    private func dismissCompletedActivitiesImmediately() {
        guard #available(iOS 16.2, *) else { return }
        #if canImport(ActivityKit)
        for existing in Activity<FTPTransferActivityAttributes>.activities where existing.content.state.phase != .transferring {
            Task {
                await existing.end(existing.content, dismissalPolicy: .immediate)
            }
        }
        #endif
    }

    #if canImport(ActivityKit)
    @available(iOS 16.2, *)
    private func pushUpdate(state: FTPTransferActivityAttributes.ContentState) {
        guard let activity = Self.activeActivity else { return }
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(35))
        Task {
            await activity.update(content)
        }
    }

    @available(iOS 16.2, *)
    private func makeContentState(
        from task: FTPTransferTask,
        serverLabel: String,
        phase: FTPTransferActivityPhase,
        statusNote: String?
    ) -> FTPTransferActivityAttributes.ContentState {
        let bytesText: String
        if let total = task.totalBytes, total > 0 {
            bytesText = "\(OUTFormatters.formatSize(task.bytesTransferred)) / \(OUTFormatters.formatSize(total))"
        } else {
            bytesText = OUTFormatters.formatSize(task.bytesTransferred)
        }

        let speedText = OUTFormatters.formatSpeed(task.bytesPerSecond)
        let etaText = task.formattedRemainingTime

        return FTPTransferActivityAttributes.ContentState(
            filename: task.filename,
            isUpload: task.direction == .upload,
            serverLabel: serverLabel,
            queueSummary: task.queueSummary,
            progress: task.progress,
            progressPercent: task.progressPercent,
            bytesText: bytesText,
            speedText: speedText,
            etaText: etaText,
            phase: phase,
            statusNote: statusNote,
            accentThemeRaw: customization.accentTheme.rawValue,
            surfaceStyleRaw: customization.surfaceStyle.rawValue,
            showSpeed: customization.showSpeed,
            showETA: customization.showETA,
            showServer: customization.showServer,
            showQueue: customization.showQueue
        )
    }
    #endif
}
