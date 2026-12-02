import SwiftUI

/// Interface principale Torrent & Catalogue Médias (style Apple TV / Arcade, arborescence et débrideur).
struct TorrentToolView: View {
    @ObservedObject var viewModel: TorrentViewModel

    @State private var showingSourceSheet = false
    @State private var showingMediaAPISheet = false
    @State private var showingDebridSheet = false

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                topModeAndStatusBar

                Group {
                    switch viewModel.selectedSection {
                    case .catalog:
                        catalogScrollContent
                    case .tree:
                        folderTreeScrollContent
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
                Menu {
                    Button {
                        showingSourceSheet = true
                    } label: {
                        Label("Ajouter Magnet / .torrent / Liste", systemImage: "plus.circle")
                    }

                    Button {
                        showingMediaAPISheet = true
                    } label: {
                        Label("API Catalogue (TMDB / RAWG / Perso)", systemImage: "sparkles.tv")
                    }

                    Button {
                        showingDebridSheet = true
                    } label: {
                        Label("Débrideur (\(viewModel.debridConfig.activeProvider.displayName))", systemImage: "bolt.shield")
                    }

                    if !viewModel.catalogGroups.isEmpty {
                        Divider()
                        Button {
                            Task {
                                await viewModel.refreshAllCatalogMetadata(clearExistingCache: true)
                            }
                        } label: {
                            Label("Actualiser les affiches & fiches", systemImage: "arrow.clockwise")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }

                Button {
                    showingSourceSheet = true
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.title3)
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
        .task {
            if viewModel.hasActiveDebridKey && viewModel.cloudTorrents.isEmpty {
                await viewModel.refreshDebridCloudTorrents()
            }
        }
    }

    // MARK: - Barre supérieure (Onglets + État Débrideur & API)

    private var topModeAndStatusBar: some View {
        VStack(spacing: 8) {
            Picker("Vue", selection: $viewModel.selectedSection) {
                ForEach(TorrentToolSection.allCases) { section in
                    if section == .downloads && viewModel.activeDownloadCount > 0 {
                        Text("\(section.rawValue) (\(viewModel.activeDownloadCount))")
                            .tag(section)
                    } else {
                        Text(section.rawValue).tag(section)
                    }
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.top, 8)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Button {
                        showingDebridSheet = true
                    } label: {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(viewModel.hasActiveDebridKey ? viewModel.debridConfig.activeProvider.accentColor : Color.orange)
                                .frame(width: 7, height: 7)
                            Image(systemName: viewModel.debridConfig.activeProvider.symbolName)
                                .font(.caption2)
                            Text(viewModel.hasActiveDebridKey ? viewModel.debridConfig.activeProvider.displayName : "Ajouter Débrideur")
                                .font(.caption.weight(.semibold))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
                    }
                    .buttonStyle(.plain)

                    Button {
                        showingMediaAPISheet = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "sparkles.tv.fill")
                                .font(.caption2)
                                .foregroundStyle(viewModel.hasConfiguredCatalogAPI ? Color.indigo : Color.secondary)
                            Text(viewModel.hasConfiguredCatalogAPI ? "API Catalogue active" : "Configurer API Films/Jeux")
                                .font(.caption.weight(.semibold))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
                    }
                    .buttonStyle(.plain)

                    if let banner = viewModel.statusBanner {
                        HStack(spacing: 4) {
                            if viewModel.isEnrichingMetadata {
                                ProgressView()
                                    .controlSize(.small)
                            }
                            Text(banner)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color(.tertiarySystemFill), in: Capsule())
                    }
                }
                .padding(.horizontal, 16)
            }
            .padding(.bottom, 8)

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
                .padding(.bottom, 6)
            }
        }
        .background(Color(.systemBackground))
        .overlay(alignment: .bottom) {
            Divider()
        }
    }

    // MARK: - Vue Catalogue Apple Style (Hero + Filtres + Grille + Fusion)

