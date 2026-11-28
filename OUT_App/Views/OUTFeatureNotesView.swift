import SwiftUI

/// Note récapitulative des fonctionnalités disponibles dans OUT (iOS 16+).
struct OUTFeatureNotesView: View {
    @Environment(\.dismiss) private var dismiss

    private struct FeatureEntry: Identifiable {
        let symbol: String
        let tint: Color
        let title: String
        let detail: String

        var id: String { title }
    }

    private static let mainFeatures: [FeatureEntry] = [
        FeatureEntry(
            symbol: "arrow.up.arrow.down.circle.fill",
            tint: .blue,
            title: "Client FTP complet & rapide",
            detail: "Connexion par IP/Port, favoris, mode passif, création/suppression de dossiers et fichiers, copie de chemin et recherche locale ou récursive."
        ),
        FeatureEntry(
            symbol: "gauge.with.dots.needle.67percent",
            tint: .teal,
            title: "Vitesse & temps restant intelligents",
            detail: "Analyse lissée des variations de débit pour éviter que l'estimation restante saute sans arrêt."
        ),
        FeatureEntry(
            symbol: "lock.rectangle.on.rectangle.fill",
            tint: .green,
            title: "Écran verrouillé & Dynamic Island (iOS 16.2+)",
            detail: "Suit la progression, le débit et le temps restant du transfert FTP sans laisser l'application ouverte, avec test intégré dans Outils."
        ),
        FeatureEntry(
            symbol: "folder.fill",
            tint: .cyan,
            title: "Coffre local & Photothèque",
            detail: "Enregistre les téléchargements dans Fichiers iOS (dossier OUT), importe photos/vidéos ou fichiers et affiche l'aperçu QuickLook."
        ),
        FeatureEntry(
            symbol: "antenna.radiowaves.left.and.right",
            tint: .indigo,
            title: "Testeur IP & Port",
            detail: "Affiche l'adresse IP Wi-Fi de l'iPhone et mesure la latence TCP d'un serveur."
        )
    ]

    private static let shortcutFeatures: [FeatureEntry] = [
        FeatureEntry(
            symbol: "arrow.up.doc.fill",
            tint: .orange,
            title: "Envoyer un fichier en FTP",
            detail: "Accepte Fichiers iPhone, une variable/action Raccourcis, du texte, une URL, le Coffre OUT ou le dernier téléchargement — avec liste des dossiers FTP."
        ),
        FeatureEntry(
            symbol: "folder.badge.gearshape",
            tint: .orange,
            title: "Choisir un dossier FTP",
            detail: "Parcourt et retourne le chemin exact d'un dossier sur votre serveur FTP pour le réutiliser dans « vers »."
        ),
        FeatureEntry(
            symbol: "arrow.down.doc.fill",
            tint: .orange,
            title: "Télécharger depuis FTP",
            detail: "Récupère un fichier distant, le mémorise comme dernier téléchargement dans OUT et le transmet au raccourci."
        ),
        FeatureEntry(
            symbol: "doc.badge.clock.fill",
            tint: .orange,
            title: "Obtenir un fichier OUT",
            detail: "Renvoie le dernier fichier téléchargé, le dernier ajouté dans OUT ou un fichier précis du Coffre."
        ),
        FeatureEntry(
            symbol: "bolt.circle.fill",
            tint: .orange,
            title: "Lister, supprimer, tester IP et enregistrer",
            detail: "Actions disponibles directement dans l'application Raccourcis d'Apple et via Siri (options avancées repliables sous >)."
        )
    ]

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text("Fonctionnalités")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .center)

                HStack {
                    Spacer()
                    Button("Fermer") {
                        AppHaptics.light()
                        dismiss()
                    }
                    .font(.subheadline.weight(.semibold))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background(Color(.secondarySystemGroupedBackground))

            Divider()

            List {
                Section("Dans l'application OUT") {
                    ForEach(Self.mainFeatures) { item in
                        noteRow(item)
                    }
                }

                Section("Dans l'app Raccourcis d'Apple & Siri") {
                    ForEach(Self.shortcutFeatures) { item in
                        noteRow(item)
                    }
                }
            }
            .listStyle(.insetGrouped)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
    }

    private func noteRow(_ item: FeatureEntry) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: item.symbol)
                .font(.title3)
                .foregroundStyle(item.tint)
                .frame(width: 26)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(.subheadline.weight(.semibold))
                Text(item.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3)
    }
}
