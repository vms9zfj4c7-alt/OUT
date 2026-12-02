import Foundation
import SwiftUI

// MARK: - Catégories et formats de médias

enum MediaCategory: String, CaseIterable, Codable, Identifiable, Hashable {
    case movie = "movie"
    case game = "game"
    case series = "series"
    case other = "other"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .movie: return "Films"
        case .game: return "Jeux vidéo"
        case .series: return "Séries"
        case .other: return "Fichiers"
        }
    }

    var singularLabel: String {
        switch self {
        case .movie: return "Film"
        case .game: return "Jeu"
        case .series: return "Série"
        case .other: return "Fichier"
        }
    }

    var symbolName: String {
        switch self {
        case .movie: return "film.stack.fill"
        case .game: return "gamecontroller.fill"
        case .series: return "tv.fill"
        case .other: return "doc.fill"
        }
    }

    var accentColor: Color {
        switch self {
        case .movie: return .indigo
        case .game: return .purple
        case .series: return .pink
        case .other: return .blue
        }
    }
}

enum TorrentSourceKind: String, Codable, Hashable {
    case torrentFile
    case magnet
    case debridTransfer
    case mediaListFile
    case directLinks

    var displayLabel: String {
        switch self {
        case .torrentFile: return "Fichier .torrent"
        case .magnet: return "Lien Magnet"
        case .debridTransfer: return "Torrent Débrideur"
        case .mediaListFile: return "Liste de médias"
        case .directLinks: return "Liens directs"
        }
    }

    var symbolName: String {
        switch self {
        case .torrentFile: return "doc.badge.gearshape.fill"
        case .magnet: return "link.circle.fill"
        case .debridTransfer: return "bolt.horizontal.circle.fill"
        case .mediaListFile: return "list.bullet.rectangle.portrait.fill"
        case .directLinks: return "arrow.down.doc.fill"
        }
    }
}

// MARK: - Métadonnées extraites d'un nom de fichier

struct ParsedReleaseMetadata: Hashable, Codable {
    let normalizedTitle: String
    let mergeKey: String
    let mediaCategory: MediaCategory
    let year: String?
    let seasonEpisode: String?
    let platformOrSystem: String?
    let region: String?
    let languages: [String]
    let resolution: String?
    let qualityOrCodec: String?
    let revisionOrEdition: String?
    let fileFormat: String

