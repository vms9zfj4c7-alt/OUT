import SwiftUI

/// Guide interactif et raccourcis prêts à l'emploi pour l'application Raccourcis d'Apple (iOS 16+).
struct OUTShortcutsView: View {
    @ObservedObject var ftpViewModel: FTPViewModel
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @AppStorage("out_shortcuts_servers_expanded") private var isServersExpanded: Bool = true
    @AppStorage("out_shortcuts_actions_expanded") private var isActionsExpanded: Bool = true
    @AppStorage("out_shortcuts_examples_expanded") private var isExamplesExpanded: Bool = false
    @State private var expandedActionIDs: Set<String> = []

    private struct ShortcutActionItem: Identifiable {
        let id: String
        let symbol: String
        let tint: Color
        let title: String
        let summaryLine: String
        let description: String
        let optionsHint: String
    }

    private let actions: [ShortcutActionItem] = [
        ShortcutActionItem(
            id: "upload",
            symbol: "arrow.up.doc.fill",
            tint: .blue,
            title: "Envoyer un fichier en FTP",
            summaryLine: "Fichiers, URL, Coffre OUT ou dernier téléchargement",
            description: "Accepte Fichiers iPhone, le résultat de « Obtenir le contenu de l'URL », une URL directe, un fichier du Coffre OUT ou le dernier fichier téléchargé.",
            optionsHint: "Options repliables (>): Source, Coffre OUT, URL source, Nom personnalisé, Serveur, Hôte, Port, Utilisateur, Mot de passe."
        ),
        ShortcutActionItem(
            id: "download",
            symbol: "arrow.down.doc.fill",
            tint: .teal,
            title: "Télécharger depuis FTP",
            summaryLine: "Récupère un fichier et le mémorise dans OUT",
            description: "Récupère un fichier distant, le mémorise comme dernier téléchargement dans OUT et le passe à l'action suivante.",
            optionsHint: "Options repliables (>): Enregistrer dans Coffre OUT, Serveur, Hôte, Port, Identifiant, Mot de passe."
        ),
        ShortcutActionItem(
            id: "get_vault",
            symbol: "doc.badge.clock.fill",
            tint: .cyan,
            title: "Obtenir un fichier OUT",
            summaryLine: "Dernier téléchargement, dernier ajout ou fichier précis",
            description: "Renvoie en un clic le dernier fichier téléchargé, le dernier fichier ajouté ou un fichier choisi du Coffre OUT.",
            optionsHint: "Mode sélectionnable en ligne : Dernier téléchargé, Dernier ajouté ou Fichier du Coffre OUT."
        ),
        ShortcutActionItem(
            id: "list",
            symbol: "list.bullet.rectangle",
            tint: .indigo,
            title: "Lister un dossier FTP",
            summaryLine: "Noms des fichiers et dossiers distants",
            description: "Renvoie les noms des fichiers et sous-dossiers pour des automatisations conditionnelles.",
            optionsHint: "Options repliables (>): Fichiers uniquement, Serveur, Hôte, Port, Utilisateur, Mot de passe."
        ),
        ShortcutActionItem(
            id: "delete",
            symbol: "trash.fill",
            tint: .red,
            title: "Supprimer un élément FTP",
            summaryLine: "Nettoyage fichier ou dossier FTP",
            description: "Supprime un fichier ou un dossier distant après transfert ou nettoyage.",
            optionsHint: "Options repliables (>): Est un dossier, Serveur, Hôte, Port, Utilisateur, Mot de passe."
        ),
        ShortcutActionItem(
            id: "probe",
            symbol: "antenna.radiowaves.left.and.right",
            tint: .green,
            title: "Tester un serveur IP & Port",
            summaryLine: "Test TCP rapide vrai/faux",
            description: "Vérifie si l'IP et le port d'un serveur répondent avant de lancer un transfert.",
            optionsHint: "Options repliables (>): Serveur favori, Délai max (secondes)."
        ),
        ShortcutActionItem(
            id: "save_vault",
            symbol: "folder.badge.plus",
            tint: .orange,
            title: "Enregistrer dans Coffre OUT",
            summaryLine: "Import depuis Fichiers ou URL vers Coffre local",
            description: "Sauvegarde un fichier, un résultat de « Obtenir le contenu de l'URL » ou un lien URL dans Coffre local OUT.",
            optionsHint: "Options repliables (>): Sous-dossier, URL source, Nom personnalisé."
        )
    ]

    private var allSectionsCollapsed: Bool {
        !isServersExpanded && !isActionsExpanded && !isExamplesExpanded && expandedActionIDs.isEmpty
    }

