import SwiftUI

/// Page dédiée claire pour inspecter un média et choisir exactement la version à télécharger.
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
            VStack(alignment: .leading, spacing: 20) {
                headerProductCard

                if let overview = group.metadata?.overview, !overview.isEmpty {
                    overviewCard(overview)
                }

                versionPickerSection
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 140)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .navigationTitle(group.metadata?.title ?? group.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            bottomDownloadBar
        }
        .task {
            await viewModel.ensureMetadataLoaded(for: group.id)
        }
    }

    // MARK: - En-tête fiche média propre sans chevauchement

    private var headerProductCard: some View {
        HStack(alignment: .top, spacing: 14) {
            MediaPosterThumbnailView(
                urlString: group.preferredArtworkURL,
                category: group.category,
                cornerRadius: 14,
                isLogoStyle: group.metadata?.isLogoArtwork ?? false
            )
            .frame(width: 106, height: 142)

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(group.category.singularLabel)
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(group.category.accentColor.opacity(0.16), in: Capsule())
                        .foregroundStyle(group.category.accentColor)

                    if group.isMergedMultipleVersions {
                        Text("\(group.versions.count) versions")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.purple.opacity(0.16), in: Capsule())
                            .foregroundStyle(.purple)
                    }
                }

                Text(group.metadata?.title ?? group.displayTitle)
                    .font(.title3.bold())
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 4) {
                    if let platform = group.platformHint, !platform.isEmpty {
                        Label(platform, systemImage: "cpu")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 10) {
                        if let year = group.metadata?.releaseYear ?? group.year, !year.isEmpty {
                            Text(year)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                        if let rating = group.metadata?.rating {
                            HStack(spacing: 3) {
                                Image(systemName: "star.fill")
                                    .foregroundStyle(.orange)
                                Text(String(format: "%.1f/10", rating))
                                    .fontWeight(.semibold)
                            }
                            .font(.caption)
                        }
                    }
                    if let meta = group.metadata, !meta.sourceLabel.isEmpty {
                        Text("Source : \(meta.sourceLabel)")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .background(
            Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
    }

    private func overviewCard(_ overview: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Résumé")
                .font(.subheadline.weight(.semibold))
            Text(overview)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(5)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
    }

    // MARK: - Choix de version

    private var versionPickerSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(group.isMergedMultipleVersions ? "Choisissez une version (\(group.versions.count))" : "Fichier à télécharger")
                    .font(.headline)
                Text("Seul le fichier sélectionné sera téléchargé sur votre iPhone.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? group.category.accentColor : Color.secondary.opacity(0.45))

                    VStack(alignment: .leading, spacing: 3) {
                        Text(option.versionTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)

                        Text(option.entry.name)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }

                    Spacer(minLength: 8)

                    VStack(alignment: .trailing, spacing: 4) {
                        Image(systemName: visual.symbol)
                            .font(.subheadline)
                            .foregroundStyle(visual.color)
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
                                    .padding(.vertical, 3)
                                    .background(badge.tintColor.opacity(0.13), in: Capsule())
                                    .foregroundStyle(badge.tintColor)
                            }
                        }
                    }
                }
            }
            .padding(13)
            .background(
                Color(.secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 15, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .strokeBorder(
                        isSelected ? group.category.accentColor : Color.primary.opacity(0.06),
                        lineWidth: isSelected ? 2 : 1
                    )
            )
        }
        .buttonStyle(TactileScaleButtonStyle())
    }

    // MARK: - Barre d'action fixe en bas (Regarder & Télécharger)

    private var bottomDownloadBar: some View {
        VStack(spacing: 10) {
            if let chosen = selectedVersion {
                let hasSource = viewModel.hasPlayableOrDownloadableSource(chosen.entry)

                HStack(spacing: 8) {
                    Text(chosen.versionTitle)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Spacer(minLength: 8)

                    HStack(spacing: 6) {
                        if chosen.entry.sizeBytes > 0 {
                            Text(OUTFormatters.formatSize(chosen.entry.sizeBytes))
                                .fontWeight(.semibold)
                                .monospacedDigit()
                        }
                        Text(sourceModeShortLabel(for: chosen.entry, hasSource: hasSource))
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }

                if viewModel.isVideoFile(chosen.entry) {
                    HStack(spacing: 10) {
                        Button {
                            viewModel.downloadSingleVersion(chosen.entry)
                            dismiss()
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: "arrow.down.circle.fill")
                                    .font(.subheadline.weight(.semibold))
                                Text("Télécharger")
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                            .background(
                                Color(.tertiarySystemFill),
                                in: RoundedRectangle(cornerRadius: 13, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 13, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                            )
                            .foregroundStyle(.primary)
                        }
                        .buttonStyle(TactileScaleButtonStyle())
                        .disabled(!hasSource)
                        .opacity(hasSource ? 1 : 0.45)

                        Button {
                            let metaTitle = group.metadata?.title ?? group.displayTitle
                            viewModel.watchVideo(chosen.entry, titleOverride: metaTitle)
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: "play.fill")
                                    .font(.subheadline.weight(.semibold))
                                Text("Regarder")
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                            .background(
                                group.category.accentColor,
                                in: RoundedRectangle(cornerRadius: 13, style: .continuous)
                            )
                            .foregroundStyle(Color.white)
                        }
                        .buttonStyle(TactileScaleButtonStyle())
                        .disabled(!hasSource)
                        .opacity(hasSource ? 1 : 0.45)
                    }
                } else {
                    Button {
                        viewModel.downloadSingleVersion(chosen.entry)
                        dismiss()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.body.weight(.semibold))
                            Text("Télécharger")
                                .font(.body.weight(.semibold))
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .background(
                            group.category.accentColor,
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                        )
                        .foregroundStyle(Color.white)
                    }
                    .buttonStyle(TactileScaleButtonStyle())
                    .disabled(!hasSource)
                    .opacity(hasSource ? 1 : 0.45)
                }

                if !hasSource {
                    Text("Élément d'exemple sans lien réel · Importez un .torrent, magnet ou URL")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 11)
        .padding(.bottom, 12)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) {
            Divider()
        }
    }

    private func sourceModeShortLabel(for entry: TorrentFileEntry, hasSource: Bool) -> String {
        guard hasSource else { return "· Démo" }
        if viewModel.shouldUseDebrid {
            return "· \(viewModel.debridConfig.activeProvider.displayName)"
        }
        if let direct = entry.directURL, direct.lowercased().hasPrefix("http") {
            return "· Lien direct"
        }
        return "· P2P direct"
    }
}