    var versionHeadline: String {
        var parts: [String] = []
        if let region = region, !region.isEmpty { parts.append(region) }
        if !languages.isEmpty { parts.append(languages.joined(separator: "/")) }
        if let resolution = resolution, !resolution.isEmpty { parts.append(resolution) }
        if let platform = platformOrSystem, !platform.isEmpty, mediaCategory == .game {
            parts.append(platform)
        }
        if let revision = revisionOrEdition, !revision.isEmpty { parts.append(revision) }
        if parts.isEmpty {
            return fileFormat.isEmpty ? "Standard" : fileFormat
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Fichiers & arborescence détectée

struct TorrentFileEntry: Identifiable, Hashable, Codable {
    let id: String
    let fileIndex: Int
    let path: String
    let name: String
    let folderPath: String
    let pathComponents: [String]
    let sizeBytes: Int64
    let fileExtension: String
    let debridTorrentID: String?
    let debridFileID: String?
    let directURL: String?
    let parsed: ParsedReleaseMetadata

    var isJunkOrAuxiliary: Bool {
        let lowerName = name.lowercased()
        let lowerExt = fileExtension.lowercased()
        if ["nfo", "sfv", "md5", "sha1", "url", "lnk", "ds_store", "jpg", "jpeg", "png", "webp", "srt", "ass", "sub", "idx"].contains(lowerExt) {
            return true
        }
        if lowerExt == "txt" && sizeBytes > 0 && sizeBytes < 65_536 {
            return true
        }
        if lowerName.contains("sample.") || lowerName.hasPrefix("rarbg") {
            return true
        }
        return false
    }
}

struct TorrentFolderNode: Identifiable, Hashable {
    let id: String
    let name: String
    let fullPath: String
    let subfolders: [TorrentFolderNode]
    let files: [TorrentFileEntry]
    let totalBytes: Int64
    let totalFileCount: Int
}

struct TorrentSourceManifest: Identifiable, Hashable {
    let id: UUID
    let title: String
    let kind: TorrentSourceKind
    let infoHash: String?
    let magnetURI: String?
    let rawTorrentData: Data?
    let trackers: [String]
    let files: [TorrentFileEntry]
    let rootFolders: [TorrentFolderNode]
    let rootFiles: [TorrentFileEntry]
    let totalBytes: Int64
    let debridProvider: DebridProvider?
    let debridTorrentID: String?
    let debridStatus: String?
    let createdAt: Date
    let notes: String?

    var hasSingleDownloadableFile: Bool {
        files.count == 1
    }

    var detectedFolderCount: Int {
        func countFolders(_ nodes: [TorrentFolderNode]) -> Int {
            nodes.reduce(nodes.count) { $0 + countFolders($1.subfolders) }
        }
        return countFolders(rootFolders)
    }
}

// MARK: - Catalogue style Apple & Fusion des versions

struct MediaVersionBadge: Identifiable, Hashable {
    enum Tone: String, Hashable {
        case region
        case language
        case resolution
        case format
        case edition
        case system
    }

    let id: String
    let text: String
    let tone: Tone

    var tintColor: Color {
        switch tone {
        case .region: return .blue
        case .language: return .teal
        case .resolution: return .indigo
        case .format: return .purple
        case .edition: return .orange
        case .system: return .pink
        }
    }
}

struct MediaVersionOption: Identifiable, Hashable {
    let id: String
    let entry: TorrentFileEntry
    let versionTitle: String
    let badges: [MediaVersionBadge]
    let qualityScore: Int
}

struct MediaRichMetadata: Codable, Hashable {
    let title: String
    let originalTitle: String?
    let overview: String?
    let posterURL: String?
    let backdropURL: String?
    let releaseYear: String?
    let rating: Double?
    let genres: [String]
    let creatorOrStudio: String?
    let sourceLabel: String
    let isLogoArtwork: Bool
    let fetchedAt: Date

    init(
        title: String,
        originalTitle: String?,
        overview: String?,
        posterURL: String?,
        backdropURL: String?,
        releaseYear: String?,
        rating: Double?,
        genres: [String],
        creatorOrStudio: String?,
        sourceLabel: String,
        isLogoArtwork: Bool = false,
        fetchedAt: Date
    ) {
        self.title = title
        self.originalTitle = originalTitle
        self.overview = overview
        self.posterURL = posterURL
        self.backdropURL = backdropURL
        self.releaseYear = releaseYear
        self.rating = rating
        self.genres = genres
        self.creatorOrStudio = creatorOrStudio
        self.sourceLabel = sourceLabel
        self.isLogoArtwork = isLogoArtwork
        self.fetchedAt = fetchedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.title = try c.decode(String.self, forKey: .title)
        self.originalTitle = try c.decodeIfPresent(String.self, forKey: .originalTitle)
        self.overview = try c.decodeIfPresent(String.self, forKey: .overview)
        self.posterURL = try c.decodeIfPresent(String.self, forKey: .posterURL)
        self.backdropURL = try c.decodeIfPresent(String.self, forKey: .backdropURL)
        self.releaseYear = try c.decodeIfPresent(String.self, forKey: .releaseYear)
        self.rating = try c.decodeIfPresent(Double.self, forKey: .rating)
        self.genres = try c.decodeIfPresent([String].self, forKey: .genres) ?? []
        self.creatorOrStudio = try c.decodeIfPresent(String.self, forKey: .creatorOrStudio)
        self.sourceLabel = try c.decode(String.self, forKey: .sourceLabel)
        self.isLogoArtwork = try c.decodeIfPresent(Bool.self, forKey: .isLogoArtwork) ?? false
        self.fetchedAt = try c.decode(Date.self, forKey: .fetchedAt)
    }
}

struct SavedTorrentSource: Identifiable, Codable, Hashable {
    let id: UUID
    var title: String
    var folderName: String
    let kind: TorrentSourceKind
    let infoHash: String?
    let magnetURI: String?
    let storedPayloadFileName: String?
    let fileCount: Int
    let totalBytes: Int64
    let savedAt: Date
}

struct CatalogMediaGroup: Identifiable, Hashable {
    let id: String
    let displayTitle: String
    let category: MediaCategory
    let year: String?
    let platformHint: String?
    let versions: [MediaVersionOption]
    var metadata: MediaRichMetadata?

    var isMergedMultipleVersions: Bool {
        versions.count > 1
    }

    var primaryVersion: MediaVersionOption? {
        versions.first
    }

    var totalCombinedBytes: Int64 {
        versions.reduce(0) { $0 + max(0, $1.entry.sizeBytes) }
    }

    var preferredArtworkURL: String? {
        metadata?.posterURL ?? metadata?.backdropURL
    }

    var preferredBackdropURL: String? {
        metadata?.backdropURL ?? metadata?.posterURL
    }
}

enum CatalogFilterScope: String, CaseIterable, Identifiable {
    case all = "Tout"
    case movies = "Films"
    case games = "Jeux"
    case series = "Séries"
    case multiVersion = "Multi-versions"

    var id: String { rawValue }
}

enum TorrentToolSection: String, CaseIterable, Identifiable {
    case catalog = "Catalogue"
    case tree = "Dossiers & Fichiers"
    case downloads = "Débrideur & DL"

    var id: String { rawValue }
}

// MARK: - Débrideurs

enum DebridProvider: String, CaseIterable, Codable, Identifiable, Hashable {
    case realDebrid = "real_debrid"
    case allDebrid = "all_debrid"
    case torbox = "torbox"
    case premiumize = "premiumize"
    case custom = "custom"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .realDebrid: return "Real-Debrid"
        case .allDebrid: return "AllDebrid"
        case .torbox: return "TorBox"
        case .premiumize: return "Premiumize"
        case .custom: return "Débrideur perso"
        }
    }

    var symbolName: String {
        switch self {
        case .realDebrid: return "bolt.shield.fill"
        case .allDebrid: return "sparkles"
        case .torbox: return "shippingbox.fill"
        case .premiumize: return "cloud.fill"
        case .custom: return "slider.horizontal.3"
        }
    }

    var accentColor: Color {
        switch self {
        case .realDebrid: return .green
        case .allDebrid: return .orange
        case .torbox: return .cyan
        case .premiumize: return .blue
        case .custom: return .purple
        }
    }

    var tokenPlaceholder: String {
        switch self {
        case .realDebrid: return "Clé API privée Real-Debrid"
        case .allDebrid: return "Clé API AllDebrid (Apikey)"
        case .torbox: return "Jeton Bearer TorBox"
        case .premiumize: return "Clé API Premiumize"
        case .custom: return "Jeton / Clé API"
        }
    }

    var helpNote: String {
        switch self {
        case .realDebrid:
            return "Sélectionne un seul fileID via /torrents/selectFiles puis débride uniquement ce fichier."
        case .allDebrid:
            return "Inspecte l'arborescence /v4.1/magnet/files et débloque uniquement le fichier demandé."
        case .torbox:
            return "Demande le lien direct d'un seul file_id via /torrents/requestdl sans archive ZIP."
        case .premiumize:
            return "Résout directement le lien CDN exact du fichier demandé via /transfer/directdl."
        case .custom:
            return "Endpoint HTTP compatible pour débrider un lien ou inspecter un torrent."
        }
    }
}

struct DebridConfiguration: Codable, Hashable {
    var activeProvider: DebridProvider
    var customBaseURL: String
    var preferDirectP2P: Bool

