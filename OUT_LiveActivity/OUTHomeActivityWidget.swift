import SwiftUI
import WidgetKit

/// Entrée temporelle partagée pour les widgets écran d'accueil et écran verrouillé OUT.
struct OUTHomeActivityEntry: TimelineEntry {
    let date: Date
    let customization: OUTWidgetCustomization
    let snapshot: OUTWidgetSnapshot
}

/// Fournisseur de timeline lisant les préférences et le dernier instantané partagé d'OUT.
struct OUTActivityTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> OUTHomeActivityEntry {
        OUTHomeActivityEntry(
            date: Date(),
            customization: .default,
            snapshot: Self.samplePreviewSnapshot
        )
    }

    func getSnapshot(in context: Context, completion: @escaping (OUTHomeActivityEntry) -> Void) {
        let custom = OUTWidgetSharedStorage.loadCustomization()
        let loaded = OUTWidgetSharedStorage.loadSnapshot()
        let snap = (context.isPreview && loaded.todayMenu == nil && loaded.nextCalendarEvents.isEmpty)
            ? Self.samplePreviewSnapshot
            : loaded
        completion(OUTHomeActivityEntry(date: Date(), customization: custom, snapshot: snap))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<OUTHomeActivityEntry>) -> Void) {
        let custom = OUTWidgetSharedStorage.loadCustomization()
        let snap = OUTWidgetSharedStorage.loadSnapshot()
        let entry = OUTHomeActivityEntry(date: Date(), customization: custom, snapshot: snap)
        let nextRefresh = Calendar.current.date(byAdding: .minute, value: 15, to: Date()) ?? Date().addingTimeInterval(900)
        completion(Timeline(entries: [entry], policy: .after(nextRefresh)))
    }

    static var samplePreviewSnapshot: OUTWidgetSnapshot {
        OUTWidgetSnapshot(
            updatedAt: Date(),
            isFTPConnected: true,
            ftpServerLabel: "192.168.1.21",
            wifiIPv4: "192.168.1.14",
            isVPNActive: false,
            localFilesCount: 12,
            localTotalSizeText: "482 Mo",
            latestLocalFilename: "Sauvegarde_OUT.zip",
            activeTransfer: nil,
            recentEvents: [
                OUTActivityEventItem(
                    title: "Menu cantine synchronisé",
                    subtitle: "Lycée Saint-Exupéry",
                    category: .cantine,
                    status: .completed
                ),
                OUTActivityEventItem(
                    title: "Cours mis à jour",
                    subtitle: "Pronote",
                    category: .calendar,
                    status: .completed
                )
            ],
            nextCalendarEvents: [
                OUTWidgetSnapshot.UpcomingCalendarSummary(
                    id: "sample_1",
                    title: "Mathématiques",
                    timeText: "10:00 - 11:00",
                    location: "Salle B204",
                    sourceName: "Pronote",
                    isHappeningNow: true
                ),
                OUTWidgetSnapshot.UpcomingCalendarSummary(
                    id: "sample_2",
                    title: "Physique-Chimie",
                    timeText: "11:05 - 12:00",
                    location: "Labo C12",
                    sourceName: "Pronote",
                    isHappeningNow: false
                ),
                OUTWidgetSnapshot.UpcomingCalendarSummary(
                    id: "sample_3",
                    title: "Anglais LV1",
                    timeText: "14:00 - 15:00",
                    location: "Salle A108",
                    sourceName: "Pronote",
                    isHappeningNow: false
                )
            ],
            todayMenu: OUTWidgetSnapshot.CantineTodaySummary(
                schoolName: "Lycée du Secteur",
                dayLabel: "Aujourd'hui",
                mealPeriod: "Midi",
                starter: "Salade César croquante",
                mainCourse: "Poulet rôti aux herbes",
                sideDish: "Gratin dauphinois",
                dairyOrCheese: "Yaourt nature",
                dessert: "Tarte aux pommes",
                updatedAt: Date()
            )
        )
    }
}

/// Widget écran d'accueil et écran verrouillé hautement personnalisable (Menu du jour, Cours, Les deux, Transferts).
struct OUTHomeActivityWidget: Widget {
    let kind: String = "OUTHomeActivityWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: OUTActivityTimelineProvider()) { entry in
            OUTHomeActivityWidgetView(entry: entry)
        }
        .configurationDisplayName("Tableau OUT sur mesure")
        .description("Affiche au choix votre menu du jour, vos prochains cours, les deux en même temps ou vos transferts.")
        .supportedFamilies([
            .systemSmall,
            .systemMedium,
            .systemLarge,
            .accessoryRectangular,
            .accessoryCircular
        ])
    }
}