    private var foldAnimation: Animation {
        AppleMotion.adaptive(AppleMotion.fluidSpring, reduceMotion: reduceMotion)
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        Image(systemName: "bolt.square.fill")
                            .font(.system(size: 32))
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Compatible Raccourcis & Siri")
                                .font(.headline)
                            Text("7 actions natives iOS avec paramètres avancés repliables dans l'app Raccourcis.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    HStack(spacing: 8) {
                        Button {
                            AppHaptics.selection()
                            if let url = URL(string: "shortcuts://") {
                                openURL(url)
                            }
                        } label: {
                            Label("Ouvrir Raccourcis", systemImage: "arrow.up.forward.app.fill")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)

                        Button {
                            AppHaptics.selection()
                            withAnimation(foldAnimation) {
                                let shouldExpand = allSectionsCollapsed
                                isServersExpanded = shouldExpand
                                isActionsExpanded = shouldExpand
                                isExamplesExpanded = shouldExpand
                                expandedActionIDs = shouldExpand ? Set(actions.map(\.id)) : []
                            }
                        } label: {
                            Label(
                                allSectionsCollapsed ? "Tout déplier" : "Tout replier",
                                systemImage: allSectionsCollapsed ? "chevron.down.circle" : "chevron.up.circle"
                            )
                            .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(.top, 2)
                }
                .padding(.vertical, 6)
            }

            Section {
                if isServersExpanded {
                    if ftpViewModel.savedProfiles.isEmpty {
                        Label("Enregistre d'abord un serveur dans Client FTP pour le choisir directement dans Raccourcis.", systemImage: "info.circle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(ftpViewModel.savedProfiles) { profile in
                            HStack(spacing: 10) {
                                Image(systemName: "externaldrive.connected.to.line.below")
                                    .foregroundStyle(.blue)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(profile.displayTitle)
                                        .font(.subheadline.weight(.semibold))
                                    Text("\(profile.host):\(profile.port) • \(profile.username)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text("Prêt")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.green)
                            }
                        }
                    }
                }
            } header: {
                collapsibleHeader(
                    title: "Serveurs exposés à Raccourcis (\(ftpViewModel.savedProfiles.count))",
                    isExpanded: $isServersExpanded
                )
            }

            Section {
                if isActionsExpanded {
                    ForEach(actions) { action in
                        let isRowExpanded = expandedActionIDs.contains(action.id)
                        Button {
                            AppHaptics.selection()
                            withAnimation(foldAnimation) {
                                if isRowExpanded {
                                    expandedActionIDs.remove(action.id)
                                } else {
                                    expandedActionIDs.insert(action.id)
                                }
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 12) {
                                    Image(systemName: action.symbol)
                                        .font(.title3)
                                        .foregroundStyle(action.tint)
                                        .frame(width: 28)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(action.title)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                        Text(action.summaryLine)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(isRowExpanded ? 3 : 1)
                                    }

                                    Spacer(minLength: 6)

                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                        .rotationEffect(.degrees(isRowExpanded ? 90 : 0))
                                }

                                if isRowExpanded {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(action.description)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        Text(action.optionsHint)
                                            .font(.caption2)
                                            .foregroundStyle(.orange)
                                    }
                                    .padding(.leading, 40)
                                    .transition(.opacity.combined(with: .move(edge: .top)))
                                }
                            }
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            } header: {
                collapsibleHeader(
                    title: "Actions et options (\(actions.count))",
                    isExpanded: $isActionsExpanded
                )
            }

            Section {
                if isExamplesExpanded {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("1. Contenu de l'URL -> Envoyer un fichier en FTP")
                            .font(.caption.weight(.semibold))
                        Text("Place « Obtenir le contenu de l'URL » puis « Envoyer un fichier en FTP » : l'entrée Fichier se connecte automatiquement au résultat précédent.")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Divider()

                        Text("2. Choisir dans Fichiers ou Coffre OUT")
                            .font(.caption.weight(.semibold))
                        Text("Touche le champ Fichier pour ouvrir Fichiers iPhone, ou déplie la flèche (>) et passe Source sur « Choisir dans le Coffre OUT » ou « Dernier fichier téléchargé ».")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Divider()

                        Text("3. Dernier téléchargement -> Envoyer / Partager")
                            .font(.caption.weight(.semibold))
                        Text("Utilise « Obtenir un fichier OUT » ou sélectionne « Dernier fichier téléchargé » directement comme source dans l'envoi FTP.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
            } header: {
                collapsibleHeader(
                    title: "Exemples d'automatisations (3)",
                    isExpanded: $isExamplesExpanded
                )
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Raccourcis iPhone")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func collapsibleHeader(title: String, isExpanded: Binding<Bool>) -> some View {
        Button {
            AppHaptics.selection()
            withAnimation(foldAnimation) {
                isExpanded.wrappedValue.toggle()
            }
        } label: {
            HStack(spacing: 6) {
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(isExpanded.wrappedValue ? "Replier" : "Déplier")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.orange)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.orange)
                    .rotationEffect(.degrees(isExpanded.wrappedValue ? 90 : 0))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .textCase(nil)
    }
}