    static let `default` = DebridConfiguration(
        activeProvider: .realDebrid,
        customBaseURL: "",
        preferDirectP2P: false
    )

    init(activeProvider: DebridProvider, customBaseURL: String, preferDirectP2P: Bool = false) {
        self.activeProvider = activeProvider
        self.customBaseURL = customBaseURL
        self.preferDirectP2P = preferDirectP2P
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.activeProvider = try container.decodeIfPresent(DebridProvider.self, forKey: .activeProvider) ?? .realDebrid
        self.customBaseURL = try container.decodeIfPresent(String.self, forKey: .customBaseURL) ?? ""
        self.preferDirectP2P = try container.decodeIfPresent(Bool.self, forKey: .preferDirectP2P) ?? false
    }
}

struct DebridAccountStatus: Hashable {
    let provider: DebridProvider
    let username: String
    let isPremium: Bool
    let expirationText: String?
    let detail: String
}

struct DebridCloudTorrentSummary: Identifiable, Hashable {
    let id: String
    let provider: DebridProvider
    let name: String
    let hash: String?
    let totalBytes: Int64
    let statusText: String
    let progressPercent: Double
    let isReady: Bool
}

// MARK: - API Catalogue Médias (TMDB / RAWG / OMDb / Perso)

struct MediaMetadataAPIConfig: Codable, Hashable {
    var tmdbLanguage: String
    var customCatalogURL: String
    var useFreePublicFallback: Bool
    var onlyOfficialGameLogosAndCovers: Bool

