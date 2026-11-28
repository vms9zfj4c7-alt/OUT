import Foundation

#if canImport(ActivityKit)
import ActivityKit

/// État de cycle de vie du transfert affiché sur l'écran verrouillé et la Dynamic Island.
@available(iOS 16.2, *)
enum FTPTransferActivityPhase: String, Codable, Hashable {
    case transferring
    case completed
    case cancelled
    case failed
}

/// Attributs partagés entre l'app OUT et l'extension WidgetKit (Live Activity + Dynamic Island).
@available(iOS 16.2, *)
struct FTPTransferActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        var filename: String
        var isUpload: Bool
        var serverLabel: String
        var queueSummary: String?
        var progress: Double?
        var progressPercent: Int?
        var bytesText: String
        var speedText: String
        var etaText: String?
        var phase: FTPTransferActivityPhase
        var statusNote: String?
    }

    var sessionID: String
}
#endif
