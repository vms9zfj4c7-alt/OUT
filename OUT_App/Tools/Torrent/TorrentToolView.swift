import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Interface principale épurée style Apple TV / App Store : source directe, grille uniforme sans chevauchement, dossiers et débrideur.
struct TorrentToolView: View {
    @ObservedObject var viewModel: TorrentViewModel

    @State private var showingSourceSheet = false
    @State private var showingMediaAPISheet = false
    @State private var showingDebridSheet = false
    @State private var showingQuickFileImporter = false
    @State private var quickInputText = ""

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                topSegmentedHeader

                Group {
                    switch viewModel.selectedSection {
                    case .catalog:
                        catalogContent
                    case .tree:
                        folderTreeContent
                    case .downloads:
                        debridAndDownloadsContent
                    }
                }
            }
            .background(Color(.systemGroupedBackground))

            if viewModel.activeDownloadCount > 0 && viewModel.selectedSection != .downloads {
                floatingDownloadPill
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .navigationTitle("Torrent & Médias")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    showingDebridSheet = true
                } label: {
                    Image(systemName: viewModel.shouldUseDebrid ? "bolt.shield.fill" : "antenna.radiowaves.left.and.right")
                        .foregroundStyle(viewModel.shouldUseDebrid ? viewModel.debridConfig.activeProvider.accentColor : Color.blue)
                }
                .accessibilityLabel("Débrideur")

                Button {
                    showingMediaAPISheet = true
                } label: {
                    Image(systemName: viewModel.hasConfiguredCatalogAPI ? "sparkles.tv.fill" : "sparkles.tv")
                        .foregroundStyle(viewModel.hasConfiguredCatalogAPI ? Color.indigo : Color.secondary)
                }
                .accessibilityLabel("API Affiches")

                Button {
                    showingSourceSheet = true
                } label: {
                    Image(systemName: "plus.circle.fill")
                }
                .accessibilityLabel("Ajouter une source")
            }
        }
        .sheet(isPresented: $showingSourceSheet) {
            TorrentSourceInputSheet(viewModel: viewModel)
        }
        .sheet(isPresented: $showingMediaAPISheet) {
            MediaCatalogAPISettingsSheet(viewModel: viewModel)
        }
        .sheet(isPresented: $showingDebridSheet) {
            DebridSettingsSheet(viewModel: viewModel)
        }
        .fileImporter(
            isPresented: $showingQuickFileImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let picked = urls.first {
                Task { await viewModel.importFile(at: picked) }
            }
        }
        .task {
            if viewModel.hasActiveDebridKey && viewModel.cloudTorrents.isEmpty {
                await viewModel.refreshDebridCloudTorrents()
            }
        }
    }

    // MARK: - En-tête simple (3 onglets + alerte erreur éventuelle)

    private var topSegmentedHeader: some View {
        VStack(spacing: 8) {
            Picker("Navigation", selection: $viewModel.selectedSection) {
                ForEach(TorrentToolSection.allCases) { section in
                    if section == .downloads && viewModel.activeDownloadCount > 0 {
                        Text("Téléchargements (\(viewModel.activeDownloadCount))")
                            .tag(section)
                    } else if section == .tree {
                        Text("Dossiers")
                            .tag(section)
                    } else if section == .downloads {
                        Text("Téléchargements")
                            .tag(section)
                    } else {
                        Text(section.rawValue)
                            .tag(section)
                    }
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)

            if let error = viewModel.errorMessage {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.primary)
                        .lineLimit(3)
                    Spacer()
                    Button {
                        viewModel.errorMessage = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(10)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }
        }
        .background(Color(.systemBackground))
        .overlay(alignment: .bottom) {
            Divider()
        }
    }

    // MARK: - Onglet Catalogue (Simple et aligné sans aucun chevauchement)

    private var catalogContent: some View {
        ScrollView {
            VStack(spacing: 16) {
                if viewModel.isInspectingSource {
                    inspectingLoaderCard
                } else if viewModel.catalogGroups.isEmpty {
                    quickStartWelcomeView
                } else {
                    sourceHeaderStrip
                    searchAndFilterSection

                    if viewModel.filteredGroups.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "magnifyingglass")
                                .font(.title2)
                                .foregroundStyle(.secondary)
                            Text("Aucun titre trouvé.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 44)
                    } else {
                        posterGrid
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 90)
        }
    }

    private var inspectingLoaderCard: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
            Text("Analyse en cours...")
                .font(.headline)
            Text(viewModel.inspectingStatusText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(32)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var quickStartWelcomeView: some View {
        VStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 12) {
                Label("Ouvrir un torrent ou une liste", systemImage: "arrow.down.circle.fill")
                    .font(.headline)
                    .foregroundStyle(.primary)

                Text("Collez un lien magnet, l'URL d'un .torrent ou une liste de films et jeux vidéo. Les doublons sont fusionnés automatiquement.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                TextField("magnet:?xt=..., URL ou titre...", text: $quickInputText)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)

                HStack(spacing: 10) {
                    Button {
                        if let clip = UIPasteboard.general.string {
                            quickInputText = clip
                        }
                        AppHaptics.light()
                    } label: {
                        Label("Coller", systemImage: "doc.on.clipboard")
                            .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.bordered)

                    Spacer()

                    Button {
                        let text = quickInputText
                        Task { await viewModel.loadFromUserInput(text) }
                    } label: {
                        Label("Ouvrir", systemImage: "arrow.right.circle.fill")
                            .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(quickInputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(16)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))

            VStack(spacing: 10) {
                Button {
                    showingQuickFileImporter = true
                } label: {
                    HStack {
                        Image(systemName: "folder.badge.plus")
                        Text("Choisir un fichier (.torrent, .txt, .json...)")
                            .fontWeight(.semibold)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(15)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                    .foregroundStyle(.primary)
                }
                .buttonStyle(TactileScaleButtonStyle())

                Button {
                    showingSourceSheet = true
                } label: {
                    HStack {
                        Image(systemName: "bolt.circle.fill")
                            .foregroundStyle(.orange)
                        Text("Débrider un lien direct ou liste multi-lignes")
                            .fontWeight(.medium)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(15)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                    .foregroundStyle(.primary)
                }
                .buttonStyle(TactileScaleButtonStyle())

                HStack(spacing: 10) {
                    Button {
                        showingDebridSheet = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "bolt.shield.fill")
                            Text(viewModel.hasActiveDebridKey ? viewModel.debridConfig.activeProvider.displayName : "Ajouter Débrideur")
                                .lineLimit(1)
                        }
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(TactileScaleButtonStyle())

                    Button {
                        showingMediaAPISheet = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "sparkles.tv.fill")
                            Text(viewModel.hasConfiguredCatalogAPI ? "API active" : "API Affiches")
                                .lineLimit(1)
                        }
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(TactileScaleButtonStyle())
                }

                Button {
                    viewModel.loadSampleShowcase()
                } label: {
                    Text("Essayer avec un catalogue d'exemple")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Color.accentColor)
                        .padding(.vertical, 6)
                }
            }
        }
    }

    private var sourceHeaderStrip: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(viewModel.activeManifest?.title ?? "Catalogue")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text("\(viewModel.catalogGroups.count) titre(s)")
                    if viewModel.mergedGroupCount > 0 {
                        Text("· \(viewModel.mergedGroupCount) fusion(s)")
                    }
                    if viewModel.isEnrichingMetadata {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                showingSourceSheet = true
            } label: {
                Label("Changer", systemImage: "plus")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                    .foregroundStyle(Color.accentColor)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var searchAndFilterSection: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Rechercher un jeu ou un film...", text: $viewModel.searchText)
                    .autocorrectionDisabled()
                if !viewModel.searchText.isEmpty {
                    Button {
                        viewModel.searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(availableFilterScopes) { scope in
                        let isSelected = viewModel.selectedFilter == scope
                        Button {
                            AppHaptics.selection()
                            withAnimation(AppleMotion.fluidSpring) {
                                viewModel.selectedFilter = scope
                            }
                        } label: {
                            Text(filterChipLabel(scope))
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(
                                    isSelected ? Color.accentColor : Color(.secondarySystemGroupedBackground),
                                    in: Capsule()
                                )
                                .foregroundStyle(isSelected ? Color.white : Color.primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var availableFilterScopes: [CatalogFilterScope] {
        CatalogFilterScope.allCases.filter { scope in
            switch scope {
            case .all: return true
            case .movies: return viewModel.catalogGroups.contains { $0.category == .movie }
            case .games: return viewModel.catalogGroups.contains { $0.category == .game }
            case .series: return viewModel.catalogGroups.contains { $0.category == .series }
            case .multiVersion: return viewModel.mergedGroupCount > 0
            }
        }
    }

    private func filterChipLabel(_ scope: CatalogFilterScope) -> String {
        switch scope {
        case .all: return "Tout (\(viewModel.catalogGroups.count))"
        case .movies: return "Films (\(viewModel.catalogGroups.filter { $0.category == .movie }.count))"
        case .games: return "Jeux (\(viewModel.catalogGroups.filter { $0.category == .game }.count))"
        case .series: return "Séries (\(viewModel.catalogGroups.filter { $0.category == .series }.count))"
        case .multiVersion: return "Multi-versions (\(viewModel.mergedGroupCount))"
        }
    }

    private var posterGrid: some View {
        LazyVGrid(
            columns: [
                GridItem(.flexible(), spacing: 14, alignment: .top),
                GridItem(.flexible(), spacing: 14, alignment: .top)
            ],
            spacing: 16
        ) {
            ForEach(viewModel.filteredGroups) { group in
                NavigationLink {
                    MediaVersionPickerView(group: group, viewModel: viewModel)
                } label: {
                    catalogGridCard(group)
                }
                .buttonStyle(TactileScaleButtonStyle())
            }
        }
    }

    private func catalogGridCard(_ group: CatalogMediaGroup) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topTrailing) {
                MediaPosterThumbnailView(
                    urlString: group.preferredArtworkURL,
                    category: group.category,
                    cornerRadius: 14
                )
                .frame(height: 170)

                if group.isMergedMultipleVersions {
                    Text("\(group.versions.count) versions")
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.purple, in: Capsule())
                        .foregroundStyle(Color.white)
                        .padding(8)
                        .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                } else if let fmt = group.primaryVersion?.entry.parsed.fileFormat, !fmt.isEmpty {
                    Text(fmt)
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.65), in: Capsule())
                        .foregroundStyle(Color.white)
                        .padding(8)
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(group.metadata?.title ?? group.displayTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                if let sub = subtitleForCard(group) {
                    Text(sub)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .topLeading)
        }
        .padding(10)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .clipped()
    }

    private func subtitleForCard(_ group: CatalogMediaGroup) -> String? {
        if group.isMergedMultipleVersions {
            let formats = Set(group.versions.compactMap { $0.entry.parsed.fileFormat.isEmpty ? nil : $0.entry.parsed.fileFormat })
            let regions = Set(group.versions.compactMap { $0.entry.parsed.region })
            let merged = (Array(regions.prefix(2)) + Array(formats.prefix(2))).joined(separator: " · ")
            return merged.isEmpty ? "\(group.versions.count) versions disponibles" : merged
        }
        if let best = group.primaryVersion, best.entry.sizeBytes > 0 {
            return "\(best.entry.parsed.fileFormat) · \(OUTFormatters.formatSize(best.entry.sizeBytes))"
        }
        return group.primaryVersion?.versionTitle ?? group.platformHint ?? group.year
    }

    // MARK: - Onglet Dossiers & Fichiers

    private var folderTreeContent: some View {
        ScrollView {
            VStack(spacing: 14) {
                if let manifest = viewModel.activeManifest {
                    manifestSummaryHeader(manifest)

                    if !manifest.rootFolders.isEmpty || !manifest.rootFiles.isEmpty {
                        VStack(spacing: 10) {
                            ForEach(manifest.rootFolders) { folder in
                                TorrentFolderTreeRow(node: folder) { chosenFile in
                                    viewModel.downloadSingleVersion(chosenFile)
                                }
                            }
                            ForEach(manifest.rootFiles) { file in
                                TorrentTreeFileRow(entry: file) {
                                    viewModel.downloadSingleVersion(file)
                                }
                            }
                        }
                    } else {
                        Text("Aucun fichier détaillé disponible.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 32)
                    }
                } else {
                    emptyTreePlaceholder
                }
            }
            .padding(16)
            .padding(.bottom, 90)
        }
    }

    private func manifestSummaryHeader(_ manifest: TorrentSourceManifest) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(manifest.kind.displayLabel, systemImage: manifest.kind.symbolName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.purple)
                Spacer()
                if manifest.totalBytes > 0 {
                    Text(OUTFormatters.formatSize(manifest.totalBytes))
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }

            Text(manifest.title)
                .font(.headline)

            HStack(spacing: 12) {
                Label("\(manifest.detectedFolderCount) dossier(s)", systemImage: "folder.fill")
                Label("\(manifest.files.count) fichier(s)", systemImage: "doc.fill")
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            if (manifest.kind == .magnet || manifest.kind == .torrentFile),
               manifest.debridTorrentID == nil,
               viewModel.hasActiveDebridKey {
                Button {
                    Task { await viewModel.inspectActiveSourceThroughDebrid() }
                } label: {
                    Label("Indexer sur \(viewModel.debridConfig.activeProvider.displayName)", systemImage: "bolt.horizontal.circle.fill")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .tint(viewModel.debridConfig.activeProvider.accentColor)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var emptyTreePlaceholder: some View {
        VStack(spacing: 12) {
            Image(systemName: "folder")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text("Aucune source chargée")
                .font(.headline)
            Text("Ouvrez un .torrent, un magnet ou une liste dans Catalogue pour parcourir ses dossiers.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Ajouter une source") {
                showingSourceSheet = true
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(28)
        .frame(maxWidth: .infinity)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - Onglet Téléchargements & Débrideur Cloud

    private var debridAndDownloadsContent: some View {
        ScrollView {
            VStack(spacing: 18) {
                downloadsQueueSection
                debridCloudLibrarySection
            }
            .padding(16)
            .padding(.bottom, 80)
        }
    }

    private var downloadsQueueSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Téléchargements")
                    .font(.headline)
                Spacer()
                if viewModel.downloadTasks.contains(where: { !$0.phase.isActive }) {
                    Button("Nettoyer") {
                        viewModel.clearFinishedDownloads()
                    }
                    .font(.caption.weight(.semibold))
                }
            }

            if viewModel.downloadTasks.isEmpty {
                HStack(spacing: 12) {
                    Image(systemName: "arrow.down.doc")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("Choisissez un fichier : il apparaîtra ici et dans l'onglet Fichiers une fois terminé.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            } else {
                ForEach(viewModel.downloadTasks) { task in
                    downloadTaskCard(task)
                }
            }
        }
    }

    private func downloadTaskCard(_ task: TorrentDownloadTask) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(task.fileName)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                    HStack(spacing: 6) {
                        Text(task.phase.rawValue)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(task.phase == .failed ? Color.red : (task.phase == .completed ? Color.green : Color.indigo))
                        if let detail = task.statusDetail, !detail.isEmpty {
                            Text("· \(detail)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        } else if let debrid = task.usedDebrid {
                            Text("· \(debrid.displayName)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer()

                if task.phase.isActive {
                    Button {
                        viewModel.cancelDownload(task.id)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                } else if task.phase == .completed {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.green)
                }
            }

            if task.phase.isActive {
                ProgressView(value: task.phase == .downloading ? task.progress : 0.15)
                    .tint(.indigo)

                HStack {
                    if task.bytesReceived > 0 {
                        let totalLabel = task.expectedBytes > 0 ? " / \(OUTFormatters.formatSize(task.expectedBytes))" : ""
                        Text("\(OUTFormatters.formatSize(task.bytesReceived))\(totalLabel)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    let speed = OUTFormatters.formatSpeed(task.speedBytesPerSec)
                    if !speed.isEmpty {
                        Text(speed)
                            .font(.caption2.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.indigo)
                    }
                }
            }

            if let err = task.errorMessage {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
            } else if task.phase == .completed {
                Label("Enregistré dans l'onglet Fichiers OUT", systemImage: "folder.fill")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.green)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var debridCloudLibrarySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Compte \(viewModel.debridConfig.activeProvider.displayName)")
                    .font(.headline)
                Spacer()
                if viewModel.hasActiveDebridKey {
                    Button {
                        Task { await viewModel.refreshDebridCloudTorrents() }
                    } label: {
                        if viewModel.isLoadingCloudList {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("Actualiser", systemImage: "arrow.clockwise")
                                .font(.caption.weight(.semibold))
                        }
                    }
                }
            }

            if !viewModel.hasActiveDebridKey {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Mode P2P direct actif (sans débrideur) : les liens magnet et .torrent sont téléchargés directement en P2P. Optionnel : ajoutez un débrideur ci-dessous pour passer par serveur.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button {
                        showingDebridSheet = true
                    } label: {
                        Label("Ajouter un débrideur (optionnel)", systemImage: "bolt.shield.fill")
                    }
                    .buttonStyle(.bordered)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            } else if viewModel.cloudTorrents.isEmpty {
                Text("Aucun torrent en cours sur votre compte.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            } else {
                ForEach(viewModel.cloudTorrents) { torrent in
                    Button {
                        Task { await viewModel.openCloudTorrent(torrent) }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: torrent.isReady ? "checkmark.seal.fill" : "clock.arrow.circlepath")
                                .font(.title3)
                                .foregroundStyle(torrent.isReady ? Color.green : Color.orange)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(torrent.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                HStack(spacing: 8) {
                                    Text(torrent.statusText)
                                    if torrent.totalBytes > 0 {
                                        Text("· \(OUTFormatters.formatSize(torrent.totalBytes))")
                                    }
                                }
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                        .padding(13)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                    }
                    .buttonStyle(TactileScaleButtonStyle())
                }
            }
        }
    }

    private var floatingDownloadPill: some View {
        Button {
            withAnimation(AppleMotion.fluidSpring) {
                viewModel.selectedSection = .downloads
            }
        } label: {
            HStack(spacing: 10) {
                LivePulseBeacon(color: .indigo, isPulsing: true, dotSize: 8)
                if let active = viewModel.downloadTasks.first(where: { $0.phase.isActive }) {
                    Text(active.fileName)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    Spacer()
                    if active.phase == .downloading {
                        Text("\(Int(active.progress * 100))%")
                            .font(.caption.monospacedDigit().weight(.bold))
                            .foregroundStyle(.indigo)
                    } else {
                        Text(active.phase.rawValue)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.indigo.opacity(0.28), lineWidth: 1))
            .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Lignes récursives Dossier & Fichier

private struct TorrentFolderTreeRow: View {
    let node: TorrentFolderNode
    let onDownloadFile: (TorrentFileEntry) -> Void

    @State private var isExpanded: Bool = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                AppHaptics.selection()
                withAnimation(AppleMotion.fluidSpring) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: isExpanded ? "folder.fill.badge.minus" : "folder.fill")
                        .font(.title3)
                        .foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(node.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text("\(node.totalFileCount) fichier(s) · \(OUTFormatters.formatSize(node.totalBytes))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(12)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(spacing: 6) {
                    ForEach(node.subfolders) { sub in
                        TorrentFolderTreeRow(node: sub, onDownloadFile: onDownloadFile)
                    }
                    ForEach(node.files) { file in
                        TorrentTreeFileRow(entry: file) {
                            onDownloadFile(file)
                        }
                    }
                }
                .padding(.leading, 14)
            }
        }
    }
}

private struct TorrentTreeFileRow: View {
    let entry: TorrentFileEntry
    let onDownload: () -> Void

    var body: some View {
        let visual = OUTFileTypeClassifier.visual(fileExtension: entry.fileExtension, isDirectory: false)
        HStack(spacing: 10) {
            Image(systemName: visual.symbol)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(visual.color)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 3) {
                Text(entry.name)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)

                HStack(spacing: 6) {
                    if entry.sizeBytes > 0 {
                        Text(OUTFormatters.formatSize(entry.sizeBytes))
                            .font(.caption2.monospacedDigit())
                    }
                    Text("· \(entry.parsed.versionHeadline)")
                        .font(.caption2)
                        .lineLimit(1)
                }
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            Button {
                onDownload()
            } label: {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
            }
            .buttonStyle(TactileScaleButtonStyle())
            .accessibilityLabel("Télécharger uniquement \(entry.name)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    }
}
