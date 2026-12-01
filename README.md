# OUT — Documentation & Handoff Agent

Application iOS / iPadOS (**iOS 16.0+**, **SwiftUI**, **Swift 5.0**, architecture modulaire **MVVM**) dédiée au transfert, à la récupération et à la gestion de fichiers, conçue pour recevoir de nouveaux outils modulaires au fil du temps.

---

## 1. État actuel du projet

L'application compile en `.ipa` non signé sur GitHub Actions (`macos-latest`) et génère l'artefact `OUT-unsigned-ipa` ainsi que la Release `latest`.

### Fonctionnalités opérationnelles
- **Client FTP (`OUT_App/Tools/FTP/`)** :
  - Connexion TCP directe (`Network.framework`) par IP / hôte, port (`21` par défaut, raccourcis `21` / `1337`), identifiant, mot de passe (avec bouton afficher/masquer) et favoris sauvegardés dans `UserDefaults`.
  - Options avancées repliables : dossier initial, nom du favori, forçage IP hôte en mode passif (`NAT`) + repli automatique sur l'IP de contrôle si l'IP `PASV` échoue.
  - Handshake allégé (`USER` -> `PASS` -> `TYPE I` -> `CWD`, sans `PWD` superflu), reconnexion automatique transparente si le serveur ferme la session après inactivité, course parallèle Happy Eyeballs sur le canal passif `PASV` (`180 ms` de déclenchement du repli hôte de contrôle avec mémorisation par session + mémorisation `EPSV`) et fast-fail `0,35 s` sur ports refusés.
  - Navigation dossiers (`CWD`, `Retour`, fil d'Ariane horizontal), tri (`Nom`, `Taille`, `Date`), barre de recherche `.searchable` avec portée **Dossier actuel** / **Sous-dossiers** (recherche récursive BFS bornée).
  - Transferts optimisés en streaming :
    - Envoi (`STOR`) par pipeline `FTPUploadPipeline` (`512 Ko` par bloc, jusqu'à 4 blocs en vol, `contentContext: .finalMessage`, attente du code `226` avant fermeture socket).
    - Récupération (`RETR`) par `FTPDownloadPipeline` (lectures réseau `512 Ko`, tampon disque `512 Ko`, file d'I/O dédiée).
    - Sélection multiple depuis Fichiers iPhone ou Photothèque (jusqu'à 20 médias via `PickedMediaFile` sur disque sans charger la vidéo en RAM), annulation immédiate (`FTPTransferCancellationToken`), barre de progression isolée (`FTPTransferState`) avec vitesse (`Mo/s` / `Ko/s`) et ETA.
  - Fin de flux `NWConnection` sécurisée : `isComplete` (y compris accompagné d'un dernier bloc de données) et l'erreur `96` (`NWError.posix(.ENODATA)` / domaine `Network.NWError` ou `NSPOSIXErrorDomain`) sont traités proprement comme une fin de transfert normale (dans `NetworkDiagnostics.isStreamEOFError`, `receiveChunk` et `FTPDownloadPipeline`), sans relancer de lecture après EOF.
  - Journal protocole (`CMD` avec `PASS` masqué, `RSP`, `INFO`, `ERR`) accessible depuis la barre d'outils et directement depuis les alertes d'erreur.
- **Permissions Réseau local / Wi-Fi (`OUT_App/Core/NetworkDiagnostics.swift`)** :
  - Déclaration `NSLocalNetworkUsageDescription` et `NSBonjourServices: [_ftp._tcp]` dans `project.yml`.
  - `LocalNetworkManager` utilise `NWPathMonitor` et déclenche `NWBrowser` (`_ftp._tcp`) dès l'ouverture pour provoquer la boîte de dialogue iOS *Réseau local* et activer l'interrupteur **Réglages > OUT > Réseau local**.
  - Détection explicite de `NWPath.UnsatisfiedReason.localNetworkDenied` et `-65570` (`PolicyDenied`) avec bouton direct **Ouvrir Réglages** (`UIApplication.openSettingsURLString`).
- **Coffre Local (`OUT_App/Tools/LocalFiles/`)** :
  - Stockage dans `Documents/` exposé à l'app **Fichiers** d'Apple (`UIFileSharingEnabled: true`, `LSSupportsOpeningDocumentsInPlace: true`).
  - Import multiple Fichiers/Photos, sous-dossiers, recherche, tri, aperçu natif **QuickLook**, partage (`ShareLink`) et envoi direct vers le serveur FTP connecté.
- **Testeur IP & Port (`OUT_App/Tools/NetworkProbe/`)** :
  - Affiche l'IP Wi-Fi courante (`en0` via `getifaddrs`), détecte un VPN actif (`utun`/`ipsec`/`ppp`) et teste la joignabilité TCP d'une paire `IP:Port` avec latence en `ms`.
- **Widgets d'activité personnalisables & Live Activities (`OUT_Shared/`, `OUT_LiveActivity/`, `OUT_App/Views/Widgets/`)** :
  - `OUTWidgetCenterStore` centralise les préférences utilisateur (`OUTWidgetCustomization`), le journal des activités (`OUTActivityEventItem`) et l'instantané partagé (`OUTWidgetSnapshot`).
  - Tableau de bord in-app (`OUTActivityWidgetsSection` dans `OutilsHomeView`) avec 4 widgets personnalisables et réordonnables : **Transfert en direct**, **Activités récentes**, **Réseau et serveur FTP**, **Coffre local OUT**.
  - Studio de personnalisation (`OUTWidgetCustomizerView`) : 6 thèmes d'accentuation (`Océan`, `Émeraude`, `Indigo`, `Ambre`, `Corail`, `Ardoise`), 3 styles de surface (`Verre`, `Teinté`, `Contrasté`), 3 densités (`Compact`, `Standard`, `Détaillé`), nombre d'activités, activation/réorganisation et visibilité des métriques (`débit`, `ETA`, `serveur`, `file`).
  - Les préférences sont propagées directement via `FTPTransferActivityAttributes.ContentState` à la Live Activity Dynamic Island / écran verrouillé (`OUTTransferLiveActivity`), ainsi qu'aux widgets WidgetKit (`OUTHomeActivityWidget` pour `.systemSmall`, `.systemMedium`, `.accessoryRectangular`, `.accessoryCircular`) avec liens profonds `out://ftp`, `out://files`, `out://calendar` et `out://tools`.
- **Calendrier & Services (`OUT_App/Tools/Calendar/`)** :
  - Gestion de services externes par flux iCalendar (`https://`, `webcal://`, import de fichier `.ics` local) avec modèles préconfigurés (**Pronote**, **Mon Bureau Numérique**, **ÉcoleDirecte / ENT**, **Université ADE/Celcat**, **Autre / iCal**) et parseur RFC 5545 complet (`ICSParser`).
  - Connexion native au calendrier du téléphone via `EventKit` (`PhoneCalendarService`, permissions `NSCalendarsUsageDescription` et `NSCalendarsFullAccessUsageDescription`) : lecture filtrée des calendriers Apple/iCloud/Gmail, ajout d'événements, et synchronisation bidirectionnelle sans doublon des emplois du temps externes vers l'app Calendrier d'Apple (`OUT - <Service>`).
  - Intelligence emploi du temps (`CalendarIntelligenceEngine`) : fusion/déduplication automatique des doublons inter-sources (Pronote, MBN, Calendrier iPhone), détection des conflits horaires, détection automatique des absences professeurs / cours annulés / changements de salle (`CalendarStatusClassifier`), vérification interactive de plages horaires (`CalendarTimeRangeCheckerSheet`), et actions Raccourcis iOS `AppIntents` (`CheckHasClassIntent` booléen Oui/Non, `AnalyzeScheduleIntent` avec entité structurée, `CheckAbsentTeachersIntent`) dans `OUTShortcuts.swift`.
  - Connexion mobile par QR code Pronote (`PronoteQRClient`, `QRCodeScannerSheet`) avec chiffrement AES/jeton stocké dans le Trousseau iOS.
  - Affichage par défaut en **tableau hebdomadaire optimisé** (`CalendarWeekTableView`, `CalendarWeekTableLayout`) avec colonne horaire figée, plage dynamique, gestion des chevauchements, mode `5j`/`7j` et bascule vers les vues `Par jour` / `À venir`.
  - Intégration directe avec `OUTWidgetCenterStore` pour afficher les prochains cours et événements dans le widget personnalisable **Agenda et cours** (`OUTActivityWidgetKind.calendarUpcoming`).
- **Cantine IA (`OUT_App/Tools/Cantine/`)** :
  - Configuration d'API IA personnalisée (`CantineAIProvider` : Google Gemini avec recherche Google Search / PDF multimodal, OpenAI, Groq, Mistral AI ou API compatible OpenAI/Ollama), clé API chiffrée dans le Trousseau iOS (`CantineKeychainStore`).
  - Suggestions automatiques de lycées et collèges via l'annuaire officiel `data.education.gouv.fr` (`SchoolDirectoryService`), recherche web/MBN/PDF automatisée (`CantineDocumentScraper` + `PDFKit` texte & vision pour PDF scannés, import PDF ou photo locale).
  - Adaptation intelligente demandant le **dernier repas mangé** (`LastMealQuestionSheet`) pour retrouver la bonne semaine / le bon PDF et afficher les menus calibrés par date (`CantineToolView`), présentés par défaut dans un **tableau hebdomadaire optimisé** (`CantineMenuTableView`, `CantineMenuTableLayout`) avec catégories épinglées, masquage des lignes vides et fiche détaillée partageable (`CantineDayDetailSheet`).

---

## 2. Arborescence des fichiers

- `project.yml` : configuration XcodeGen (`OUT` iOS `16.0` + extension `OUTLiveActivity` iOS `16.2`, `SWIFT_VERSION: 5.0`, `TARGETED_DEVICE_FAMILY: "1,2"`, frameworks `Network`, `QuickLook`, `PhotosUI`, `UniformTypeIdentifiers`, `AppIntents`, `ActivityKit`, `WidgetKit`, `EventKit`, `PDFKit`).
- `.github/workflows/build-ipa.yml` : workflow CI macOS (`xcodegen generate`, `xcodebuild` Release sans signature, empaquetage `OUT-unsigned.ipa`, publication Release `latest`).
- `OUT_Shared/` : code partagé entre l'app et l'extension (`FTPTransferActivityAttributes.swift`, `OUTWidgetSharedModels.swift`).
- `OUT_LiveActivity/` : extension WidgetKit (`OUTTransferLiveActivity.swift`, `OUTHomeActivityWidget.swift`).
- `OUT_App/App/OUTApp.swift` : point d'entrée `@main` créant `LocalNetworkManager`, `OUTWidgetCenterStore`, `FTPViewModel` et `LocalFilesViewModel`.
- `OUT_App/Core/DesignSystem.swift` : courbes `AppleMotion`, haptiques `AppHaptics`, formateurs en cache `OUTFormatters`, classification `OUTFileTypeClassifier`, `LivePulseBeacon`.
- `OUT_App/Core/OUTWidgetCenterStore.swift` : stockage des préférences widgets, journal d'activité et synchronisation `WidgetCenter`.
- `OUT_App/Core/NetworkDiagnostics.swift` : `LocalNetworkManager`, `NetworkDiagnostics` (IP Wi-Fi, détection VPN, sonde TCP, détection `localNetworkDenied`, décodage `NWError`).
- `OUT_App/Core/MediaTransfer.swift` : `PickedMediaFile` (`Transferable` / `FileRepresentation` sur disque pour médias `PhotosPicker`).
- `OUT_App/Tools/Registry/ToolRegistry.swift` : `OUTTab`, `OUTToolID`, `OUTToolDescriptor`, `ToolRegistry.allTools`.
- `OUT_App/Views/MainTabView.swift` : `TabView` à 3 onglets (`Outils`, `FTP`, `Fichiers`), mémorisation de l'onglet via `@AppStorage` et gestion `.onOpenURL` (`out://`).
- `OUT_App/Views/OutilsHomeView.swift` : tableau de bord avec widgets d'activité personnalisables, état réseau/écran verrouillé et outils.
- `OUT_App/Views/Widgets/` : `OUTActivityWidgetsSection.swift`, `OUTWidgetCustomizerView.swift`.
- `OUT_App/Tools/FTP/` : `FTPModels.swift`, `FTPListingParser.swift`, `FTPClient.swift`, `FTPLiveActivityManager.swift`, `FTPViewModel.swift`, `FTPView.swift`.
- `OUT_App/Tools/LocalFiles/` : `LocalFilesService.swift`, `LocalFilesViewModel.swift`, `LocalFilesView.swift`, `QuickLookPreview.swift`.
- `OUT_App/Tools/Calendar/` : `CalendarModels.swift`, `CalendarIntelligenceEngine.swift`, `ICSParser.swift`, `PhoneCalendarService.swift`, `PronoteQRClient.swift`, `QRCodeScannerSheet.swift`, `CalendarWeekTableView.swift`, `CalendarViewModel.swift`, `CalendarServicesSheet.swift`, `CalendarEventEditorSheet.swift`, `CalendarToolView.swift`.
- `OUT_App/Tools/Cantine/` : `CantineModels.swift`, `SchoolDirectoryService.swift`, `CantineDocumentScraper.swift`, `CantineAIService.swift`, `CantineMenuTableView.swift`, `CantineViewModel.swift`, `CantineSettingsAndPickerSheets.swift`, `CantineToolView.swift`.
- `OUT_App/Tools/NetworkProbe/` : `NetworkProbeViewModel.swift`, `NetworkProbeView.swift`.
- `OUT_App/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png` : icône opaque `1024x1024` RGB.

---

## 3. Règles strictes de conception, code et design (OBLIGATOIRE)

### Règles rédactionnelles et visuelles
1. **Zéro emoji nulle part** : aucun emoji Unicode dans l'interface SwiftUI, les chaînes de caractères, les commentaires, les fichiers Markdown ou les réponses utilisateur.
2. **Langue française** : toute l'interface utilisateur, les erreurs et les réponses sont en français clair et concis.
3. **Design Apple natif (Apple HIG & Designing Fluid Interfaces)** :
   - Privilégier les composants iOS natifs sobres (`NavigationStack`, `List` `.insetGrouped`, `Form`, `.searchable`, `.searchScopes`, `.swipeActions`, `QuickLook`, `ShareLink`).
   - Zéro texte explicatif ou promotionnel superflu dans l'interface (pas de blocs de "roadmap" visibles dans l'app).
   - Icônes SF Symbols propres et cohérentes via `OUTFileTypeClassifier.visual(fileExtension:isDirectory:)` dans des vignettes carrées arrondies (`cornerRadius: 9` ou `11`), avec bon contraste en mode clair et sombre.
   - Courbes physiques `AppleMotion` : amortissement critique `1.0` par défaut (`fluidSpring` / `gentleSpring`), léger rebond `0.80` uniquement au relâchement tactile (`pressSpring`), avec respect strict de `@Environment(\.accessibilityReduceMotion)`.
   - Retour haptique léger/sélection/succès via `AppHaptics`.
   - Dans un `Form` ou une `List`, toujours appliquer `.buttonStyle(.borderless)` ou `.buttonStyle(.plain)` sur les boutons placés dans un `HStack` de ligne pour éviter que toute la ligne capture le toucher.

### Contraintes techniques iOS 16.0+ et Swift Concurrency
1. **Déploiement strict iOS 16.0+** :
   - Ne **jamais** utiliser d'API iOS 17+ (`@Observable`, `.snappy`, `.bouncy`, `.smooth`, `.symbolEffect`, `.fontDesign`, `ContentUnavailableView`, `.sensoryFeedback`).
   - Toujours utiliser `.onChange(of:) { newValue in ... }` à **1 seul paramètre** (jamais la signature à 2 paramètres ni `initial:`).
2. **IPA non signé (Sideloadly / AltStore / SideStore)** :
   - Ne jamais ajouter d'entitlement nécessitant un compte Apple Developer payant (ex. multicast broadcast ou `Access WiFi Information`).
3. **Concurrence Swift / Xcode 16** :
   - Ne jamais capturer de variable `var` mutable dans une closure `@Sendable` (`DispatchWorkItem`, `NWConnection.stateUpdateHandler`, `NWConnection.receive`, `NWBrowser` handlers, `Task`). Utiliser des boîtes `@unchecked Sendable` protégées par `NSLock` (`OneShotContinuation`, `TCPConnectStateBox`) ou des copies `let` immuables avant d'entrer dans la closure.
   - Ne jamais lire directement une propriété d'un `actor` (comme `self.networkQueue` ou `self.onLog`) depuis l'intérieur d'une closure `@Sendable` : extraire d'abord `let queue = self.networkQueue` en variable locale avant la closure.
   - Éviter d'accéder à des propriétés `@MainActor` dans un `deinit` d'une classe `@MainActor`.
   - Toujours conserver une référence forte sur un pipeline asynchrone pendant son exécution sur GCD (ne pas utiliser `[weak self]` dans `start()` si aucun appelant ne retient l'objet).

### Règle d'architecture modulaire pour ajouter de nouveaux outils
- Ne pas ajouter d'onglets supplémentaires dans `MainTabView` (garder 3 onglets : `Outils`, `FTP`, `Fichiers`).
- Pour tout nouvel outil :
  1. Créer un module dédié sous `OUT_App/Tools/<NomOutil>/`.
  2. Ajouter son identifiant dans `OUTToolID` et sa fiche dans `ToolRegistry.allTools` (`OUT_App/Tools/Registry/ToolRegistry.swift`).
  3. L'ouvrir via `NavigationLink` depuis `OutilsHomeView` (ou partager un service injecté depuis `OUTApp.swift` si nécessaire).
- Outils futurs envisageables : serveur Wi-Fi HTTP/WebDAV embarqué sur l'iPhone, SFTP/SSH, client SMB, extraction/compression ZIP, partage QR/AirDrop réseau local.

---

## 4. Git, SSH et Compilation GitHub Actions

- **Dépôt distant** : `git@github.com:vms9zfj4c7-alt/OUT.git` (branche `main`).
- **Configuration SSH locale** : ce dépôt utilise une Deploy Key dédiée configurée dans `.git/config` :
  - `core.sshcommand = ssh -4 -i ~/.ssh/id_ed25519_out -o IdentitiesOnly=yes`
  - **Attention** : ne jamais modifier `~/.ssh/id_ed25519` (utilisée séparément par le projet `ArduinoBLEController`) et ne pas utiliser `gh` (non installé).
- **Vérification avant `git push`** :
  - Vérifier l'absence totale d'emojis et d'APIs iOS 17+ sur tous les fichiers `.swift`, `project.yml` et `README.md`.
  - Si un nouveau dossier ou fichier est ajouté, `xcodegen generate` sur CI inclut automatiquement `OUT_App/**`. Vérifier tout nouveau framework système dans `project.yml` (`dependencies:`).
- **Suivi du build CI sans saturer le quota GitHub REST API (60 req/h)** :
  - Après `git push origin main`, attendre environ 85 secondes puis vérifier l'avancement via SSH avec `git ls-remote --tags origin "refs/tags/latest*"` jusqu'à ce que le tag `latest` pointe sur le nouveau SHA.
  - Effectuer au maximum un appel IPv4 vers `api.github.com` pour relever l'ID/statut du run si besoin, puis télécharger l'IPA depuis `https://github.com/vms9zfj4c7-alt/OUT/releases/download/latest/OUT-unsigned.ipa` vers `../OUT-unsigned.ipa` et régénérer l'archive `../OUT_iOS_Project.zip` (en excluant `.git`, `build`, `DerivedData`, `.DS_Store`).