private struct OUTHomeActivityWidgetView: View {
    let entry: OUTHomeActivityEntry
    @Environment(\.widgetFamily) private var family

    private var custom: OUTWidgetCustomization {
        entry.customization
    }

    private var primaryColor: Color {
        custom.effectivePrimaryColor
    }

    private var secondaryColor: Color {
        custom.effectiveSecondaryColor
    }

    private var surface: OUTWidgetSurfaceStyle {
        custom.surfaceStyle
    }

    private var snapshot: OUTWidgetSnapshot {
        entry.snapshot
    }

    private var isDarkSurface: Bool {
        custom.prefersLightForeground
    }

    private var accentForeground: Color {
        surface == .gradient ? .white : primaryColor
    }

    private var secondaryForeground: Color {
        isDarkSurface ? Color.white.opacity(0.76) : .secondary
    }

    private var resolvedHeaderTitle: String {
        let trimmed = custom.customTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        switch effectiveDisplayMode {
        case .coursesAndCantine: return "Menu & Cours"
        case .cantineToday: return "Menu du jour"
        case .coursesOnly: return "Prochains cours"
        case .transfersAndVault: return "Transferts OUT"
        case .customModules: return "OUT"
        case .auto: return "OUT"
        }
    }

    private var effectiveDisplayMode: OUTWidgetHomeDisplayMode {
        switch custom.homeDisplayMode {
        case .auto:
            if snapshot.activeTransfer != nil { return .transfersAndVault }
            if snapshot.todayMenu != nil && !snapshot.nextCalendarEvents.isEmpty { return .coursesAndCantine }
            if snapshot.todayMenu != nil { return .cantineToday }
            if !snapshot.nextCalendarEvents.isEmpty { return .coursesOnly }
            return .transfersAndVault
        default:
            return custom.homeDisplayMode
        }
    }

    var body: some View {
        Group {
            switch family {
            case .systemSmall:
                smallView
            case .systemMedium:
                mediumView
            case .systemLarge:
                largeView
            case .accessoryRectangular:
                accessoryRectangularView
            case .accessoryCircular:
                accessoryCircularView
            default:
                mediumView
            }
        }
        .modifier(
            OUTWidgetBackgroundModifier(
                primary: primaryColor,
                secondary: secondaryColor,
                surface: surface
            )
        )
    }

    // MARK: - Petit Widget (2x2)

