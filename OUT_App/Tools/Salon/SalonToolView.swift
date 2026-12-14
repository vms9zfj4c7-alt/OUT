import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct SalonToolView: View {
    @ObservedObject var viewModel: SalonViewModel

    @State private var lobbyMode: LobbyMode = .join
    @State private var roomNameInput = ""
    @State private var joinCodeInput = ""
    @State private var selectedComposerTab: ComposerTab = .text

    @State private var showComposerSheet = false
    @State private var showMembersExpanded = false
    @State private var showConfigSheet = false
    @State private var showFileImporter = false
    @State private var showPhotosPicker = false
    @State private var showVaultPicker = false
    @State private var selectedPhotoItems: [PhotosPickerItem] = []

    enum LobbyMode: String, CaseIterable, Identifiable {
        case join = "Rejoindre"
        case create = "Créer"
        var id: String { rawValue }
    }

    enum ComposerTab: String, CaseIterable, Identifiable {
        case text = "Texte"
        case code = "Code"
        var id: String { rawValue }
    }

    var body: some View {
        Group {
            switch viewModel.viewPhase {
            case .lobby:
                lobbyView
            case .waiting(let code, let status):
                waitingView(code: code, status: status)
            case .activeRoom(let code):
                activeRoomView(code: code)
            }
        }
        .navigationTitle("Salon")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if case .activeRoom(let code) = viewModel.viewPhase {
                    Menu {
                        Button {
                            selectedComposerTab = .text
                            showComposerSheet = true
                        } label: {
                            Label("Écrire un texte", systemImage: "text.alignleft")
                        }

                        Button {
                            selectedComposerTab = .code
                            showComposerSheet = true
                        } label: {
                            Label("Partager du code", systemImage: "chevron.left.forwardslash.chevron.right")
                        }

                        Divider()

                        Button {
                            showFileImporter = true
                        } label: {
                            Label("Envoyer un fichier", systemImage: "doc")
                        }

                        Button {
                            showPhotosPicker = true
                        } label: {
                            Label("Envoyer photo / vidéo", systemImage: "photo.on.rectangle")
                        }

                        Button {
                            showVaultPicker = true
                        } label: {
                            Label("Depuis Coffre OUT", systemImage: "folder")
                        }
                    } label: {
                        Image(systemName: "plus")
                            .accessibilityLabel("Partager dans le salon")
                    }

                    Menu {
                        Button {
                            viewModel.copyText(code, label: "Code \(code) copié.")
                        } label: {
                            Label("Copier le code (\(code))", systemImage: "doc.on.doc")
                        }

                        if viewModel.config?.normalizedWebAppBaseURL != nil {
                            Button {
                                viewModel.copyInviteLink(for: code)
                            } label: {
                                Label("Copier le lien web", systemImage: "link")
                            }
                        }

                        if !viewModel.cachedItems.isEmpty {
                            Button {
                                viewModel.clearCurrentRoomCache()
                            } label: {
                                Label("Vider le cache local", systemImage: "internaldrive")
                            }
                        }

                        Button {
                            AppHaptics.selection()
                            showConfigSheet = true
                        } label: {
                            Label("Configuration Firebase", systemImage: "gearshape")
                        }

                        Divider()

                        if viewModel.isHost {
                            Button(role: .destructive) {
                                Task { await viewModel.closeAndPurgeRoom() }
                            } label: {
                                Label("Fermer le salon", systemImage: "xmark.circle")
                            }
                        } else {
                            Button(role: .destructive) {
                                Task { await viewModel.leaveRoom() }
                            } label: {
                                Label("Quitter le salon", systemImage: "rectangle.portrait.and.arrow.right")
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .accessibilityLabel("Options du salon")
                    }
                } else {
                    Button {
                        AppHaptics.selection()
                        showConfigSheet = true
                    } label: {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(viewModel.isConfigured ? Color.green : Color.orange)
                                .frame(width: 7, height: 7)
                            Text(viewModel.isConfigured ? "Firebase" : "Configurer")
                                .font(.caption.weight(.semibold))
                        }
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 6) {
                if let err = viewModel.errorMessage {
                    HStack {
                        Text(err)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("OK") {
                            viewModel.errorMessage = nil
                        }
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Color.red.opacity(0.92), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                } else if let notice = viewModel.statusNotice {
                    Text(notice)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(.ultraThinMaterial, in: Capsule())
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
        .sheet(isPresented: $showComposerSheet) {
            SalonComposerSheet(
                viewModel: viewModel,
                selectedTab: $selectedComposerTab,
                isPresented: $showComposerSheet
            )
        }
        .sheet(isPresented: $showConfigSheet) {
            SalonConfigSheet(viewModel: viewModel)
        }
        .sheet(isPresented: $showFileImporter) {
            OUTDocumentPickerSheet { urls in
                Task {
                    for url in urls {
                        await viewModel.sendFile(at: url)
                    }
                }
            }
        }
        .sheet(isPresented: $showVaultPicker) {
            SalonVaultFilePickerSheet(localFilesService: viewModel.localFilesService) { url in
                Task {
                    await viewModel.sendFile(at: url)
                }
            }
        }
        .photosPicker(
            isPresented: $showPhotosPicker,
            selection: $selectedPhotoItems,
            maxSelectionCount: 10,
            matching: .any(of: [.images, .videos])
        )
        .onChange(of: selectedPhotoItems) { newItems in
            guard !newItems.isEmpty else { return }
            let picked = newItems
            selectedPhotoItems = []
            Task {
                for (index, item) in picked.enumerated() {
                    if let resolved = await PickedMediaFile.resolve(item: item, index: index) {
                        await viewModel.sendFile(at: resolved.url)
                        try? FileManager.default.removeItem(at: resolved.url)
                    }
                }
            }
        }
        .fullScreenCover(item: $viewModel.activeVideoPlayerItem) { launchItem in
            OUTVideoPlayerView(item: launchItem)
        }
        .onAppear {
            if !viewModel.isConfigured {
                showConfigSheet = true
            } else if viewModel.viewPhase == .lobby {
                Task { await viewModel.reconcileStaleLobbyCaches() }
            }
        }
        .onChange(of: viewModel.viewPhase) { phase in
            if phase == .lobby {
                roomNameInput = ""
                joinCodeInput = ""
                showComposerSheet = false
                showMembersExpanded = false
                Task { await viewModel.reconcileStaleLobbyCaches() }
            }
        }
    }

    // MARK: - Vue Accueil Salon

    private var lobbyView: some View {
        List {
            if !viewModel.isConfigured {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Connexion Firebase requise")
                            .font(.subheadline.weight(.semibold))
                        Text("Importez la configuration depuis l'URL de votre site Salon ou collez votre objet firebaseConfig pour synchroniser iPhone et navigateur.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Configurer Firebase") {
                            showConfigSheet = true
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    .padding(.vertical, 4)
                }
            }

            Section {
                Picker("Mode", selection: $lobbyMode) {
                    ForEach(LobbyMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                if lobbyMode == .join {
                    TextField("Code à 6 caractères (ex. A7K9P2)", text: $joinCodeInput)
                        .font(.system(.title3, design: .monospaced).weight(.semibold))
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .onChange(of: joinCodeInput) { val in
                            let norm = SalonViewModel.normalizeRoomCode(val)
                            if norm != val { joinCodeInput = norm }
                        }

                    Button {
                        AppHaptics.medium()
                        Task { await viewModel.joinRoom(rawCode: joinCodeInput) }
                    } label: {
                        HStack {
                            Text("Demander l'accès")
                                .fontWeight(.semibold)
                            Spacer()
                            if viewModel.isBusy { ProgressView() }
                        }
                    }
                    .disabled(viewModel.isBusy || joinCodeInput.count < 6)
                } else {
                    TextField("Nom du salon (optionnel)", text: $roomNameInput)

                    Button {
                        AppHaptics.medium()
                        Task { await viewModel.createRoom(named: roomNameInput) }
                    } label: {
                        HStack {
                            Text("Créer un salon")
                                .fontWeight(.semibold)
                            Spacer()
                            if viewModel.isBusy { ProgressView() }
                        }
                    }
                    .disabled(viewModel.isBusy)
                }
            } footer: {
                Text(lobbyMode == .join
                     ? "Saisissez le code affiché sur l'appareil hôte pour demander l'accès."
                     : "Les partages restent disponibles pendant la session puis sont purgés à la fermeture.")
            }

            Section("Identité") {
                TextField("Nom affiché", text: $viewModel.displayName)
                    .textInputAutocapitalization(.words)
            }

            if !viewModel.archiveItems.isEmpty {
                Section {
                    ForEach(viewModel.archiveItems.prefix(25)) { cached in
                        archiveRow(cached)
                    }
                } header: {
                    HStack {
                        Text("En cache sur cet iPhone")
                        Spacer()
                        Button("Tout effacer") {
                            viewModel.clearAllLocalCache()
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.red)
                        .textCase(nil)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    // MARK: - Vue Salle d'attente

    private func waitingView(code: String, status: SalonMemberStatus) -> some View {
        VStack(spacing: 20) {
            Spacer()

            Text(code)
                .font(.system(size: 30, weight: .bold, design: .monospaced))
                .tracking(6)
                .padding(.horizontal, 24)
                .padding(.vertical, 14)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

            if let name = viewModel.activeRoom?.name {
                Text(name)
                    .font(.title3.weight(.semibold))
            }

            if status == .rejected {
                Text("L'accès à ce salon a été refusé par l'hôte.")
                    .font(.subheadline)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
            } else {
                ProgressView()
                Text("Demande envoyée. En attente de validation par l'hôte...")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
            }

            Button("Retour à l'accueil") {
                Task { await viewModel.cancelWaiting() }
            }
            .buttonStyle(.bordered)
            .padding(.top, 8)

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
    }

    // MARK: - Vue Salon Actif

    private func activeRoomView(code: String) -> some View {
        List {
            // En-tête compact du salon
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(viewModel.activeRoom?.name ?? "Salon")
                                .font(.headline)
                            Text("\(viewModel.isHost ? "Hôte" : "Participant") · \(viewModel.approvedMembers.count) appareil\(viewModel.approvedMembers.count > 1 ? "s" : "")")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Button {
                            AppHaptics.selection()
                            viewModel.copyText(code, label: "Code \(code) copié.")
                        } label: {
                            HStack(spacing: 4) {
                                Text(code)
                                    .font(.system(.subheadline, design: .monospaced).weight(.bold))
                                    .tracking(2)
                                Image(systemName: "doc.on.doc")
                                    .font(.caption2)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.borderless)
                        .fixedSize()

                        Menu {
                            Button {
                                selectedComposerTab = .text
                                showComposerSheet = true
                            } label: {
                                Label("Texte", systemImage: "text.alignleft")
                            }
                            Button {
                                selectedComposerTab = .code
                                showComposerSheet = true
                            } label: {
                                Label("Code", systemImage: "chevron.left.forwardslash.chevron.right")
                            }
                            Divider()
                            Button {
                                showFileImporter = true
                            } label: {
                                Label("Fichier", systemImage: "doc")
                            }
                            Button {
                                showPhotosPicker = true
                            } label: {
                                Label("Photo / Vidéo", systemImage: "photo.on.rectangle")
                            }
                            Button {
                                showVaultPicker = true
                            } label: {
                                Label("Coffre OUT", systemImage: "folder")
                            }
                        } label: {
                            Label("Partager", systemImage: "plus")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .fixedSize()
                    }

                    if let uploadText = viewModel.uploadProgressText {
                        VStack(alignment: .leading, spacing: 6) {
                            ProgressView(value: viewModel.uploadProgressFraction)
                            Text(uploadText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.top, 2)
                    }
                }
                .padding(.vertical, 2)
            }

            // Demandes en attente pour l'hôte
            if viewModel.isHost && !viewModel.pendingMembers.isEmpty {
                Section("Demandes d'accès (\(viewModel.pendingMembers.count))") {
                    ForEach(viewModel.pendingMembers) { reqMember in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(reqMember.displayName)
                                    .font(.subheadline.weight(.semibold))
                                Text("Souhaite rejoindre")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Valider") {
                                AppHaptics.success()
                                Task { await viewModel.approveMember(reqMember) }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .fixedSize()

                            Button("Refuser", role: .destructive) {
                                AppHaptics.warning()
                                Task { await viewModel.rejectMember(reqMember) }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .fixedSize()
                        }
                    }
                }
            }

            // Flux partagé en premier
            Section {
                if viewModel.feedEntries.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Aucun partage pour le moment.")
                            .font(.subheadline.weight(.medium))
                        Text("Utilisez + ou Partager pour envoyer un texte, du code ou un fichier (20 Mo max).")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Partager un contenu") {
                            selectedComposerTab = .text
                            showComposerSheet = true
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.vertical, 4)
                } else {
                    ForEach(viewModel.feedEntries) { entry in
                        feedEntryCard(entry)
                    }
                }
            } header: {
                HStack {
                    Text("Partages")
                    Spacer()
                    if !viewModel.cachedItems.isEmpty {
                        Button("Vider le cache") {
                            viewModel.clearCurrentRoomCache()
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.red)
                        .textCase(nil)
                    }
                }
            }

            // Appareils connectés (repliés par défaut)
            Section {
                DisclosureGroup(
                    "Appareils connectés (\(viewModel.approvedMembers.count))",
                    isExpanded: $showMembersExpanded
                ) {
                    ForEach(viewModel.approvedMembers) { member in
                        HStack(spacing: 10) {
                            Circle()
                                .fill(viewModel.isMemberOnline(member) ? Color.green : Color.secondary)
                                .frame(width: 8, height: 8)

                            Text(member.displayName)
                                .font(.subheadline)

                            if member.uid == viewModel.authUID {
                                Text("vous")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            if member.role == .host {
                                Text("hôte")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                            }
                            Spacer()

                            if viewModel.isHost && member.uid != viewModel.authUID {
                                Button("Retirer") {
                                    Task { await viewModel.rejectMember(member) }
                                }
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.red)
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    // MARK: - Cartes de contenu

    @ViewBuilder
    private func feedEntryCard(_ entry: SalonFeedEntry) -> some View {
        let cachedURL = entry.kind == .file ? viewModel.cachedFileURL(for: entry) : nil
        let entryFileName = entry.fileName.isEmpty ? entry.title : entry.fileName
        let isPlayableVideo = cachedURL != nil && viewModel.canPlayInVideoPlayer(fileName: entryFileName)
        let canPurgeServer = entry.serverTransfer.map { viewModel.isHost || $0.senderUid == viewModel.authUID } ?? false
        let canSaveVault = entry.cachedItem != nil || !entry.textBody.isEmpty
        let hasSecondaryMenu = isPlayableVideo || canSaveVault || canPurgeServer || entry.cachedItem != nil

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title)
                        .font(.subheadline.weight(.semibold))
                    Text(entrySubtitle(entry))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                statusPill(for: entry)
            }

            if entry.kind == .text {
                Text(entry.textBody)
                    .font(.subheadline)
                    .textSelection(.enabled)
                    .lineLimit(12)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else if entry.kind == .code {
                ScrollView(.horizontal, showsIndicators: true) {
                    Text(entry.textBody)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(10)
                }
                .frame(maxWidth: .infinity, maxHeight: 220, alignment: .leading)
                .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                HStack {
                    Text(entryFileName)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                    Spacer()
                    Text(OUTFormatters.formatSize(entry.byteSize))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(10)
                .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            if let dlStatus = viewModel.downloadProgressById[entry.transferId] {
                Text(dlStatus)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if entry.kind == .text || entry.kind == .code || cachedURL != nil || hasSecondaryMenu {
                HStack(spacing: 10) {
                    if entry.kind == .text || entry.kind == .code {
                        Button("Copier") {
                            viewModel.copyText(entry.textBody)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .fixedSize()
                    } else if let fileURL = cachedURL {
                        if isPlayableVideo {
                            Button("Lire") {
                                viewModel.openVideoFromEntry(entry)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .fixedSize()
                        } else {
                            ShareLink(item: fileURL) {
                                Text("Partager")
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .fixedSize()
                        }
                    }

                    Spacer()

                    if hasSecondaryMenu {
                        Menu {
                            if let fileURL = cachedURL, isPlayableVideo {
                                ShareLink(item: fileURL) {
                                    Label("Partager le fichier", systemImage: "square.and.arrow.up")
                                }
                            }

                            if canSaveVault {
                                Button {
                                    viewModel.saveToLocalVault(entry)
                                } label: {
                                    Label("Enregistrer dans OUT", systemImage: "folder.badge.plus")
                                }
                            }

                            if canPurgeServer {
                                Button(role: .destructive) {
                                    Task { await viewModel.purgeServerEntry(entry) }
                                } label: {
                                    Label("Purger du serveur", systemImage: "trash")
                                }
                            }

                            if entry.cachedItem != nil {
                                Button {
                                    viewModel.deleteCachedEntry(roomCode: entry.roomCode, transferId: entry.transferId)
                                } label: {
                                    Label("Retirer du cache", systemImage: "xmark.circle")
                                }
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .font(.title3)
                                .foregroundStyle(.secondary)
                                .frame(width: 32, height: 28)
                                .accessibilityLabel("Plus d'actions")
                        }
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func archiveRow(_ cached: SalonCachedItem) -> some View {
        let cachedURL = viewModel.cachedFileURL(for: cached)
        let cachedFileName = cached.fileName.isEmpty ? cached.title : cached.fileName
        let isPlayableVideo = cachedURL != nil && viewModel.canPlayInVideoPlayer(fileName: cachedFileName)

        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(cached.title.isEmpty ? cached.fileName : cached.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                Text("Salon \(cached.roomCode)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            }

            Text("\(cached.kind.displayLabel) · \(cached.senderName) · \(OUTFormatters.formatSize(cached.byteSize))")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                if cached.kind == .text || cached.kind == .code {
                    Button("Copier") {
                        viewModel.copyText(cached.textBody)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .fixedSize()
                } else if let url = cachedURL {
                    if isPlayableVideo {
                        Button("Lire") {
                            viewModel.openVideoFromArchive(cached)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.mini)
                        .fixedSize()
                    } else {
                        ShareLink(item: url) {
                            Text("Partager")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .fixedSize()
                    }
                }

                Spacer()

                Menu {
                    if let url = cachedURL, isPlayableVideo {
                        ShareLink(item: url) {
                            Label("Partager le fichier", systemImage: "square.and.arrow.up")
                        }
                    }

                    Button {
                        viewModel.saveCachedItemToLocalVault(cached)
                    } label: {
                        Label("Enregistrer dans OUT", systemImage: "folder.badge.plus")
                    }

                    Button(role: .destructive) {
                        viewModel.deleteCachedEntry(roomCode: cached.roomCode, transferId: cached.transferId)
                    } label: {
                        Label("Supprimer du cache", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 24)
                        .accessibilityLabel("Actions sur l'archive")
                }
            }
        }
        .padding(.vertical, 3)
    }

    private func entrySubtitle(_ entry: SalonFeedEntry) -> String {
        let sender = entry.senderUid == viewModel.authUID ? "\(entry.senderName) (vous)" : entry.senderName
        if entry.kind == .code {
            return "Code (\(entry.language)) · \(sender)"
        }
        if entry.kind == .file {
            return "Fichier · \(OUTFormatters.formatSize(entry.byteSize)) · \(sender)"
        }
        return "Texte · \(sender)"
    }

    @ViewBuilder
    private func statusPill(for entry: SalonFeedEntry) -> some View {
        if let srv = entry.serverTransfer, !srv.ready {
            Text("Envoi...")
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.orange.opacity(0.16), in: Capsule())
        } else if entry.serverTransfer == nil && entry.cachedItem != nil {
            Text("Cache local · Purgé")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.green)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.green.opacity(0.14), in: Capsule())
        } else if let srv = entry.serverTransfer, entry.cachedItem != nil {
            let expected = max(srv.recipientUids.count, viewModel.activeApprovedMemberUIDs().count)
            Text(expected <= 1 ? "En attente d'un pair" : "Reçu \(srv.ackedBy.count)/\(expected)")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.accentColor.opacity(0.14), in: Capsule())
        } else {
            Text("Transit")
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color(.tertiarySystemFill), in: Capsule())
        }
    }
}

// MARK: - Modale de composition Texte / Code

private struct SalonComposerSheet: View {
    @ObservedObject var viewModel: SalonViewModel
    @Binding var selectedTab: SalonToolView.ComposerTab
    @Binding var isPresented: Bool

    @State private var textTitleInput = ""
    @State private var textBodyInput = ""
    @State private var codeTitleInput = ""
    @State private var codeLanguage = "swift"
    @State private var codeBodyInput = ""

    private let codeLanguages = [
        ("texte", "Brut"),
        ("swift", "Swift"),
        ("javascript", "JavaScript"),
        ("typescript", "TypeScript"),
        ("python", "Python"),
        ("html", "HTML"),
        ("css", "CSS"),
        ("json", "JSON"),
        ("bash", "Shell / Bash"),
        ("sql", "SQL"),
        ("c", "C / C++")
    ]

    private var canSend: Bool {
        let body = selectedTab == .text ? textBodyInput : codeBodyInput
        return !viewModel.isBusy && !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Type", selection: $selectedTab) {
                        ForEach(SalonToolView.ComposerTab.allCases) { tab in
                            Text(tab.rawValue).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                if selectedTab == .text {
                    Section("Texte") {
                        TextField("Titre (optionnel)", text: $textTitleInput)
                        TextEditor(text: $textBodyInput)
                            .frame(minHeight: 160, maxHeight: 280)
                            .font(.body)
                    }
                } else {
                    Section("Code") {
                        TextField("Nom du fichier / titre (ex. script.py)", text: $codeTitleInput)
                        Picker("Langage", selection: $codeLanguage) {
                            ForEach(codeLanguages, id: \.0) { item in
                                Text(item.1).tag(item.0)
                            }
                        }
                        TextEditor(text: $codeBodyInput)
                            .frame(minHeight: 180, maxHeight: 300)
                            .font(.system(.footnote, design: .monospaced))
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                    }
                }
            }
            .navigationTitle("Partager")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") {
                        isPresented = false
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Envoyer") {
                        AppHaptics.medium()
                        Task {
                            let ok: Bool
                            if selectedTab == .text {
                                ok = await viewModel.sendTextOrCode(
                                    kind: .text,
                                    title: textTitleInput,
                                    language: "texte",
                                    body: textBodyInput
                                )
                            } else {
                                ok = await viewModel.sendTextOrCode(
                                    kind: .code,
                                    title: codeTitleInput,
                                    language: codeLanguage,
                                    body: codeBodyInput
                                )
                            }
                            if ok {
                                isPresented = false
                            }
                        }
                    }
                    .disabled(!canSend)
                }
            }
        }
    }
}

// MARK: - Modale de configuration Firebase

private struct SalonConfigSheet: View {
    @ObservedObject var viewModel: SalonViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var webURLInput = ""
    @State private var rawConfigInput = ""
    @State private var sheetError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Site OUT par défaut") {
                    Button("Connecter à https://out-salon-app.web.app") {
                        sheetError = nil
                        Task {
                            do {
                                try await viewModel.applyConfig(.defaultOUTSite)
                                dismiss()
                            } catch {
                                sheetError = error.localizedDescription
                            }
                        }
                    }
                    .disabled(viewModel.isBusy)
                }

                Section("Importer automatiquement depuis votre site") {
                    TextField("URL du site (ex. https://mon-salon.web.app)", text: $webURLInput)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    Button("Importer depuis l'URL Firebase") {
                        sheetError = nil
                        Task {
                            do {
                                _ = try await viewModel.importConfigFromWebURL(webURLInput)
                                dismiss()
                            } catch {
                                sheetError = error.localizedDescription
                            }
                        }
                    }
                    .disabled(viewModel.isBusy || webURLInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                Section("Ou coller l'objet firebaseConfig") {
                    TextEditor(text: $rawConfigInput)
                        .frame(minHeight: 130)
                        .font(.system(.caption, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)

                    Button("Enregistrer la configuration") {
                        sheetError = nil
                        Task {
                            do {
                                var cfg = try SalonFirebaseConfig.parse(
                                    from: rawConfigInput,
                                    existingWebURL: webURLInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : webURLInput
                                )
                                if !webURLInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    cfg.webAppURL = webURLInput.trimmingCharacters(in: .whitespacesAndNewlines)
                                }
                                try await viewModel.applyConfig(cfg)
                                dismiss()
                            } catch {
                                sheetError = error.localizedDescription
                            }
                        }
                    }
                    .disabled(viewModel.isBusy || rawConfigInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if let cfg = viewModel.config {
                    Section("Projet actif") {
                        LabeledContent("Projet ID", value: cfg.projectId)
                        if let uid = viewModel.authUID {
                            LabeledContent("Session anonyme", value: String(uid.prefix(12)) + "...")
                        }
                        Button("Réinitialiser la configuration", role: .destructive) {
                            viewModel.resetConfig()
                            rawConfigInput = ""
                            webURLInput = ""
                        }
                    }
                }

                if let err = sheetError {
                    Section {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Configuration Salon")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") { dismiss() }
                }
            }
            .onAppear {
                if let cfg = viewModel.config {
                    webURLInput = cfg.webAppURL ?? ""
                    let payload: [String: String] = [
                        "apiKey": cfg.apiKey,
                        "authDomain": cfg.authDomain,
                        "projectId": cfg.projectId,
                        "appId": cfg.appId ?? ""
                    ].filter { !$0.value.isEmpty }
                    if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]),
                       let str = String(data: data, encoding: .utf8) {
                        rawConfigInput = str
                    }
                }
            }
        }
    }
}

// MARK: - Sélecteur de fichier depuis Coffre local OUT

private struct SalonVaultFilePickerSheet: View {
    @ObservedObject var localFilesService: LocalFilesService
    @Environment(\.dismiss) private var dismiss
    let onSelectFile: (URL) -> Void

    var body: some View {
        NavigationStack {
            List {
                if !localFilesService.isAtRoot {
                    Button {
                        localFilesService.goUp()
                    } label: {
                        Label("Dossier parent", systemImage: "arrow.up.doc")
                    }
                }

                ForEach(localFilesService.items) { item in
                    Button {
                        if item.isDirectory {
                            localFilesService.enterDirectory(item)
                        } else {
                            dismiss()
                            onSelectFile(item.url)
                        }
                    } label: {
                        HStack {
                            Image(systemName: item.isDirectory ? "folder.fill" : "doc.fill")
                                .foregroundStyle(item.isDirectory ? Color.accentColor : Color.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name)
                                    .foregroundStyle(.primary)
                                Text(item.formattedSize)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Coffre local OUT")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { dismiss() }
                }
            }
            .onAppear {
                localFilesService.refresh()
            }
        }
    }
}
