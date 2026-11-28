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

/// Pilote les Live Activities (écran verrouillé + Dynamic Island, iOS 16.2+) sans jamais bloquer les transferts.
@MainActor
final class FTPLiveActivityManager {
    private var lastUpdateAt: CFAbsoluteTime = 0
    private var delayedStartTask: Task<Void, Never>?
    private var latestTask: FTPTransferTask?
    private var latestServerLabel: String = ""
    private var isForeground: Bool = true
    private var activeSessionID: UUID?

    #if canImport(ActivityKit)
    @available(iOS 16.2, *)
    private static var activeActivity: Activity<FTPTransferActivityAttributes>?

    @available(iOS 16.2, *)
    private static var endCleanupTask: Task<Void, Never>?
    #endif

    func handleScenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .active:
            isForeground = true
            if latestTask == nil {
                dismissCompletedActivitiesImmediately()
            } else if let task = latestTask {
                forceSyncIfActive(task: task)
            }
        case .inactive:
            isForeground = false
            // Dernière fenêtre autorisée avant passage en arrière-plan pour enregistrer l'activité si pas encore lancée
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
        guard #available(iOS 16.2, *) else { return }

        guard let task else {
            delayedStartTask?.cancel()
            delayedStartTask = nil
            latestTask = nil
            activeSessionID = nil
            return
        }

        latestTask = task
        latestServerLabel = serverLabel
        if activeSessionID == nil {
            activeSessionID = task.id
        }

        #if canImport(ActivityKit)
        if Self.activeActivity != nil {
            // Changement d'élément dans un lot ou passage de « Préparation » au fichier réel : mise à jour immédiate
            let state = makeContentState(from: task, serverLabel: serverLabel, phase: .transferring, statusNote: nil)
            lastUpdateAt = CFAbsoluteTimeGetCurrent()
            pushUpdate(state: state)
            return
        }
        #endif

        let isSubstantial = (task.totalBytes ?? 0) >= 4_000_000 || isBatchSession || !isForeground
        if isSubstantial {
            delayedStartTask?.cancel()
            delayedStartTask = nil
            startActivityNowIfPermitted(task: task, serverLabel: serverLabel)
        } else if delayedStartTask == nil {
            let capturedSession = activeSessionID
            delayedStartTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 900_000_000)
                guard !Task.isCancelled, let self else { return }
                guard self.activeSessionID == capturedSession, let currentTask = self.latestTask else { return }
                self.startActivityNowIfPermitted(task: currentTask, serverLabel: self.latestServerLabel)
            }
        }
    }

    func handleProgressUpdate(task: FTPTransferTask, serverLabel: String) {
        guard #available(iOS 16.2, *) else { return }
        latestTask = task
        latestServerLabel = serverLabel

        #if canImport(ActivityKit)
        guard Self.activeActivity != nil else { return }
        let now = CFAbsoluteTimeGetCurrent()
        // Limite les mises à jour IPC ActivityKit à ~1 Hz pour économiser la batterie et éviter le throttling iOS
        guard (now - lastUpdateAt) >= 0.95 else { return }
        lastUpdateAt = now
        let state = makeContentState(from: task, serverLabel: serverLabel, phase: .transferring, statusNote: nil)
        pushUpdate(state: state)
        #endif
    }

    func handleTransferEnded(outcome: FTPTransferLiveOutcome) {
        delayedStartTask?.cancel()
        delayedStartTask = nil
        let finalTask = latestTask
        let serverLabel = latestServerLabel
        latestTask = nil
        activeSessionID = nil

        guard #available(iOS 16.2, *) else { return }
        #if canImport(ActivityKit)
        guard let activity = Self.activeActivity else { return }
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
            statusNote: note
        )

        let dismissalPolicy: ActivityUIDismissalPolicy
        if case .cancelled = outcome {
            dismissalPolicy = .immediate
        } else {
            let lingerSeconds: TimeInterval = isForeground ? 3.5 : 12.0
            dismissalPolicy = .after(Date().addingTimeInterval(lingerSeconds))
        }

        Self.endCleanupTask?.cancel()
        Self.endCleanupTask = Task {
            let content = ActivityContent(state: finalState, staleDate: nil)
            await activity.end(content, dismissalPolicy: dismissalPolicy)
        }
        #endif
    }

    private func startActivityNowIfPermitted(task: FTPTransferTask, serverLabel: String) {
        guard #available(iOS 16.2, *) else { return }
        #if canImport(ActivityKit)
        guard Self.activeActivity == nil else { return }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }

        // Nettoie d'éventuelles anciennes activités terminées avant d'en créer une nouvelle
        for existing in Activity<FTPTransferActivityAttributes>.activities {
            if existing.content.state.phase != .transferring {
                Task {
                    await existing.end(existing.content, dismissalPolicy: .immediate)
                }
            } else {
                // Réutilise une activité déjà en cours si présente
                Self.activeActivity = existing
                forceSyncIfActive(task: task)
                return
            }
        }

        let attributes = FTPTransferActivityAttributes(sessionID: (activeSessionID ?? task.id).uuidString)
        let state = makeContentState(from: task, serverLabel: serverLabel, phase: .transferring, statusNote: nil)
        let content = ActivityContent(state: state, staleDate: nil)

        do {
            let created = try Activity.request(attributes: attributes, content: content, pushType: nil)
            Self.activeActivity = created
            lastUpdateAt = CFAbsoluteTimeGetCurrent()
        } catch {
            // Silencieux : Apple bloque Activity.request() si l'app est déjà complètement en arrière-plan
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
        let content = ActivityContent(state: state, staleDate: nil)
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
            statusNote: statusNote
        )
    }
    #endif
}