    private var catalogScrollContent: some View {
        ScrollView {
            VStack(spacing: 18) {
                if viewModel.isInspectingSource {
                    inspectingLoaderCard
                } else if viewModel.catalogGroups.isEmpty {
                    emptyCatalogWelcomeView
                } else {
                    if let hero = viewModel.featuredHeroGroup, viewModel.searchText.isEmpty && viewModel.selectedFilter == .all {
                        featuredHeroCard(hero)
                    }

                    catalogSearchAndFiltersBar

                    if viewModel.filteredGroups.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "magnifyingglass")
                                .font(.title2)
                                .foregroundStyle(.secondary)
                            Text("Aucun média ne correspond à votre recherche.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 40)
                    } else {
                        catalogPosterGrid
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
            Text("Analyse des dossiers, films et jeux...")
                .font(.headline)
            Text("Détection de l'arborescence et fusion des versions multiples.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(32)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var emptyCatalogWelcomeView: some View {
        VStack(spacing: 16) {
            ZStack {
                LinearGradient(
                    colors: [Color.indigo.opacity(0.85), Color.purple.opacity(0.85)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                VStack(spacing: 12) {
                    Image(systemName: "film.stack.fill")
                        .font(.system(size: 42, weight: .semibold))
                        .foregroundStyle(.white)
                    Text("Torrent, Débrideur & Catalogue Apple")
                        .font(.title3.bold())
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                    Text("Importez un fichier .torrent, un lien magnet ou une liste remplie de films et jeux vidéo. Les doublons de régions/résolutions sont fusionnés et vous ne téléchargez que le fichier choisi.")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.88))
                        .multilineTextAlignment(.center)
                }
                .padding(24)
            }
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))

            VStack(spacing: 10) {
                Button {
                    showingSourceSheet = true
                } label: {
                    Label("Importer .torrent, Magnet ou Liste Médias", systemImage: "plus.circle.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                        .foregroundStyle(.white)
                }
                .buttonStyle(TactileScaleButtonStyle())

                HStack(spacing: 10) {
                    Button {
                        showingDebridSheet = true
                    } label: {
                        Label("Débrideur", systemImage: "bolt.shield.fill")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(TactileScaleButtonStyle())

                    Button {
                        showingMediaAPISheet = true
                    } label: {
                        Label("API Affiches", systemImage: "sparkles.tv.fill")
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
                    Label("Aperçu catalogue exemple (Films & Jeux fusionnés)", systemImage: "sparkles")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(Color.purple.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .foregroundStyle(.purple)
                }
                .buttonStyle(TactileScaleButtonStyle())
            }
        }
    }

    private func featuredHeroCard(_ hero: CatalogMediaGroup) -> some View {
        NavigationLink {
            MediaVersionPickerView(group: hero, viewModel: viewModel)
        } label: {
            ZStack(alignment: .bottomLeading) {
                MediaPosterThumbnailView(
                    urlString: hero.preferredBackdropURL,
                    category: hero.category,
                    cornerRadius: 22
                )
                .frame(height: 235)
                .frame(maxWidth: .infinity)

                LinearGradient(
                    colors: [Color.clear, Color.black.opacity(0.35), Color.black.opacity(0.88)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Label("À la une · \(hero.category.singularLabel)", systemImage: hero.category.symbolName)
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(hero.category.accentColor, in: Capsule())
                            .foregroundStyle(.white)

                        if hero.isMergedMultipleVersions {
                            Text("\(hero.versions.count) versions fusionnées")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(Color.white.opacity(0.24), in: Capsule())
                                .foregroundStyle(.white)
                        }

                        Spacer()

                        if let rating = hero.metadata?.rating {
                            HStack(spacing: 3) {
                                Image(systemName: "star.fill")
                                    .foregroundStyle(.yellow)
                                Text(String(format: "%.1f", rating))
                                    .foregroundStyle(.white)
                            }
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.black.opacity(0.45), in: Capsule())
                        }
                    }

                    Text(hero.metadata?.title ?? hero.displayTitle)
                        .font(.title2.bold())
                        .foregroundStyle(.white)
                        .lineLimit(2)

                    if let overview = hero.metadata?.overview, !overview.isEmpty {
                        Text(overview)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.82))
                            .lineLimit(2)
                    }

                    HStack {
                        HStack(spacing: 6) {
                            Image(systemName: hero.isMergedMultipleVersions ? "square.stack.3d.up.fill" : "arrow.down.circle.fill")
                            Text(hero.isMergedMultipleVersions ? "Choisir la version" : "Télécharger")
                                .fontWeight(.semibold)
                        }
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.white, in: Capsule())
                        .foregroundStyle(.black)

                        if let best = hero.primaryVersion {
                            Text(best.versionTitle)
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.85))
                                .lineLimit(1)
                        }
                    }
                    .padding(.top, 2)
                }
                .padding(16)
            }
            .shadow(color: .black.opacity(0.16), radius: 14, y: 6)
        }
        .buttonStyle(TactileScaleButtonStyle())
    }

    private var catalogSearchAndFiltersBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Rechercher un film, un jeu, une version...", text: $viewModel.searchText)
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
                    ForEach(CatalogFilterScope.allCases) { scope in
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

    private func filterChipLabel(_ scope: CatalogFilterScope) -> String {
        switch scope {
        case .all: return "Tout (\(viewModel.catalogGroups.count))"
        case .movies:
            let n = viewModel.catalogGroups.filter { $0.category == .movie }.count
            return "Films (\(n))"
        case .games:
            let n = viewModel.catalogGroups.filter { $0.category == .game }.count
            return "Jeux (\(n))"
        case .series:
            let n = viewModel.catalogGroups.filter { $0.category == .series }.count
            return "Séries (\(n))"
        case .multiVersion:
            return "Multi-versions (\(viewModel.mergedGroupCount))"
        }
    }

    private var catalogPosterGrid: some View {
        LazyVGrid(
            columns: [
                GridItem(.flexible(), spacing: 14),
                GridItem(.flexible(), spacing: 14)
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
                    cornerRadius: 16
                )
                .frame(height: 205)
                .frame(maxWidth: .infinity)
                .overlay(alignment: .bottomLeading) {
                    LinearGradient(
                        colors: [.clear, .black.opacity(0.68)],
                        startPoint: .center,
                        endPoint: .bottom
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(alignment: .bottomLeading) {
                        HStack(spacing: 4) {
                            Image(systemName: group.category.symbolName)
                            if let best = group.primaryVersion, best.entry.sizeBytes > 0 {
                                Text(OUTFormatters.formatSize(best.entry.sizeBytes))
                            } else if let year = group.metadata?.releaseYear ?? group.year {
                                Text(year)
                            }
                        }
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 7)
                    }
                }

                if group.isMergedMultipleVersions {
                    HStack(spacing: 4) {
                        Image(systemName: "square.stack.3d.up.fill")
                        Text("\(group.versions.count) v.")
                    }
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color.purple.opacity(0.92), in: Capsule())
                    .foregroundStyle(.white)
                    .padding(8)
                    .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
                } else if let fmt = group.primaryVersion?.entry.parsed.fileFormat, !fmt.isEmpty {
                    Text(fmt)
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Color.black.opacity(0.6), in: Capsule())
                        .foregroundStyle(.white)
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
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                HStack(spacing: 4) {
                    Image(systemName: "arrow.down.circle.fill")
                    Text(group.isMergedMultipleVersions ? "Choisir & télécharger" : "Télécharger")
                        .fontWeight(.semibold)
                }
                .font(.caption2)
                .foregroundStyle(group.category.accentColor)
                .padding(.top, 2)
            }
            .padding(.horizontal, 2)
        }
        .padding(8)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: .black.opacity(0.05), radius: 8, y: 3)
    }

    private func subtitleForCard(_ group: CatalogMediaGroup) -> String? {
        if group.isMergedMultipleVersions {
            let formats = Set(group.versions.compactMap { $0.entry.parsed.fileFormat.isEmpty ? nil : $0.entry.parsed.fileFormat })
            let regions = Set(group.versions.compactMap { $0.entry.parsed.region })
            let merged = (Array(regions.prefix(2)) + Array(formats.prefix(2))).joined(separator: " · ")
            return merged.isEmpty ? "\(group.versions.count) fichiers fusionnés" : merged
        }
        return group.primaryVersion?.versionTitle ?? group.platformHint ?? group.year
    }

    // MARK: - Vue Arborescence Dossiers & Fichiers

    private var folderTreeScrollContent: some View {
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
                        Text("Aucun fichier détaillé dans cette source pour le moment.")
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
        VStack(alignment: .leading, spacing: 10) {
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

            if let hash = manifest.infoHash {
                Text("BTIH : \(hash)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            if (manifest.kind == .magnet || manifest.kind == .torrentFile),
               manifest.debridTorrentID == nil,
               viewModel.hasActiveDebridKey {
                Button {
                    Task {
                        await viewModel.inspectActiveSourceThroughDebrid()
                    }
                } label: {
                    Label("Vérifier / indexer sur \(viewModel.debridConfig.activeProvider.displayName)", systemImage: "bolt.horizontal.circle.fill")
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
            Image(systemName: "folder.badge.questionmark")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text("Aucune source chargée")
                .font(.headline)
            Text("Importez un .torrent, un lien magnet ou une liste de fichiers pour explorer toute son arborescence.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Ajouter une source") {
                showingSourceSheet = true
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(32)
        .frame(maxWidth: .infinity)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    // MARK: - Vue Débrideur Cloud & Téléchargements ciblés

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
                Text("Téléchargements ciblés (OUT)")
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
                    Text("Choisissez un film, un jeu ou un fichier individuel : seul ce fichier exact est téléchargé dans l'onglet Fichiers.")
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
                        if let debrid = task.usedDebrid {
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

            if task.phase == .downloading || task.phase == .waitingDebridReady || task.phase == .preparingDebrid || task.phase == .selectingSingleFile {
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
                Text("Mes torrents \(viewModel.debridConfig.activeProvider.displayName)")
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
                    Text("Connectez Real-Debrid, AllDebrid, TorBox ou Premiumize pour ouvrir vos torrents et télécharger uniquement les fichiers choisis à pleine vitesse.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button {
                        showingDebridSheet = true
                    } label: {
                        Label("Configurer mon débrideur", systemImage: "bolt.shield.fill")
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            } else if viewModel.cloudTorrents.isEmpty {
                Text("Aucun torrent détecté sur votre compte ou liste non encore actualisée.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            } else {
                ForEach(viewModel.cloudTorrents) { torrent in
                    Button {
                        Task {
                            await viewModel.openCloudTorrent(torrent)
                        }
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

// MARK: - Lignes récursives Dossier & Fichier de l'arborescence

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