/// Vignette affiche strictement contrainte à son cadre parent pour ne jamais déborder ni se superposer.
struct MediaPosterThumbnailView: View {
    let urlString: String?
    let category: MediaCategory
    var cornerRadius: CGFloat = 14
    var isLogoStyle: Bool = false

    var body: some View {
        Color.clear
            .overlay {
                ZStack {
                    if isLogoStyle {
                        LinearGradient(
                            colors: [
                                Color(red: 0.11, green: 0.12, blue: 0.17),
                                category.accentColor.opacity(0.45),
                                Color(red: 0.08, green: 0.09, blue: 0.13)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    } else {
                        LinearGradient(
                            colors: [
                                category.accentColor.opacity(0.75),
                                category.accentColor.opacity(0.35),
                                Color(.tertiarySystemGroupedBackground)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    }

                    Image(systemName: category.symbolName)
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.55))

                    if let urlString = urlString, let url = URL(string: urlString) {
                        AsyncImage(url: url) { phase in
                            switch phase {
                            case .success(let image):
                                if isLogoStyle {
                                    ZStack {
                                        Color(red: 0.10, green: 0.11, blue: 0.16)
                                        image
                                            .resizable()
                                            .scaledToFit()
                                            .padding(12)
                                    }
                                } else {
                                    image
                                        .resizable()
                                        .scaledToFill()
                                }
                            default:
                                EmptyView()
                            }
                        }
                    }
                }
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
    }
}
