import SwiftUI
import UIKit

/// Courbes physiques Apple Designing Fluid Interfaces (iOS 16+ compatible).
enum AppleMotion {
    static let pressSpring = Animation.interactiveSpring(response: 0.20, dampingFraction: 0.80)
    static let fluidSpring = Animation.spring(response: 0.34, dampingFraction: 1.0)
    static let gentleSpring = Animation.spring(response: 0.42, dampingFraction: 1.0)
    static let reducedMotionFallback = Animation.easeInOut(duration: 0.16)

    static func adaptive(_ animation: Animation, reduceMotion: Bool) -> Animation {
        reduceMotion ? reducedMotionFallback : animation
    }
}

/// Générateurs haptiques préchauffés pour un retour tactile immédiat.
enum AppHaptics {
    private static let lightGenerator = UIImpactFeedbackGenerator(style: .light)
    private static let softGenerator = UIImpactFeedbackGenerator(style: .soft)
    private static let mediumGenerator = UIImpactFeedbackGenerator(style: .medium)
    private static let selectionGenerator = UISelectionFeedbackGenerator()
    private static let notificationGenerator = UINotificationFeedbackGenerator()

    static func light() {
        lightGenerator.impactOccurred()
        lightGenerator.prepare()
    }

    static func soft() {
        softGenerator.impactOccurred()
        softGenerator.prepare()
    }

    static func medium() {
        mediumGenerator.impactOccurred()
        mediumGenerator.prepare()
    }

    static func selection() {
        selectionGenerator.selectionChanged()
        selectionGenerator.prepare()
    }

    static func success() {
        notificationGenerator.notificationOccurred(.success)
        notificationGenerator.prepare()
    }

    static func warning() {
        notificationGenerator.notificationOccurred(.warning)
        notificationGenerator.prepare()
    }
}

/// Formateurs mis en cache pour zéro allocation pendant le défilement.
enum OUTFormatters {
    private static let byteFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowedUnits = [.useAll]
        f.isAdaptive = true
        return f
    }()

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()

    static func formatSize(_ bytes: Int64) -> String {
        byteFormatter.string(fromByteCount: max(0, bytes))
    }

    static func formatSpeed(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond > 1 else { return "" }
        let formatted = byteFormatter.string(fromByteCount: Int64(bytesPerSecond))
        return "\(formatted)/s"
    }

    static func formatDate(_ date: Date) -> String {
        dateFormatter.string(from: date)
    }
}

/// Classification visuelle homogène (SF Symbol + couleur) pour fichiers distants et locaux.
enum OUTFileTypeClassifier {
    static func visual(fileExtension: String, isDirectory: Bool) -> (symbol: String, color: Color) {
        if isDirectory {
            return ("folder.fill", .accentColor)
        }
        switch fileExtension.lowercased() {
        case "png", "jpg", "jpeg", "heic", "webp", "gif", "svg", "raw", "bmp", "tiff":
            return ("photo.fill", .blue)
        case "pdf":
            return ("doc.richtext.fill", .red)
        case "mp4", "mov", "m4v", "mkv", "avi", "webm":
            return ("film.fill", .purple)
        case "mp3", "wav", "m4a", "flac", "aac", "ogg":
            return ("music.note", .pink)
        case "3ds", "cci", "cia", "3dsx", "cxi", "app", "nds", "gba", "gbc", "gb", "nes", "sfc", "smc", "n64", "z64", "v64", "vpk", "nro", "nsp", "xci", "rvz", "wbfs", "gcm", "dol", "cso", "chd", "rom":
            return ("gamecontroller.fill", .purple)
        case "iso", "img", "dmg":
            return ("opticaldisc.fill", .cyan)
        case "zip", "tar", "gz", "7z", "rar", "bz2", "xz", "ipa", "apk", "pkg":
            return ("archivebox.fill", .orange)
        case "bin", "dat", "hex", "elf", "sav":
            return ("cpu.fill", .mint)
        case "swift", "py", "js", "ts", "html", "css", "json", "xml", "yml", "yaml", "c", "cpp", "h", "ino", "sh":
            return ("chevron.left.forwardslash.chevron.right", .teal)
        case "txt", "md", "log", "csv", "rtf", "ini", "conf":
            return ("doc.text.fill", .indigo)
        default:
            return ("doc.fill", .secondary)
        }
    }
}

