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

    var id: String { rawValue }
}

/// Descripteur modulaire permettant d'ajouter de nouveaux outils dans OUT sans modifier l'ossature.
struct OUTToolDescriptor: Identifiable, Equatable {
    let id: OUTToolID
    let badgeCode: String
    let title: String
    let subtitle: String
    let category: String
    let accentColor: Color
    let targetTab: OUTTab
}

/// Registre central des outils disponibles dans OUT.
enum ToolRegistry {
    static let allTools: [OUTToolDescriptor] = [
        OUTToolDescriptor(
            id: .ftpClient,
            badgeCode: "FTP",
            title: "Client FTP",
            subtitle: "Connexion IP/Port, navigation, recherche distante, envoi et récupération de fichiers.",
            category: "Transfert réseau",
            accentColor: .blue,
            targetTab: .ftp
        ),
        OUTToolDescriptor(
            id: .localFiles,
            badgeCode: "FIC",
            title: "Coffre Local",
            subtitle: "Fichiers récupérés, import iPhone/Photos, aperçu natif QuickLook et partage.",
            category: "Gestion locale",
            accentColor: .teal,
            targetTab: .files
        )
    ]
}