    static let `default` = MediaMetadataAPIConfig(
        tmdbLanguage: "fr-FR",
        customCatalogURL: "",
        useFreePublicFallback: true,
        onlyOfficialGameLogosAndCovers: true
    )

    init(
        tmdbLanguage: String,
        customCatalogURL: String,
        useFreePublicFallback: Bool,
        onlyOfficialGameLogosAndCovers: Bool = true
    ) {
        self.tmdbLanguage = tmdbLanguage
        self.customCatalogURL = customCatalogURL
        self.useFreePublicFallback = useFreePublicFallback
        self.onlyOfficialGameLogosAndCovers = onlyOfficialGameLogosAndCovers
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.tmdbLanguage = try c.decodeIfPresent(String.self, forKey: .tmdbLanguage) ?? "fr-FR"
        self.customCatalogURL = try c.decodeIfPresent(String.self, forKey: .customCatalogURL) ?? ""
        self.useFreePublicFallback = try c.decodeIfPresent(Bool.self, forKey: .useFreePublicFallback) ?? true
        self.onlyOfficialGameLogosAndCovers = try c.decodeIfPresent(Bool.self, forKey: .onlyOfficialGameLogosAndCovers) ?? true
    }
}

// MARK: - Téléchargements ciblés (fichier unique)

enum TorrentDownloadPhase: String, Hashable {
    case searchingPeers = "Recherche de pairs P2P"
    case fetchingMetadata = "Métadonnées Magnet"
    case preparingDebrid = "Envoi au débrideur"
    case selectingSingleFile = "Sélection du fichier unique"
    case waitingDebridReady = "Mise en cache débrideur"
    case downloading = "Téléchargement"
    case completed = "Terminé"
    case failed = "Échec"
    case cancelled = "Annulé"

    var isActive: Bool {
        switch self {
        case .searchingPeers, .fetchingMetadata, .preparingDebrid, .selectingSingleFile, .waitingDebridReady, .downloading:
            return true
        case .completed, .failed, .cancelled:
            return false
        }
    }
}

struct TorrentDownloadTask: Identifiable, Hashable {
    let id: UUID
    let fileName: String
    let sourcePath: String
    let expectedBytes: Int64
    var phase: TorrentDownloadPhase
    var progress: Double
    var bytesReceived: Int64
    var speedBytesPerSec: Double
    var usedDebrid: DebridProvider?
    var statusDetail: String?
    var localFileURL: URL?
    var errorMessage: String?
    let startedAt: Date
}

// MARK: - Erreurs

enum TorrentToolError: LocalizedError {
    case emptyInput
    case invalidMagnet(String)
    case invalidTorrentFormat(String)
    case missingDebridAPIKey(DebridProvider)
    case debridAPIError(String)
    case fileNotCachedOrTimedOut(String)
    case noDownloadLinkFound
    case networkFailure(String)
    case invalidListFormat(String)

    var errorDescription: String? {
        switch self {
        case .emptyInput:
            return "Veuillez coller un lien magnet, une URL ou importer un fichier."
        case .invalidMagnet(let detail):
            return "Lien magnet invalide : \(detail)"
        case .invalidTorrentFormat(let detail):
            return "Impossible de lire ce fichier torrent : \(detail)"
        case .missingDebridAPIKey(let provider):
            return "Aucune clé API \(provider.displayName) configurée. Ajoutez-la dans Réglages Débrideur."
        case .debridAPIError(let message):
            return "Débrideur : \(message)"
        case .fileNotCachedOrTimedOut(let detail):
            return "Ce torrent n'est pas encore prêt sur le débrideur : \(detail)"
        case .noDownloadLinkFound:
            return "Aucun lien de téléchargement direct n'a été trouvé pour ce fichier."
        case .networkFailure(let detail):
            return "Erreur réseau : \(detail)"
        case .invalidListFormat(let detail):
            return "Format de liste non reconnu : \(detail)"
        }
    }
}
