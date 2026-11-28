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
@MainActor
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
        case "zip", "tar", "gz", "7z", "rar", "bz2", "xz", "ipa", "apk", "dmg", "nsp", "xci", "pkg":
            return ("archivebox.fill", .orange)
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
}
