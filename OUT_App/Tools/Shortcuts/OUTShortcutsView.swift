import SwiftUI
import UIKit

/// Guide intégré et accès rapide aux actions OUT disponibles dans l'app Raccourcis d'iPhone.
struct OUTShortcutsView: View {
    @ObservedObject var ftpViewModel: FTPViewModel

    private struct ShortcutActionInfo: Identifiable {
        let id = UUID()
        let symbol: String
        let color: Color
        let title: String
        let summary: String
    }

    private let actions: [ShortcutActionInfo] = [
        ShortcutActionInfo(
            symbol: "arrow.up.doc.fill",
            color: .blue,
            title: "Envoyer un fichier sur FTP",
            summary: "Envoie un fichier ou média reçu depuis Partager ou un autre raccourci."
        ),
        ShortcutActionInfo(
            symbol: "arrow.down.doc.fill",
            color: .teal,
            title: "Télécharger depuis FTP",
            summary: "Récupère un fichier distant et peut l'enregistrer dans Coffre OUT."
        ),
        ShortcutActionInfo(
            symbol: "list.bullet.rectangle.fill",
            color: .indigo,
            title: "Lister un dossier FTP",
            summary: "Retourne la liste des chemins pour boucler sur des fichiers."
        ),
        ShortcutActionInfo(
            symbol: "trash.fill",
            color: .red,
            title: "Supprimer un élément FTP",
            summary: "Supprime à distance un fichier ou un dossier complet."
        ),
        ShortcutActionInfo(
            symbol: "antenna.radiowaves.left.and.right",
            color: .purple,
            title: "Tester un serveur IP & Port",
            summary: "Retourne Vrai ou Faux si le serveur répond avant un transfert."
        ),
        ShortcutActionInfo(
            symbol: "folder.badge.plus",
            color: .orange,
            title: "Enregistrer dans Coffre OUT",
            summary: "Classe directement un fichier dans Documents/OUT sur iPhone."
        )
    ]

    var body: some View {
        Form {
            Section {
                Button {
                    AppHaptics.medium()
                    openShortcutsURL("shortcuts://create-shortcut")
                } label: {
                    Label("Créer un raccourci", systemImage: "plus.circle.fill")
                        .font(.body.weight(.semibold))
                }

                Button {
                    AppHaptics.selection()
                    openShortcutsURL("shortcuts://")
                } label: {
                    Label("Ouvrir l'app Raccourcis", systemImage: "arrow.up.forward.app")
                }
            } header: {
                Text("Raccourcis Apple")
            } footer: {
                Text("Dans Raccourcis, touchez « Ajouter une action » puis cherchez OUT.")
            }

            Section("Serveur automatique") {
                if let fallback = ftpViewModel.savedProfiles.first ?? FTPProfileStore.loadLastUsedProfile() {
                    HStack(spacing: 12) {
                        Image(systemName: "server.rack")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(fallback.displayTitle)
                                .font(.subheadline.weight(.semibold))
                            Text(fallback.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("Par défaut")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.accentColor.opacity(0.16))
                            .foregroundStyle(Color.accentColor)
                            .clipShape(Capsule())
                    }
                    .padding(.vertical, 2)
                } else {
                    Text("Connectez-vous une fois à un serveur FTP dans OUT pour le réutiliser automatiquement dans vos raccourcis.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("6 actions disponibles") {
                ForEach(actions) { item in
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(item.color.opacity(0.15))
                                .frame(width: 34, height: 34)
                            Image(systemName: item.symbol)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(item.color)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .font(.subheadline.weight(.semibold))
                            Text(item.summary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            Section("Exemples d'usage") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Partage rapide vers FTP")
                        .font(.subheadline.weight(.semibold))
                    Text("Activez « Afficher dans la feuille de partage » sur un raccourci avec l'action Envoyer un fichier sur FTP.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Sauvegarde conditionnelle Wi-Fi")
                        .font(.subheadline.weight(.semibold))
                    Text("Testez le port avec « Tester un serveur IP & Port » : s'il vaut Vrai, lancez le téléchargement ou l'envoi automatique.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }
        }
        .navigationTitle("Raccourcis iPhone")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func openShortcutsURL(_ raw: String) {
        guard let url = URL(string: raw) else { return }
        UIApplication.shared.open(url)
    }
}
