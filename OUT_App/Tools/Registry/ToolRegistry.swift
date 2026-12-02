import SwiftUI

/// Onglets principaux de l'application OUT.
enum OUTTab: Int, CaseIterable, Hashable {
    case tools = 0
    case ftp = 1
    case files = 2
}

/// Identifiants des modules outils enregistrés dans OUT.
enum OUTToolID: String, CaseIterable, Identifiable {
    case ftpClient
    case localFiles
    case calendar
    case cantine
    case torrentCatalog
    case salonShare
    case networkProbe

    var id: String { rawValue }
}

/// Descripteur modulaire permettant d'ajouter de nouveaux outils dans OUT.
struct OUTToolDescriptor: Identifiable, Equatable {
    let id: OUTToolID
    let symbolName: String
    let title: String
    let subtitle: String
    let accentColor: Color
    let targetTab: OUTTab?
}

/// Registre central des outils actifs dans OUT.
enum ToolRegistry {
    static let allTools: [OUTToolDescriptor] = [
        OUTToolDescriptor(
            id: .ftpClient,
            symbolName: "arrow.up.arrow.down.circle.fill",
            title: "Client FTP",
            subtitle: "Connexion IP/Port, explorateur distant, recherche, envoi et récupération",
            accentColor: .blue,
            targetTab: .ftp
        ),
        OUTToolDescriptor(
            id: .localFiles,
            symbolName: "folder.fill",
            title: "Fichiers iPhone",
            subtitle: "Fichiers récupérés, import Photos/Fichiers, aperçu QuickLook et partage",
            accentColor: .teal,
            targetTab: .files
        ),
        OUTToolDescriptor(
            id: .calendar,
            symbolName: "calendar",
            title: "Calendrier & Services",
            subtitle: "Pronote, Mon Bureau Numérique, flux iCal (.ics) et Calendrier iPhone",
            accentColor: .red,
            targetTab: nil
        ),
        OUTToolDescriptor(
            id: .cantine,
            symbolName: "fork.knife",
            title: "Cantine IA",
            subtitle: "Recherche lycée, menus PDF/ENT par IA, calibration au dernier repas",
            accentColor: .orange,
            targetTab: nil
        ),
        OUTToolDescriptor(
            id: .torrentCatalog,
            symbolName: "film.stack.fill",
            title: "Torrent & Médias",
            subtitle: "Magnet, .torrent, catalogue Apple, fusion des versions & débrideur",
            accentColor: .purple,
            targetTab: nil
        ),
        OUTToolDescriptor(
            id: .salonShare,
            symbolName: "rectangle.connected.to.line.below",
            title: "Salon de partage",
            subtitle: "Connexion au site web par code, validation hôte, fichiers, code & cache",
            accentColor: .mint,
            targetTab: nil
        ),
        OUTToolDescriptor(
            id: .networkProbe,
            symbolName: "antenna.radiowaves.left.and.right",
            title: "Testeur IP & Port",
            subtitle: "Vérifier l'IP Wi-Fi de l'iPhone et tester si un port serveur répond",
            accentColor: .indigo,
            targetTab: nil
        )
    ]
}
