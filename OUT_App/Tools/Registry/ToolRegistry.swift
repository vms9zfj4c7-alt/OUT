import SwiftUI

/// Onglets principaux de l'application OUT.
enum OUTTab: Int, CaseIterable, Hashable {
    case tools = 0
    case ftp = 1
    case files = 2
    case calendar = 3
    case media = 4
}

/// Catégories logiques des modules affichés dans l'écran Accueil.
enum OUTToolCategory: String, CaseIterable, Identifiable {
    case daily = "Scolaire & Quotidien"
    case sharing = "Partage & Médias"
    case network = "Fichiers & Réseau"

    var id: String { rawValue }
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
    let category: OUTToolCategory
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
            id: .calendar,
            category: .daily,
            symbolName: "calendar",
            title: "Calendrier",
            subtitle: "Pronote, Mon Bureau Numérique et iPhone",
            accentColor: .red,
            targetTab: .calendar
        ),
        OUTToolDescriptor(
            id: .cantine,
            category: .daily,
            symbolName: "fork.knife",
            title: "Cantine",
            subtitle: "Menus de la semaine et analyse IA",
            accentColor: .orange,
            targetTab: nil
        ),
        OUTToolDescriptor(
            id: .torrentCatalog,
            category: .sharing,
            symbolName: "play.rectangle.on.rectangle.fill",
            title: "Médias & Streaming",
            subtitle: "Catalogue, streaming et téléchargements",
            accentColor: .purple,
            targetTab: .media
        ),
        OUTToolDescriptor(
            id: .salonShare,
            category: .sharing,
            symbolName: "rectangle.connected.to.line.below",
            title: "Salon de partage",
            subtitle: "Partage instantané iPhone et web par code",
            accentColor: .mint,
            targetTab: nil
        ),
        OUTToolDescriptor(
            id: .ftpClient,
            category: .network,
            symbolName: "arrow.up.arrow.down.circle.fill",
            title: "Client FTP",
            subtitle: "Serveurs distants, envoi et récupération",
            accentColor: .blue,
            targetTab: .ftp
        ),
        OUTToolDescriptor(
            id: .localFiles,
            category: .network,
            symbolName: "folder.fill",
            title: "Fichiers locaux",
            subtitle: "Coffre iPhone, aperçu et partage",
            accentColor: .teal,
            targetTab: .files
        ),
        OUTToolDescriptor(
            id: .networkProbe,
            category: .network,
            symbolName: "antenna.radiowaves.left.and.right",
            title: "Testeur réseau",
            subtitle: "Vérifier IP Wi-Fi et port serveur",
            accentColor: .indigo,
            targetTab: nil
        )
    ]

    static func tools(in category: OUTToolCategory) -> [OUTToolDescriptor] {
        allTools.filter { $0.category == category }
    }
}
