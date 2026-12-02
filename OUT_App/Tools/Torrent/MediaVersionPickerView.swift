import SwiftUI

/// Page dédiée affichant la fiche média et l'ensemble des versions fusionnées avant de télécharger uniquement le fichier choisi.
struct MediaVersionPickerView: View {
    let initialGroup: CatalogMediaGroup
    @ObservedObject var viewModel: TorrentViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var selectedEntryID: String

    init(group: CatalogMediaGroup, viewModel: TorrentViewModel) {
        self.initialGroup = group
        self.viewModel = viewModel
        _selectedEntryID = State(initialValue: group.versions.first?.entry.id ?? "")
    }

    private var group: CatalogMediaGroup {
        viewModel.catalogGroups.first(where: { $0.id == initialGroup.id }) ?? initialGroup
    }

    private var selectedVersion: MediaVersionOption? {
        group.versions.first(where: { $0.entry.id == selectedEntryID }) ?? group.versions.first
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                heroHeader

                VStack(alignment: .leading, spacing: 18) {
                    if let overview = group.metadata?.overview, !overview.isEmpty {
                        overviewSection(overview)
                    }

                    versionListSection
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 120)
            }
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .navigationTitle(group.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            bottomDownloadBar
        }
        .task {
            await viewModel.ensureMetadataLoaded(for: group.id)
        }
    }

    // MARK: - En-tête cinématique style Apple TV / Arcade

    private var heroHeader: some View {
        ZStack(alignment: .bottomLeading) {
            GeometryReader { geo in
                heroBackgroundImage
                    .frame(width: geo.size.width, height: 300)
                    .clipped()
            }
            .frame(height: 300)

            LinearGradient(
                colors: [
                    Color.black.opacity(0.15),
                    Color.black.opacity(0.55),
                    Color(.systemGroupedBackground)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 300)

            HStack(alignment: .bottom, spacing: 14) {
                MediaPosterThumbnailView(
                    urlString: group.preferredArtworkURL,
                    category: group.category,
                    cornerRadius: 14
                )
                .frame(width: 102, height: 144)
                .shadow(color: .black.opacity(0.35), radius: 12, y: 6)

                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        Label(group.category.singularLabel, systemImage: group.category.symbolName)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(group.category.accentColor.opacity(0.92), in: Capsule())
                            .foregroundStyle(.white)

                        if group.isMergedMultipleVersions {
                            Text("\(group.versions.count) versions fusionnées")
                                .font(.caption.weight(.bold))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(Color.white.opacity(0.22), in: Capsule())
                                .foregroundStyle(.white)
                        }
                    }

                    Text(group.metadata?.title ?? group.displayTitle)
                        .font(.title2.bold())
                        .foregroundStyle(.primary)
                        .lineLimit(2)

                    HStack(spacing: 10) {
                        if let year = group.metadata?.releaseYear ?? group.year, !year.isEmpty {
                            Text(year)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                        if let rating = group.metadata?.rating {
                            HStack(spacing: 3) {
                                Image(systemName: "star.fill")
                                    .foregroundStyle(.yellow)
                                Text(String(format: "%.1f", rating))
                                    .fontWeight(.semibold)
                            }
                            .font(.subheadline)
                        }
                        if let platform = group.platformHint, !platform.isEmpty {
                            Text(platform)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                    }

                    if let meta = group.metadata {
                        HStack(spacing: 6) {
                            if !meta.genres.isEmpty {
                                Text(meta.genres.joined(separator: " · "))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Text("· \(meta.sourceLabel)")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
    }

    @ViewBuilder
    private var heroBackgroundImage: some View {
        if let urlStr = group.preferredBackdropURL, let url = URL(string: urlStr) {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let img):
                    img.resizable()
                        .aspectRatio(contentMode: .fill)
                        .blur(radius: 10)
                        .saturation(1.15)
                default:
                    fallbackHeroGradient
                }
            }
        } else {
            fallbackHeroGradient
        }
    }

    private var fallbackHeroGradient: some View {
        LinearGradient(
            colors: [
                group.category.accentColor.opacity(0.75),
                Color.indigo.opacity(0.45),
                Color(.systemGroupedBackground)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    // MARK: - Synopsis / Description

    private func overviewSection(_ overview: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("À propos")
                .font(.headline)
            Text(overview)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(4)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - Liste des versions fusionnées à choisir

    private var versionListSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(group.isMergedMultipleVersions ? "Choisissez votre version" : "Fichier prêt à télécharger")
                        .font(.title3.bold())
                    Text("Seul le fichier sélectionné sera demandé au débrideur et téléchargé sur votre iPhone.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            ForEach(group.versions) { option in
                versionCard(option)
            }
        }
    }

    private func versionCard(_ option: MediaVersionOption) -> some View {
        let isSelected = option.entry.id == selectedVersion?.entry.id
        let visual = OUTFileTypeClassifier.visual(
            fileExtension: option.entry.fileExtension,
            isDirectory: false
        )

        return Button {
            AppHaptics.selection()
            withAnimation(AppleMotion.fluidSpring) {
                selectedEntryID = option.entry.id
            }
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(visual.color.opacity(0.14))
                            .frame(width: 42, height: 42)
                        Image(systemName: visual.symbol)
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(visual.color)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(option.versionTitle)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)

                        Text(option.entry.name)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }

                    Spacer(minLength: 8)

                    VStack(alignment: .trailing, spacing: 6) {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(isSelected ? group.category.accentColor : Color.secondary.opacity(0.5))

                        if option.entry.sizeBytes > 0 {
                            Text(OUTFormatters.formatSize(option.entry.sizeBytes))
                                .font(.caption.monospacedDigit().weight(.semibold))
                                .foregroundStyle(.primary)
                        }
                    }
                }

                if !option.badges.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(option.badges) { badge in
                                Text(badge.text)
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(badge.tintColor.opacity(0.14), in: Capsule())
                                    .foregroundStyle(badge.tintColor)
                            }
                        }
                    }
                }

                if !option.entry.folderPath.isEmpty {
                    HStack(spacing: 5) {
                        Image(systemName: "folder.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(option.entry.folderPath)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color(.secondarySystemGroupedBackground))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(
                        isSelected ? group.category.accentColor : Color.primary.opacity(0.06),
                        lineWidth: isSelected ? 2.2 : 1
                    )
            )
            .shadow(color: isSelected ? group.category.accentColor.opacity(0.16) : .clear, radius: 10, y: 4)
        }
        .buttonStyle(TactileScaleButtonStyle())
    }

    // MARK: - Barre de confirmation fixe en bas

    private var bottomDownloadBar: some View {
        VStack(spacing: 10) {
            if let chosen = selectedVersion {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(chosen.versionTitle)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            if chosen.entry.sizeBytes > 0 {
                                Text(OUTFormatters.formatSize(chosen.entry.sizeBytes))
                            }
                            if viewModel.hasActiveDebridKey {
                                Text("· Via \(viewModel.debridConfig.activeProvider.displayName)")
                            } else if chosen.entry.directURL != nil {
                                Text("· Lien direct")
                            } else {
                                Text("· Débrideur requis")
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button {
                        viewModel.downloadSingleVersion(chosen.entry)
                        dismiss()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.down.circle.fill")
                            Text("Télécharger cette version")
                                .fontWeight(.semibold)
                        }
                        .font(.subheadline)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 11)
                        .background(group.category.accentColor, in: Capsule())
                        .foregroundStyle(.white)
                    }
                    .buttonStyle(TactileScaleButtonStyle())
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) {
            Divider()
        }
    }
}

/// Vignette affiche style Apple avec dégradé harmonieux si aucune image n'est disponible.
struct MediaPosterThumbnailView: View {
    let urlString: String?
    let category: MediaCategory
    var cornerRadius: CGFloat = 16

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    category.accentColor.opacity(0.82),
                    Color.black.opacity(0.85)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            Image(systemName: category.symbolName)
                .font(.system(size: 32, weight: .semibold))
                .foregroundStyle(.white.opacity(0.45))

            if let urlString = urlString, let url = URL(string: urlString) {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                    default:
                        EmptyView()
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}