    private var smallView: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: custom.homeDisplayMode.symbolName)
                    .font(.caption.weight(.bold))
                    .foregroundColor(accentForeground)
                Text(resolvedHeaderTitle)
                    .font(.caption.weight(.bold))
                    .lineLimit(1)
                Spacer()
            }

            switch effectiveDisplayMode {
            case .cantineToday:
                smallMenuBody
            case .coursesOnly:
                smallCoursesBody
            case .coursesAndCantine:
                smallCombinedBody
            case .transfersAndVault, .customModules, .auto:
                smallTransferOrCombinedBody
            }
        }
        .foregroundColor(isDarkSurface ? .white : .primary)
    }

    @ViewBuilder
    private var smallMenuBody: some View {
        if let menu = snapshot.todayMenu {
            Spacer(minLength: 0)
            Text(menu.mainCourse)
                .font(.footnote.weight(.bold))
                .lineLimit(2)
            if let side = menu.sideDish, !side.isEmpty {
                Text(side)
                    .font(.caption2)
                    .foregroundColor(secondaryForeground)
                    .lineLimit(1)
            }
            if custom.showCantineStarterAndDessert, let dessert = menu.dessert, !dessert.isEmpty {
                Label(dessert, systemImage: "birthday.cake.fill")
                    .font(.caption2)
                    .foregroundColor(accentForeground)
                    .lineLimit(1)
            }
        } else {
            Spacer(minLength: 0)
            Text("Menu non chargé")
                .font(.footnote.weight(.semibold))
            Text("Ouvrez Cantine IA dans OUT.")
                .font(.caption2)
                .foregroundColor(secondaryForeground)
                .lineLimit(2)
        }
    }

    @ViewBuilder
    private var smallCoursesBody: some View {
        if let course = snapshot.nextCalendarEvents.first {
            Spacer(minLength: 0)
            Text(course.title)
                .font(.footnote.weight(.bold))
                .lineLimit(2)
            Text(course.timeText)
                .font(.caption2.monospacedDigit())
                .foregroundColor(course.isHappeningNow ? accentForeground : secondaryForeground)
                .lineLimit(1)
            if custom.showCourseRoomAndSource, let room = course.location, !room.isEmpty {
                Text(room)
                    .font(.caption2)
                    .foregroundColor(secondaryForeground)
                    .lineLimit(1)
            }
        } else {
            Spacer(minLength: 0)
            Text("Aucun cours à venir")
                .font(.footnote.weight(.semibold))
            Text("Ajoutez Pronote / MBN.")
                .font(.caption2)
                .foregroundColor(secondaryForeground)
                .lineLimit(2)
        }
    }

    private var smallCombinedBody: some View {
        VStack(alignment: .leading, spacing: 5) {
            Spacer(minLength: 0)
            if let menu = snapshot.todayMenu {
                HStack(spacing: 4) {
                    Image(systemName: "fork.knife")
                        .font(.caption2.weight(.bold))
                        .foregroundColor(accentForeground)
                    Text(menu.mainCourse)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }
                if let side = menu.sideDish, !side.isEmpty {
                    Text(side)
                        .font(.caption2)
                        .foregroundColor(secondaryForeground)
                        .lineLimit(1)
                }
            } else {
                Text("Menu : à charger")
                    .font(.caption2)
                    .foregroundColor(secondaryForeground)
            }

            Divider().opacity(0.28)

            if let course = snapshot.nextCalendarEvents.first {
                HStack(spacing: 4) {
                    Image(systemName: "clock")
                        .font(.caption2.weight(.bold))
                        .foregroundColor(accentForeground)
                    Text(course.title)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }
                Text([course.timeText, custom.showCourseRoomAndSource ? course.location : nil].compactMap { $0 }.joined(separator: " • "))
                    .font(.caption2.monospacedDigit())
                    .foregroundColor(secondaryForeground)
                    .lineLimit(1)
            } else {
                Text("Aucun cours proche")
                    .font(.caption2)
                    .foregroundColor(secondaryForeground)
            }
        }
    }

    @ViewBuilder
    private var smallTransferOrCombinedBody: some View {
        if let transfer = snapshot.activeTransfer {
            Spacer(minLength: 0)
            Text(transfer.filename)
                .font(.footnote.weight(.semibold))
                .lineLimit(1)
            if let progress = transfer.progress {
                ProgressView(value: min(max(progress, 0.0), 1.0))
                    .tint(accentForeground)
            }
            HStack {
                Text(transfer.bytesText)
                    .font(.caption2.monospacedDigit())
                    .foregroundColor(secondaryForeground)
                    .lineLimit(1)
                Spacer()
                if let pct = transfer.progressPercent {
                    Text("\(pct)%")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundColor(accentForeground)
                }
            }
        } else {
            Spacer(minLength: 0)
            Text(snapshot.isFTPConnected ? snapshot.ftpServerLabel : "Tableau OUT")
                .font(.footnote.weight(.semibold))
                .lineLimit(1)
            Text("\(snapshot.localFilesCount) fichiers • \(snapshot.localTotalSizeText)")
                .font(.caption2.monospacedDigit())
                .foregroundColor(secondaryForeground)
                .lineLimit(1)
            if snapshot.torrentActiveDownloadsCount > 0 {
                Text("\(snapshot.torrentActiveDownloadsCount) téléchargement(s) actif(s)")
                    .font(.caption2)
                    .foregroundColor(accentForeground)
                    .lineLimit(1)
            }
        }
    }

    // MARK: - Widget Moyen (2x4)

    private var mediumView: some View {
        Group {
            switch effectiveDisplayMode {
            case .coursesAndCantine:
                mediumSplitCoursesAndMenuView
            case .cantineToday:
                mediumCantineView
            case .coursesOnly:
                mediumCoursesView
            case .customModules:
                mediumCustomModulesView
            case .transfersAndVault, .auto:
                mediumTransferView
            }
        }
        .foregroundColor(isDarkSurface ? .white : .primary)
    }

    private var mediumSplitCoursesAndMenuView: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Image(systemName: "fork.knife")
                        .font(.caption.weight(.bold))
                        .foregroundColor(accentForeground)
                    Text(snapshot.todayMenu?.dayLabel ?? "Menu du jour")
                        .font(.caption.weight(.bold))
                        .lineLimit(1)
                }

                if let menu = snapshot.todayMenu {
                    if custom.showCantineStarterAndDessert, let starter = menu.starter, !starter.isEmpty {
                        Text(starter)
                            .font(.caption2)
                            .foregroundColor(secondaryForeground)
                            .lineLimit(1)
                    }
                    Text(menu.mainCourse)
                        .font(.subheadline.weight(.bold))
                        .lineLimit(2)
                    if let side = menu.sideDish, !side.isEmpty {
                        Text(side)
                            .font(.caption2)
                            .foregroundColor(secondaryForeground)
                            .lineLimit(1)
                    }
                    if custom.showCantineStarterAndDessert, let dessert = menu.dessert, !dessert.isEmpty {
                        Text(dessert)
                            .font(.caption2.weight(.medium))
                            .foregroundColor(accentForeground)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if custom.showCantineSchoolName {
                        Text(menu.schoolName)
                            .font(.caption2)
                            .foregroundColor(secondaryForeground)
                            .lineLimit(1)
                    }
                } else {
                    Spacer(minLength: 0)
                    Text("Ouvrez Cantine IA pour charger le menu.")
                        .font(.caption2)
                        .foregroundColor(secondaryForeground)
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Divider().opacity(0.32)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Image(systemName: "calendar")
                        .font(.caption.weight(.bold))
                        .foregroundColor(accentForeground)
                    Text("Cours")
                        .font(.caption.weight(.bold))
                }

                if snapshot.nextCalendarEvents.isEmpty {
                    Spacer(minLength: 0)
                    Text("Aucun cours à venir.")
                        .font(.caption2)
                        .foregroundColor(secondaryForeground)
                    Spacer(minLength: 0)
                } else {
                    ForEach(Array(snapshot.nextCalendarEvents.prefix(min(custom.maxCoursesInWidget, 3)))) { ev in
                        HStack(spacing: 5) {
                            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                .fill(ev.isHappeningNow ? accentForeground : secondaryForeground.opacity(0.5))
                                .frame(width: 2.5, height: 22)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(ev.title)
                                    .font(.caption2.weight(.semibold))
                                    .lineLimit(1)
                                Text([ev.timeText, custom.showCourseRoomAndSource ? ev.location : nil].compactMap { $0 }.joined(separator: " • "))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundColor(ev.isHappeningNow ? accentForeground : secondaryForeground)
                                    .lineLimit(1)
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var mediumCantineView: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(snapshot.todayMenu?.dayLabel ?? resolvedHeaderTitle, systemImage: "fork.knife")
                    .font(.subheadline.weight(.bold))
                    .foregroundColor(accentForeground)
                Spacer()
                if custom.showCantineSchoolName, let school = snapshot.todayMenu?.schoolName {
                    Text(school)
                        .font(.caption2)
                        .foregroundColor(secondaryForeground)
                        .lineLimit(1)
                }
            }

            if let menu = snapshot.todayMenu {
                Text(menu.mainCourse)
                    .font(.headline.weight(.bold))
                    .lineLimit(2)

                if let side = menu.sideDish, !side.isEmpty {
                    Text("Accompagnement : \(side)")
                        .font(.caption)
                        .foregroundColor(secondaryForeground)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)

                if custom.showCantineStarterAndDessert {
                    HStack(spacing: 12) {
                        if let starter = menu.starter, !starter.isEmpty {
                            Text("Entrée : \(starter)")
                                .font(.caption2)
                                .foregroundColor(secondaryForeground)
                                .lineLimit(1)
                        }
                        if let dessert = menu.dessert, !dessert.isEmpty {
                            Text("Dessert : \(dessert)")
                                .font(.caption2.weight(.medium))
                                .foregroundColor(accentForeground)
                                .lineLimit(1)
                        }
                    }
                }
            } else {
                Spacer(minLength: 0)
                Text("Aucun menu en cache. Lancez une recherche dans Cantine IA.")
                    .font(.caption)
                    .foregroundColor(secondaryForeground)
                Spacer(minLength: 0)
            }
        }
    }

    private var mediumCoursesView: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(resolvedHeaderTitle, systemImage: "calendar")
                    .font(.subheadline.weight(.bold))
                    .foregroundColor(accentForeground)
                Spacer()
                Text("\(snapshot.nextCalendarEvents.count) prochain(s)")
                    .font(.caption2)
                    .foregroundColor(secondaryForeground)
            }

            if snapshot.nextCalendarEvents.isEmpty {
                Spacer(minLength: 0)
                Text("Aucun cours programmé prochainement.")
                    .font(.caption)
                    .foregroundColor(secondaryForeground)
                Spacer(minLength: 0)
            } else {
                ForEach(Array(snapshot.nextCalendarEvents.prefix(min(custom.maxCoursesInWidget, 3)))) { ev in
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(ev.isHappeningNow ? accentForeground : secondaryForeground.opacity(0.45))
                            .frame(width: 3, height: 22)
                        Text(ev.title)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                        Spacer()
                        Text([ev.timeText, custom.showCourseRoomAndSource ? ev.location : nil].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption2.monospacedDigit())
                            .foregroundColor(ev.isHappeningNow ? accentForeground : secondaryForeground)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    private var mediumCustomModulesView: some View {
        let enabled = custom.visibleOrderedKinds
        let hasCantine = enabled.contains(.cantineMenu) || enabled.contains(.coursesAndMenu)
        let hasCourses = enabled.contains(.calendarUpcoming) || enabled.contains(.coursesAndMenu)

        return Group {
            if hasCantine && hasCourses {
                mediumSplitCoursesAndMenuView
            } else if hasCantine {
                mediumCantineView
            } else if hasCourses {
                mediumCoursesView
            } else {
                mediumTransferView
            }
        }
    }

    private var mediumTransferView: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.up.arrow.down.circle.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(accentForeground)
                    Text(resolvedHeaderTitle)
                        .font(.subheadline.weight(.bold))
                    Spacer()
                }

                if let transfer = snapshot.activeTransfer {
                    Text(transfer.filename)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    if let progress = transfer.progress {
                        ProgressView(value: min(max(progress, 0.0), 1.0))
                            .tint(accentForeground)
                    }
                    HStack(spacing: 6) {
                        Text(transfer.bytesText)
                            .font(.caption2.monospacedDigit())
                            .foregroundColor(secondaryForeground)
                        if custom.showSpeed && !transfer.speedText.isEmpty {
                            Text(transfer.speedText)
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundColor(accentForeground)
                        }
                    }
                } else if snapshot.torrentActiveDownloadsCount > 0 {
                    Text(snapshot.latestTorrentDownloadName ?? "Téléchargement actif")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    Text("\(snapshot.torrentActiveDownloadsCount) fichier(s) en cours")
                        .font(.caption2)
                        .foregroundColor(accentForeground)
                } else {
                    Text(snapshot.isFTPConnected ? "Connecté : \(snapshot.ftpServerLabel)" : "FTP prêt")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    Text("Coffre : \(snapshot.localFilesCount) éléments • \(snapshot.localTotalSizeText)")
                        .font(.caption2.monospacedDigit())
                        .foregroundColor(secondaryForeground)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)

                if let wifi = snapshot.wifiIPv4 {
                    Text("Wi-Fi \(wifi)")
                        .font(.caption2.monospacedDigit())
                        .foregroundColor(secondaryForeground)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Divider().opacity(0.35)

            VStack(alignment: .leading, spacing: 5) {
                Text("Récent")
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(secondaryForeground)

                if snapshot.recentEvents.isEmpty {
                    Text("Aucune activité récente")
                        .font(.caption2)
                        .foregroundColor(secondaryForeground)
                    Spacer(minLength: 0)
                } else {
                    ForEach(Array(snapshot.recentEvents.prefix(3))) { event in
                        HStack(spacing: 5) {
                            Image(systemName: event.symbolName)
                                .font(.caption2)
                                .foregroundColor(accentForeground)
                            Text(event.title)
                                .font(.caption2)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Grand Widget (4x4)

    private var largeView: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(resolvedHeaderTitle, systemImage: custom.homeDisplayMode.symbolName)
                    .font(.headline.weight(.bold))
                    .foregroundColor(accentForeground)
                Spacer()
                if let menu = snapshot.todayMenu, custom.showCantineSchoolName {
                    Text(menu.schoolName)
                        .font(.caption2)
                        .foregroundColor(secondaryForeground)
                        .lineLimit(1)
                }
            }

            if effectiveDisplayMode != .coursesOnly && effectiveDisplayMode != .transfersAndVault {
                VStack(alignment: .leading, spacing: 4) {
                    Text("MENU DU JOUR (\(snapshot.todayMenu?.dayLabel ?? "Cantine"))")
                        .font(.caption2.weight(.bold))
                        .foregroundColor(accentForeground)
                    if let menu = snapshot.todayMenu {
                        if custom.showCantineStarterAndDessert, let starter = menu.starter, !starter.isEmpty {
                            Text("Entrée : \(starter)")
                                .font(.caption2)
                                .foregroundColor(secondaryForeground)
                                .lineLimit(1)
                        }
                        Text(menu.mainCourse)
                            .font(.subheadline.weight(.bold))
                            .lineLimit(2)
                        if let side = menu.sideDish, !side.isEmpty {
                            Text("Accompagnement : \(side)")
                                .font(.caption2)
                                .foregroundColor(secondaryForeground)
                                .lineLimit(1)
                        }
                        if custom.showCantineStarterAndDessert, let dessert = menu.dessert, !dessert.isEmpty {
                            Text("Dessert : \(dessert)")
                                .font(.caption2.weight(.medium))
                                .foregroundColor(accentForeground)
                                .lineLimit(1)
                        }
                    } else {
                        Text("Aucun menu du jour chargé pour le moment.")
                            .font(.caption)
                            .foregroundColor(secondaryForeground)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(isDarkSurface ? 0.14 : 0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            if effectiveDisplayMode != .cantineToday && effectiveDisplayMode != .transfersAndVault {
                VStack(alignment: .leading, spacing: 6) {
                    Text("PROCHAINS COURS & AGENDA")
                        .font(.caption2.weight(.bold))
                        .foregroundColor(accentForeground)
                    if snapshot.nextCalendarEvents.isEmpty {
                        Text("Aucun cours à venir.")
                            .font(.caption)
                            .foregroundColor(secondaryForeground)
                    } else {
                        ForEach(Array(snapshot.nextCalendarEvents.prefix(custom.maxCoursesInWidget))) { ev in
                            HStack(spacing: 8) {
                                RoundedRectangle(cornerRadius: 2, style: .continuous)
                                    .fill(ev.isHappeningNow ? accentForeground : secondaryForeground.opacity(0.45))
                                    .frame(width: 3, height: 24)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(ev.title)
                                        .font(.caption.weight(.semibold))
                                        .lineLimit(1)
                                    Text([ev.timeText, custom.showCourseRoomAndSource ? ev.location : nil, custom.showCourseRoomAndSource ? ev.sourceName : nil].compactMap { $0 }.joined(separator: " • "))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundColor(ev.isHappeningNow ? accentForeground : secondaryForeground)
                                        .lineLimit(1)
                                }
                                Spacer()
                            }
                        }
                    }
                }
            }

            Spacer(minLength: 0)

            HStack {
                Label("\(snapshot.localFilesCount) fichiers • \(snapshot.localTotalSizeText)", systemImage: "internaldrive.fill")
                Spacer()
                if snapshot.torrentActiveDownloadsCount > 0 {
                    Text("\(snapshot.torrentActiveDownloadsCount) DL actif(s)")
                        .foregroundColor(accentForeground)
                } else if let wifi = snapshot.wifiIPv4 {
                    Text("Wi-Fi \(wifi)")
                }
            }
            .font(.caption2.monospacedDigit())
            .foregroundColor(secondaryForeground)
        }
        .foregroundColor(isDarkSurface ? .white : .primary)
    }

    // MARK: - Écran Verrouillé

    private var accessoryRectangularView: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let transfer = snapshot.activeTransfer {
                HStack(spacing: 4) {
                    Image(systemName: transfer.isUpload ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                    Text(transfer.filename)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }
                if let progress = transfer.progress {
                    ProgressView(value: min(max(progress, 0.0), 1.0))
                }
                Text(custom.showSpeed && !transfer.speedText.isEmpty ? transfer.speedText : transfer.bytesText)
                    .font(.caption2.monospacedDigit())
                    .lineLimit(1)
            } else if effectiveDisplayMode == .cantineToday, let menu = snapshot.todayMenu {
                HStack(spacing: 4) {
                    Image(systemName: "fork.knife")
                    Text("Menu : \(menu.mainCourse)")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }
                if let side = menu.sideDish {
                    Text(side)
                        .font(.caption2)
                        .lineLimit(1)
                }
                if let dessert = menu.dessert {
                    Text(dessert)
                        .font(.caption2)
                        .lineLimit(1)
                }
            } else if effectiveDisplayMode == .coursesAndCantine {
                if let course = snapshot.nextCalendarEvents.first {
                    HStack(spacing: 4) {
                        Image(systemName: "calendar")
                        Text("\(course.title) (\(course.timeText))")
                            .font(.caption2.weight(.semibold))
                            .lineLimit(1)
                    }
                }
                if let menu = snapshot.todayMenu {
                    HStack(spacing: 4) {
                        Image(systemName: "fork.knife")
                        Text(menu.mainCourse)
                            .font(.caption2)
                            .lineLimit(1)
                    }
                }
            } else if let nextCourse = snapshot.nextCalendarEvents.first {
                HStack(spacing: 4) {
                    Image(systemName: "calendar")
                    Text(nextCourse.title)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }
                Text([nextCourse.timeText, nextCourse.location].compactMap { $0 }.joined(separator: " • "))
                    .font(.caption2.monospacedDigit())
                    .lineLimit(1)
                Text(nextCourse.sourceName)
                    .font(.caption2)
                    .lineLimit(1)
            } else {
                HStack(spacing: 4) {
                    Image(systemName: "shippingbox.fill")
                    Text("OUT • \(snapshot.localFilesCount) fichiers")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }
                Text(snapshot.isFTPConnected ? snapshot.ftpServerLabel : "Tableau prêt")
                    .font(.caption2)
                    .lineLimit(1)
            }
        }
    }

    private var accessoryCircularView: some View {
        Group {
            if let transfer = snapshot.activeTransfer, let progress = transfer.progress {
                Gauge(value: min(max(progress, 0.0), 1.0)) {
                    Image(systemName: transfer.isUpload ? "arrow.up" : "arrow.down")
                } currentValueLabel: {
                    Text("\(transfer.progressPercent ?? 0)")
                        .font(.caption2.monospacedDigit())
                }
                .gaugeStyle(.accessoryCircular)
            } else if effectiveDisplayMode == .cantineToday {
                ZStack {
                    AccessoryWidgetBackground()
                    Image(systemName: "fork.knife")
                        .font(.headline)
                }
            } else {
                ZStack {
                    AccessoryWidgetBackground()
                    VStack(spacing: 1) {
                        Image(systemName: effectiveDisplayMode == .coursesOnly ? "calendar" : "shippingbox.fill")
                            .font(.caption)
                        Text("\(effectiveDisplayMode == .coursesOnly ? snapshot.nextCalendarEvents.count : snapshot.localFilesCount)")
                            .font(.caption2.weight(.bold).monospacedDigit())
                    }
                }
            }
        }
    }
}

private struct OUTWidgetBackgroundModifier: ViewModifier {
    let primary: Color
    let secondary: Color
    let surface: OUTWidgetSurfaceStyle
    @Environment(\.colorScheme) private var colorScheme

    @ViewBuilder
    func body(content: Content) -> some View {
        #if compiler(>=5.9)
        if #available(iOS 17.0, *) {
            content.containerBackground(for: .widget) {
                backgroundView
            }
        } else {
            content
                .padding(12)
                .background(backgroundView)
        }
        #else
        content
            .padding(12)
            .background(backgroundView)
        #endif
    }

    @ViewBuilder
    private var backgroundView: some View {
        switch surface {
        case .frosted:
            colorScheme == .dark
                ? Color(red: 0.11, green: 0.11, blue: 0.13)
                : Color(red: 0.97, green: 0.97, blue: 0.99)
        case .tinted:
            LinearGradient(
                colors: [primary.opacity(0.24), secondary.opacity(0.10)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .gradient:
            LinearGradient(
                colors: [primary, secondary],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .solid:
            Color(red: 0.08, green: 0.09, blue: 0.12)
        case .oledBlack:
            Color.black
        }
    }
}