/// Style de bouton tactile réactif dès le contact.
struct TactileScaleButtonStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.96
    var pressedOpacity: Double = 0.88
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect((configuration.isPressed && !reduceMotion) ? pressedScale : 1.0)
            .opacity(configuration.isPressed ? pressedOpacity : 1.0)
            .animation(
                AppleMotion.adaptive(AppleMotion.pressSpring, reduceMotion: reduceMotion),
                value: configuration.isPressed
            )
    }
}

/// Voyant d'état réseau avec halo animé pendant la connexion ou le transfert.
struct LivePulseBeacon: View {
    let color: Color
    let isPulsing: Bool
    var dotSize: CGFloat = 9
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if isPulsing && !reduceMotion {
                PulseHaloRing(color: color, baseSize: dotSize)
            }
            Circle()
                .fill(color.opacity(0.22))
                .frame(width: dotSize * 1.8, height: dotSize * 1.8)
            Circle()
                .fill(color)
                .frame(width: dotSize, height: dotSize)
                .shadow(color: color.opacity(0.45), radius: 3, y: 1)
        }
        .frame(width: dotSize * 2.2, height: dotSize * 2.2)
        .animation(AppleMotion.adaptive(AppleMotion.fluidSpring, reduceMotion: reduceMotion), value: color)
    }
}

private struct PulseHaloRing: View {
    let color: Color
    let baseSize: CGFloat
    @State private var expanded = false

    var body: some View {
        Circle()
            .stroke(color.opacity(expanded ? 0.0 : 0.65), lineWidth: 2)
            .frame(width: baseSize, height: baseSize)
            .scaleEffect(expanded ? 2.4 : 1.0)
            .onAppear {
                expanded = false
                withAnimation(.easeOut(duration: 1.3).repeatForever(autoreverses: false)) {
                    expanded = true
                }
            }
    }
}

/// Carte groupée iOS native avec contraste adaptatif et bordure douce.
struct AppleGroupedCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 18
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorContrast

    func body(content: Content) -> some View {
        let highContrast = (colorContrast == .increased)

        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color(.secondarySystemGroupedBackground))
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        Color.primary.opacity(colorScheme == .dark ? (highContrast ? 0.22 : 0.10) : (highContrast ? 0.16 : 0.055)),
                        lineWidth: highContrast ? 1.2 : 0.75
                    )
            )
            .shadow(
                color: Color.black.opacity(colorScheme == .dark ? 0.22 : 0.04),
                radius: 8,
                y: 2
            )
    }
}

extension View {
    func appleGroupedCard(cornerRadius: CGFloat = 18) -> some View {
        modifier(AppleGroupedCardModifier(cornerRadius: cornerRadius))
    }

    func outGlassFloatingSurface(cornerRadius: CGFloat = 20, tint: Color? = nil) -> some View {
        modifier(OUTGlassFloatingSurfaceModifier(cornerRadius: cornerRadius, tint: tint))
    }
}

/// Surface flottante verre dépoli façon lecteur iOS pour cartes et bannières en bas d'écran.
struct OUTGlassFloatingSurfaceModifier: ViewModifier {
    var cornerRadius: CGFloat = 20
    var tint: Color? = nil
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorContrast

    func body(content: Content) -> some View {
        let highContrast = (colorContrast == .increased)

        content
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(.regularMaterial)
                    if let tint {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(tint.opacity(colorScheme == .dark ? 0.08 : 0.05))
                    }
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(colorScheme == .dark ? (highContrast ? 0.28 : 0.16) : 0.65),
                                Color.primary.opacity(colorScheme == .dark ? (highContrast ? 0.18 : 0.07) : 0.08)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: highContrast ? 1.1 : 0.75
                    )
            )
            .shadow(
                color: Color.black.opacity(colorScheme == .dark ? 0.42 : 0.13),
                radius: 14,
                y: 5
            )
    }
}

/// Direction de navigation entre dossiers pour les transitions animées.
enum OUTNavigationDirection: Equatable {
    case forward
    case backward

    func transition(reduceMotion: Bool) -> AnyTransition {
        guard !reduceMotion else { return .opacity }
        switch self {
        case .forward:
            return .asymmetric(
                insertion: .move(edge: .trailing).combined(with: .opacity),
                removal: .move(edge: .leading).combined(with: .opacity)
            )
        case .backward:
            return .asymmetric(
                insertion: .move(edge: .leading).combined(with: .opacity),
                removal: .move(edge: .trailing).combined(with: .opacity)
            )
        }
    }
}

/// Vignette carrée arrondie homogène (SF Symbol + fond teinté + bordure fine) style Apple Fichiers.
struct OUTFileThumbnail: View {
    let fileExtension: String
    let isDirectory: Bool
    var size: CGFloat = 40
    var cornerRadius: CGFloat = 10

    var body: some View {
        let visual = OUTFileTypeClassifier.visual(fileExtension: fileExtension, isDirectory: isDirectory)
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(visual.color.opacity(0.14))
                .frame(width: size, height: size)
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(visual.color.opacity(0.24), lineWidth: 0.75)
                .frame(width: size, height: size)
            Image(systemName: visual.symbol)
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(visual.color)
        }
    }
}

/// Segment générique pour le fil d'Ariane interactif.
struct OUTBreadcrumbItem: Identifiable, Equatable {
    let id: String
    let title: String
    let isRoot: Bool
}

/// Fil d'Ariane horizontal compact avec défilement automatique vers le dossier actif.
struct OUTBreadcrumbBar: View {
    let items: [OUTBreadcrumbItem]
    let onSelect: (OUTBreadcrumbItem) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                        let isLast = (idx == items.count - 1)
                        if idx > 0 {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.tertiary)
                        }
                        Button {
                            guard !isLast else { return }
                            AppHaptics.selection()
                            onSelect(item)
                        } label: {
                            HStack(spacing: 4) {
                                if item.isRoot {
                                    Image(systemName: "externaldrive.fill")
                                        .font(.system(size: 10, weight: .semibold))
                                }
                                Text(item.title)
                                    .lineLimit(1)
                            }
                            .font(.caption.weight(isLast ? .semibold : .medium))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(
                                Capsule()
                                    .fill(isLast ? Color.accentColor.opacity(0.18) : Color(.tertiarySystemFill))
                            )
                            .foregroundStyle(isLast ? Color.accentColor : .secondary)
                        }
                        .buttonStyle(.plain)
                        .id(item.id)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 5)
            }
            .background(.ultraThinMaterial)
            .background(Color(.systemGroupedBackground).opacity(0.65))
            .overlay(alignment: .bottom) {
                Divider().opacity(0.35)
            }
            .onAppear {
                scrollToLast(proxy: proxy, animated: false)
            }
            .onChange(of: items.last?.id) { _ in
                scrollToLast(proxy: proxy, animated: true)
            }
        }
    }

    private func scrollToLast(proxy: ScrollViewProxy, animated: Bool) {
        guard let lastID = items.last?.id else { return }
        DispatchQueue.main.async {
            if animated {
                withAnimation(AppleMotion.adaptive(AppleMotion.fluidSpring, reduceMotion: reduceMotion)) {
                    proxy.scrollTo(lastID, anchor: .trailing)
                }
            } else {
                proxy.scrollTo(lastID, anchor: .trailing)
            }
        }
    }
}

