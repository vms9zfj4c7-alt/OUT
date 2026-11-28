import SwiftUI
import UIKit

/// Note récapitulative des fonctionnalités disponibles dans OUT (iOS 16+) avec barre tactile interactive de fermeture.
struct OUTFeatureNotesView: View {
    @State private var isPressingBar: Bool = false
    @State private var isHoldingBar: Bool = false
    @State private var holdTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
        .presentationDragIndicator(.hidden)
        .safeAreaInset(edge: .top, spacing: 0) {
            interactiveHeader
        }
        .onDisappear {
            holdTask?.cancel()
            holdTask = nil
            isPressingBar = false
            isHoldingBar = false
        }
    }

    private var interactiveHeader: some View {
        let pressAnim: Animation = reduceMotion
            ? .easeInOut(duration: 0.14)
            : .spring(response: 0.26, dampingFraction: 0.72)

        return VStack(spacing: 6) {
            grabberPillZone(animation: pressAnim)

            Text("Fonctionnalités")
                .font(.headline.weight(.semibold))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .center)
        }
        .padding(.top, 10)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .background(.ultraThinMaterial)
        .overlay(alignment: .bottom) {
            Divider().opacity(0.32)
        }
        .overlay {
            OUTGrabberPressDetector { pressing in
                handlePressChanged(pressing, animation: pressAnim)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Fonctionnalités. Glisser vers le bas pour fermer.")
    }

    private func grabberPillZone(animation: Animation) -> some View {
        let pillWidth: CGFloat = isHoldingBar ? 174 : (isPressingBar ? 74 : 46)
        let pillHeight: CGFloat = isHoldingBar ? 24 : (isPressingBar ? 7 : 5)

        return VStack(spacing: 2) {
            ZStack {
                Capsule()
                    .fill(
                        isHoldingBar
                            ? Color.accentColor.opacity(0.18)
                            : (isPressingBar ? Color.accentColor.opacity(0.92) : Color.primary.opacity(0.28))
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                isHoldingBar
                                    ? Color.accentColor.opacity(0.45)
                                    : Color.white.opacity(isPressingBar ? 0.28 : 0.14),
                                lineWidth: isHoldingBar ? 0.9 : 0.6
                            )
                    )
                    .shadow(
                        color: Color.accentColor.opacity(isHoldingBar ? 0.30 : (isPressingBar ? 0.24 : 0.0)),
                        radius: isHoldingBar ? 8 : 5,
                        y: 1
                    )
                    .frame(width: pillWidth, height: pillHeight)

                if isHoldingBar {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .bold))
                        Text("Glisser pour fermer")
                            .font(.system(size: 11, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(Color.accentColor)
                    .transition(.opacity.combined(with: .scale(scale: 0.86)))
                }
            }
            .offset(y: isHoldingBar ? 1.5 : (isPressingBar ? 1.0 : 0))

            if !isHoldingBar {
                Image(systemName: "chevron.compact.down")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(isPressingBar ? Color.accentColor : Color.secondary.opacity(0.55))
                    .offset(y: isPressingBar ? 1.5 : 0)
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
            }
        }
        .frame(height: 30, alignment: .center)
        .animation(animation, value: isPressingBar)
        .animation(animation, value: isHoldingBar)
    }

    private func handlePressChanged(_ pressing: Bool, animation: Animation) {
        if pressing {
            guard !isPressingBar else { return }
            AppHaptics.soft()
            withAnimation(animation) {
                isPressingBar = true
            }
            holdTask?.cancel()
            holdTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 180_000_000)
                guard !Task.isCancelled, isPressingBar else { return }
                AppHaptics.selection()
                withAnimation(animation) {
                    isHoldingBar = true
                }
            }
        } else {
            holdTask?.cancel()
            holdTask = nil
            guard isPressingBar || isHoldingBar else { return }
            withAnimation(animation) {
                isPressingBar = false
                isHoldingBar = false
            }
        }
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

/// Détecteur tactile simultané UIKit qui n'interfère pas avec le geste natif de fermeture de la feuille.
private struct OUTGrabberPressDetector: UIViewRepresentable {
    let onPressChanged: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPressChanged: onPressChanged)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = true

        let press = UILongPressGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handlePress(_:))
        )
        press.minimumPressDuration = 0
        press.allowableMovement = .greatestFiniteMagnitude
        press.cancelsTouchesInView = false
        press.delaysTouchesBegan = false
        press.delaysTouchesEnded = false
        press.delegate = context.coordinator
        view.addGestureRecognizer(press)

        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.onPressChanged = onPressChanged
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onPressChanged: (Bool) -> Void

        init(onPressChanged: @escaping (Bool) -> Void) {
            self.onPressChanged = onPressChanged
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }

        @objc func handlePress(_ recognizer: UILongPressGestureRecognizer) {
            switch recognizer.state {
            case .began:
                onPressChanged(true)
            case .ended, .cancelled, .failed:
                onPressChanged(false)
            default:
                break
            }
        }
    }
}
