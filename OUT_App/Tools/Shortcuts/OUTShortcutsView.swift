import SwiftUI

/// Guide et raccourcis prêts à l'emploi pour l'application Raccourcis d'Apple (iOS 16+).
struct OUTShortcutsView: View {
    @ObservedObject var ftpViewModel: FTPViewModel
    @Environment(\.openURL) private var openURL

    private struct ShortcutActionItem: Identifiable {
        let id = UUID()
        let symbol: String
        let tint: Color
        let title: String
        let description: String
    }

    private let actions: [ShortcutActionItem] = [
        ShortcutActionItem(
            symbol: "arrow.up.doc.fill",
            tint: .blue,
            title: "Envoyer un fichier en FTP",
            description: "Accepte Fichiers iPhone, le résultat de « Obtenir le contenu de l'URL », une URL directe, un fichier du Coffre OUT ou le dernier fichier téléchargé."
        ),
        ShortcutActionItem(
            symbol: "arrow.down.doc.fill",
            tint: .teal,
            title: "Télécharger depuis FTP",
            description: "Récupère un fichier distant, le mémorise comme dernier téléchargement dans OUT et le passe à l'action suivante."
        ),
        ShortcutActionItem(
            symbol: "doc.badge.clock.fill",
            tint: .cyan,
            title: "Obtenir un fichier OUT",
            description: "Renvoie en un clic le dernier fichier téléchargé, le dernier fichier ajouté ou un fichier choisi du Coffre OUT."
        ),
        ShortcutActionItem(
            symbol: "list.bullet.rectangle",
            tint: .indigo,
            title: "Lister un dossier FTP",
            description: "Renvoie les noms des fichiers et sous-dossiers pour des automatisations conditionnelles."
        ),
        ShortcutActionItem(
            symbol: "trash.fill",
            tint: .red,
            title: "Supprimer un élément FTP",
            description: "Supprime un fichier ou un dossier distant après transfert ou nettoyage."
        ),
        ShortcutActionItem(
            symbol: "antenna.radiowaves.left.and.right",
            tint: .green,
            title: "Tester un serveur IP & Port",
            description: "Vérifie si l'IP et le port d'un serveur répondent avant de lancer un transfert."
        ),
        ShortcutActionItem(
            symbol: "folder.badge.plus",
            tint: .orange,
            title: "Enregistrer dans Coffre OUT",
            description: "Sauvegarde un fichier, un résultat de « Obtenir le contenu de l'URL » ou un lien URL dans Coffre local OUT."
        )
    ]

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
                            Text("7 actions natives iOS disponibles dans l'application Raccourcis d'Apple.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Button {
                        AppHaptics.selection()
                        if let url = URL(string: "shortcuts://") {
                            openURL(url)
                        }
                    } label: {
                        Label("Ouvrir l'app Raccourcis", systemImage: "arrow.up.forward.app.fill")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .padding(.top, 2)
                }
                .padding(.vertical, 6)
            }

            Section {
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
            } header: {
                Text("Serveurs exposés à Raccourcis (\(ftpViewModel.savedProfiles.count))")
            }

            Section("Actions et sources compatibles") {
                ForEach(actions) { action in
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: action.symbol)
                            .font(.title3)
                            .foregroundStyle(action.tint)
                            .frame(width: 28)
                            .padding(.top, 2)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(action.title)
                                .font(.subheadline.weight(.semibold))
                            Text(action.description)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 3)
                }
            }

            Section("Exemples d'automatisations") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("1. Contenu de l'URL -> Envoyer un fichier en FTP")
                        .font(.caption.weight(.semibold))
                    Text("Place « Obtenir le contenu de l'URL » puis « Envoyer un fichier en FTP » : l'entrée Fichier se connecte automatiquement au résultat précédent.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Divider()

                    Text("2. Choisir dans Fichiers ou Coffre OUT")
                        .font(.caption.weight(.semibold))
                    Text("Touche le champ Fichier pour ouvrir Fichiers iPhone, ou passe Source sur « Choisir dans le Coffre OUT » ou « Dernier fichier téléchargé ».")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Divider()

                    Text("3. Dernier téléchargement -> Envoyer / Partager")
                        .font(.caption.weight(.semibold))
                    Text("Utilise « Obtenir un fichier OUT » ou choisis « Dernier fichier téléchargé » directement comme source dans l'envoi FTP.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Raccourcis iPhone")
        .navigationBarTitleDisplayMode(.inline)
    }
}