/// Vue état vide Apple sobre avec badge icône et action optionnelle.
struct OUTEmptyStateView: View {
    let symbol: String
    var symbolColor: Color = .secondary
    let title: String
    let subtitle: String?
    var actionTitle: String? = nil
    var actionSymbol: String? = nil
    var onAction: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(symbolColor.opacity(0.12))
                    .frame(width: 60, height: 60)
                Circle()
                    .strokeBorder(symbolColor.opacity(0.20), lineWidth: 0.75)
                    .frame(width: 60, height: 60)
                Image(systemName: symbol)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(symbolColor)
            }

            VStack(spacing: 4) {
                Text(title)
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }

            if let actionTitle, let onAction {
                Button {
                    AppHaptics.selection()
                    onAction()
                } label: {
                    HStack(spacing: 6) {
                        if let actionSymbol {
                            Image(systemName: actionSymbol)
                        }
                        Text(actionTitle)
                    }
                    .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
        .padding(.horizontal, 16)
    }
}

/// Bouton d'action affiché dans une bannière `OUTNoticeToast`.
struct OUTNoticeAction: Identifiable {
    let id = UUID()
    let title: String
    let action: () -> Void
}

/// Bannière flottante de confirmation avec surface verre dépoli et actions intégrées.
struct OUTNoticeToast: View {
    let message: String
    var actions: [OUTNoticeAction] = []
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.teal)
            Text(message)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            ForEach(actions) { act in
                Button(act.title) {
                    AppHaptics.selection()
                    act.action()
                }
                .font(.caption2.weight(.bold))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color.teal.opacity(0.18))
                .foregroundStyle(.teal)
                .clipShape(Capsule())
                .buttonStyle(.plain)
            }
            Button(action: {
                AppHaptics.light()
                onDismiss()
            }) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .background(Color(.tertiarySystemFill))
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Fermer la notification")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .outGlassFloatingSurface(cornerRadius: 16, tint: .teal)
    }
}

/// Barre de recherche intégrée à la liste avec marges respirantes et sélecteur de portée optionnel.
struct OUTInlineSearchBar<ScopeContent: View>: View {
    @Binding var text: String
    let prompt: String
    @FocusState.Binding var isFocused: Bool
    @ViewBuilder var scopeContent: () -> ScopeContent

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        text: Binding<String>,
        prompt: String,
        isFocused: FocusState<Bool>.Binding,
        @ViewBuilder scopeContent: @escaping () -> ScopeContent
    ) {
        self._text = text
        self.prompt = prompt
        self._isFocused = isFocused
        self.scopeContent = scopeContent
    }

    var body: some View {
        let isActive = isFocused || !text.isEmpty
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(isActive ? Color.accentColor : .secondary)

                    TextField(prompt, text: $text)
                        .font(.subheadline)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                        .focused($isFocused)
                        .onSubmit {
                            isFocused = false
                        }

                    if !text.isEmpty {
                        Button {
                            AppHaptics.selection()
                            text = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 15))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Effacer la recherche")
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(Color(.secondarySystemGroupedBackground))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .strokeBorder(
                            isFocused
                                ? Color.accentColor.opacity(0.55)
                                : Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.06),
                            lineWidth: isFocused ? 1.1 : 0.75
                        )
                )

                if isActive {
                    Button("Annuler") {
                        AppHaptics.light()
                        text = ""
                        isFocused = false
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.accentColor)
                    .buttonStyle(.plain)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }

            if isActive {
                scopeContent()
            }
        }
        .animation(AppleMotion.adaptive(AppleMotion.pressSpring, reduceMotion: reduceMotion), value: isActive)
    }
}

extension OUTInlineSearchBar where ScopeContent == EmptyView {
    init(
        text: Binding<String>,
        prompt: String,
        isFocused: FocusState<Bool>.Binding
    ) {
        self.init(text: text, prompt: prompt, isFocused: isFocused) {
            EmptyView()
        }
    }
}
