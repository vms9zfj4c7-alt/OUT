import SwiftUI
import UIKit

/// Éditeur visuel en direct des widgets OUT : choix du contenu (Menu, Cours, Les deux, Transferts), couleurs libres et aperçu iOS.
struct OUTWidgetCustomizerView: View {
    @ObservedObject var widgetStore: OUTWidgetCenterStore
    @Environment(\.dismiss) private var dismiss

    @State private var previewSize: PreviewWidgetSize = .medium
    @State private var useDemoDataInPreview: Bool = false

    private enum PreviewWidgetSize: String, CaseIterable, Identifiable {
        case small = "Petit"
        case medium = "Moyen"
        case large = "Grand"
        case lockScreen = "Verrouillé"

        var id: String { rawValue }
    }

    private var custom: OUTWidgetCustomization {
        widgetStore.customization
    }

    private var effectivePreviewSnapshot: OUTWidgetSnapshot {
        let live = widgetStore.liveSnapshot
        if useDemoDataInPreview {
            return Self.demoSnapshot
        }
        // Si aucune donnée réelle n'est encore chargée, complète uniquement les champs vides pour un aperçu parlant
        var enriched = live
        if enriched.todayMenu == nil {
            enriched.todayMenu = Self.demoSnapshot.todayMenu
        }
        if enriched.nextCalendarEvents.isEmpty {
            enriched.nextCalendarEvents = Self.demoSnapshot.nextCalendarEvents
        }
        return enriched
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                interactivePreviewStage

                List {
                    displayModeSection
                    colorsAndSurfaceSection
                    contentDetailsSection
                    widgetsOrderSection
                    metricsSection
                    systemWidgetInfoSection
                    resetSection
                }
                .listStyle(.insetGrouped)
            }
            .navigationTitle("Éditeur de Widgets")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Terminé") {
                        AppHaptics.light()
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }

    // MARK: - Scène d'aperçu temps réel collée en haut

    private var interactivePreviewStage: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Picker("Format", selection: $previewSize) {
                    ForEach(PreviewWidgetSize.allCases) { size in
                        Text(size.rawValue).tag(size)
                    }
                }
                .pickerStyle(.segmented)

                Button {
                    AppHaptics.selection()
                    useDemoDataInPreview.toggle()
                } label: {
                    Text(useDemoDataInPreview ? "Démo" : "Live")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            ZStack {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                custom.effectivePrimaryColor.opacity(0.28),
                                custom.effectiveSecondaryColor.opacity(0.22),
                                Color(.systemIndigo).opacity(0.16)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )

                liveInteractiveWidgetCard
                    .padding(14)
                    .animation(AppleMotion.fluidSpring, value: custom)
                    .animation(AppleMotion.fluidSpring, value: previewSize)
            }
            .frame(maxWidth: .infinity)
            .frame(height: previewStageHeight)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(.systemGroupedBackground))
        .overlay(alignment: .bottom) {
            Divider()
        }
    }

    private var previewStageHeight: CGFloat {
        switch previewSize {
        case .small: return 180
        case .medium: return 178
        case .large: return 246
        case .lockScreen: return 126
        }
    }

    @ViewBuilder
    private var liveInteractiveWidgetCard: some View {
        let primary = custom.effectivePrimaryColor
        let secondary = custom.effectiveSecondaryColor
        let accentFg: Color = custom.surfaceStyle == .gradient ? .white : primary
        let secondaryFg: Color = custom.prefersLightForeground ? Color.white.opacity(0.76) : .secondary
        let snap = effectivePreviewSnapshot
        let resolvedMode = resolvedEffectiveMode(for: snap)

        if previewSize == .lockScreen {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Image(systemName: custom.homeDisplayMode.symbolName)
                    Text(resolvedHeaderTitle(for: resolvedMode))
                        .font(.caption.weight(.bold))
                }
                if resolvedMode == .coursesAndCantine {
                    if let ev = snap.nextCalendarEvents.first {
                        Text("\(ev.title) • \(ev.timeText)")
                            .font(.caption2.weight(.semibold))
                            .lineLimit(1)
                    }
                    if let menu = snap.todayMenu {
                        Text("Menu : \(menu.mainCourse)")
                            .font(.caption2)
                            .lineLimit(1)
                    }
                } else if resolvedMode == .cantineToday, let menu = snap.todayMenu {
                    Text(menu.mainCourse)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    if let side = menu.sideDish {
                        Text(side)
                            .font(.caption2)
                            .lineLimit(1)
                    }
                } else if let ev = snap.nextCalendarEvents.first {
                    Text(ev.title)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    Text([ev.timeText, ev.location].compactMap { $0 }.joined(separator: " • "))
                        .font(.caption2)
                        .lineLimit(1)
                }
            }
            .foregroundColor(.white)
            .padding(12)
            .frame(maxWidth: 260, alignment: .leading)
            .background(Color.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        } else {
            widgetFrameSurface {
                switch previewSize {
                case .small:
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 4) {
                            Image(systemName: custom.homeDisplayMode.symbolName)
                                .font(.caption2.weight(.bold))
                                .foregroundColor(accentFg)
                            Text(resolvedHeaderTitle(for: resolvedMode))
                                .font(.caption2.weight(.bold))
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if resolvedMode == .cantineToday, let menu = snap.todayMenu {
                            Text(menu.mainCourse)
                                .font(.footnote.weight(.bold))
                                .lineLimit(2)
                            if let side = menu.sideDish {
                                Text(side)
                                    .font(.caption2)
                                    .foregroundColor(secondaryFg)
                                    .lineLimit(1)
                            }
                            if custom.showCantineStarterAndDessert, let dessert = menu.dessert {
                                Text(dessert)
                                    .font(.caption2.weight(.medium))
                                    .foregroundColor(accentFg)
                                    .lineLimit(1)
                            }
                        } else if resolvedMode == .coursesOnly, let ev = snap.nextCalendarEvents.first {
                            Text(ev.title)
                                .font(.footnote.weight(.bold))
                                .lineLimit(2)
                            Text(ev.timeText)
                                .font(.caption2.monospacedDigit())
                                .foregroundColor(ev.isHappeningNow ? accentFg : secondaryFg)
                            if custom.showCourseRoomAndSource, let room = ev.location {
                                Text(room)
                                    .font(.caption2)
                                    .foregroundColor(secondaryFg)
                            }
                        } else {
                            if let menu = snap.todayMenu {
                                HStack(spacing: 4) {
                                    Image(systemName: "fork.knife")
                                        .font(.caption2)
                                        .foregroundColor(accentFg)
                                    Text(menu.mainCourse)
                                        .font(.caption.weight(.semibold))
                                        .lineLimit(1)
                                }
                            }
                            Divider().opacity(0.3)
                            if let ev = snap.nextCalendarEvents.first {
                                HStack(spacing: 4) {
                                    Image(systemName: "clock")
                                        .font(.caption2)
                                        .foregroundColor(accentFg)
                                    Text(ev.title)
                                        .font(.caption.weight(.semibold))
                                        .lineLimit(1)
                                }
                                Text(ev.timeText)
                                    .font(.caption2.monospacedDigit())
                                    .foregroundColor(secondaryFg)
                            }
                        }
                    }
                    .frame(width: 146, height: 126, alignment: .leading)

                case .medium, .lockScreen:
                    previewMediumBody(
                        mode: resolvedMode,
                        snap: snap,
                        accentFg: accentFg,
                        secondaryFg: secondaryFg
                    )
                    .frame(maxWidth: .infinity, height: 126, alignment: .leading)

                case .large:
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label(resolvedHeaderTitle(for: resolvedMode), systemImage: custom.homeDisplayMode.symbolName)
                                .font(.subheadline.weight(.bold))
                                .foregroundColor(accentFg)
                            Spacer()
                            if custom.showCantineSchoolName, let school = snap.todayMenu?.schoolName {
                                Text(school)
                                    .font(.caption2)
                                    .foregroundColor(secondaryFg)
                                    .lineLimit(1)
                            }
                        }

                        if resolvedMode != .coursesOnly && resolvedMode != .transfersAndVault, let menu = snap.todayMenu {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("MENU DU JOUR")
                                    .font(.caption2.weight(.bold))
                                    .foregroundColor(accentFg)
                                if custom.showCantineStarterAndDessert, let starter = menu.starter {
                                    Text("Entrée : \(starter)")
                                        .font(.caption2)
                                        .foregroundColor(secondaryFg)
                                        .lineLimit(1)
                                }
                                Text(menu.mainCourse)
                                    .font(.caption.weight(.bold))
                                    .lineLimit(1)
                                if custom.showCantineStarterAndDessert, let dessert = menu.dessert {
                                    Text("Dessert : \(dessert)")
                                        .font(.caption2)
                                        .foregroundColor(accentFg)
                                        .lineLimit(1)
                                }
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.primary.opacity(custom.prefersLightForeground ? 0.14 : 0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }

                        if resolvedMode != .cantineToday && resolvedMode != .transfersAndVault {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(Array(snap.nextCalendarEvents.prefix(min(custom.maxCoursesInWidget, 3)))) { ev in
                                    HStack(spacing: 6) {
                                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                            .fill(ev.isHappeningNow ? accentFg : secondaryFg.opacity(0.45))
                                            .frame(width: 2.5, height: 18)
                                        Text(ev.title)
                                            .font(.caption2.weight(.semibold))
                                            .lineLimit(1)
                                        Spacer()
                                        Text([ev.timeText, custom.showCourseRoomAndSource ? ev.location : nil].compactMap { $0 }.joined(separator: " • "))
                                            .font(.caption2.monospacedDigit())
                                            .foregroundColor(secondaryFg)
                                            .lineLimit(1)
                                    }
                                }
                            }
                        }

                        Spacer(minLength: 0)
                        HStack {
                            Text("\(snap.localFilesCount) fichiers • \(snap.localTotalSizeText)")
                            Spacer()
                            if let wifi = snap.wifiIPv4 {
                                Text("Wi-Fi \(wifi)")
                            }
                        }
                        .font(.caption2.monospacedDigit())
                        .foregroundColor(secondaryFg)
                    }
                    .frame(maxWidth: .infinity, height: 194, alignment: .leading)
                }
            }
            .foregroundColor(custom.prefersLightForeground ? .white : .primary)
            .shadow(color: primary.opacity(0.18), radius: 14, y: 6)
        }
    }

    @ViewBuilder
    private func previewMediumBody(
        mode: OUTWidgetHomeDisplayMode,
        snap: OUTWidgetSnapshot,
        accentFg: Color,
        secondaryFg: Color
    ) -> some View {
        switch mode {
        case .coursesAndCantine, .auto:
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Label(snap.todayMenu?.dayLabel ?? "Menu du jour", systemImage: "fork.knife")
                        .font(.caption.weight(.bold))
                        .foregroundColor(accentFg)
                    if let menu = snap.todayMenu {
                        if custom.showCantineStarterAndDessert, let starter = menu.starter, !starter.isEmpty {
                            Text(starter)
                                .font(.caption2)
                                .foregroundColor(secondaryFg)
                                .lineLimit(1)
                        }
                        Text(menu.mainCourse)
                            .font(.subheadline.weight(.bold))
                            .lineLimit(2)
                        if let side = menu.sideDish, !side.isEmpty {
                            Text(side)
                                .font(.caption2)
                                .foregroundColor(secondaryFg)
                                .lineLimit(1)
                        }
                        if custom.showCantineStarterAndDessert, let dessert = menu.dessert, !dessert.isEmpty {
                            Text(dessert)
                                .font(.caption2.weight(.medium))
                                .foregroundColor(accentFg)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Divider().opacity(0.32)

                VStack(alignment: .leading, spacing: 4) {
                    Label("Cours", systemImage: "calendar")
                        .font(.caption.weight(.bold))
                        .foregroundColor(accentFg)
                    ForEach(Array(snap.nextCalendarEvents.prefix(min(custom.maxCoursesInWidget, 3)))) { ev in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(ev.title)
                                .font(.caption2.weight(.semibold))
                                .lineLimit(1)
                            Text([ev.timeText, custom.showCourseRoomAndSource ? ev.location : nil].compactMap { $0 }.joined(separator: " • "))
                                .font(.caption2.monospacedDigit())
                                .foregroundColor(ev.isHappeningNow ? accentFg : secondaryFg)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .cantineToday:
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Label(resolvedHeaderTitle(for: mode), systemImage: "fork.knife")
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(accentFg)
                    Spacer()
                    if custom.showCantineSchoolName, let school = snap.todayMenu?.schoolName {
                        Text(school)
                            .font(.caption2)
                            .foregroundColor(secondaryFg)
                            .lineLimit(1)
                    }
                }
                if let menu = snap.todayMenu {
                    Text(menu.mainCourse)
                        .font(.headline.weight(.bold))
                        .lineLimit(2)
                    if let side = menu.sideDish {
                        Text("Accompagnement : \(side)")
                            .font(.caption)
                            .foregroundColor(secondaryFg)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if custom.showCantineStarterAndDessert {
                        let line = [menu.starter, menu.dessert].compactMap { $0 }.joined(separator: " · ")
                        if !line.isEmpty {
                            Text(line)
                                .font(.caption2)
                                .foregroundColor(accentFg)
                                .lineLimit(1)
                        }
                    }
                }
            }
        case .coursesOnly:
            VStack(alignment: .leading, spacing: 5) {
                Label(resolvedHeaderTitle(for: mode), systemImage: "calendar")
                    .font(.subheadline.weight(.bold))
                    .foregroundColor(accentFg)
                ForEach(Array(snap.nextCalendarEvents.prefix(min(custom.maxCoursesInWidget, 3)))) { ev in
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(ev.isHappeningNow ? accentFg : secondaryFg.opacity(0.4))
                            .frame(width: 3, height: 20)
                        Text(ev.title)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                        Spacer()
                        Text([ev.timeText, custom.showCourseRoomAndSource ? ev.location : nil].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption2.monospacedDigit())
                            .foregroundColor(secondaryFg)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
        case .transfersAndVault, .customModules:
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Label(resolvedHeaderTitle(for: mode), systemImage: "arrow.up.arrow.down.circle.fill")
                        .font(.caption.weight(.bold))
                        .foregroundColor(accentFg)
                    Text("Archive_OUT.zip")
                        .font(.caption.weight(.semibold))
                    ProgressView(value: 0.64)
                        .tint(accentFg)
                    HStack {
                        Text("64 / 100 Mo")
                        if custom.showSpeed {
                            Text("· 18 Mo/s")
                                .foregroundColor(accentFg)
                        }
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundColor(secondaryFg)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Divider().opacity(0.32)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Coffre local")
                        .font(.caption.weight(.bold))
                    Text("\(snap.localFilesCount) fichiers • \(snap.localTotalSizeText)")
                        .font(.caption2)
                        .foregroundColor(secondaryFg)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder
    private func widgetFrameSurface<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        let primary = custom.effectivePrimaryColor
        let secondary = custom.effectiveSecondaryColor
        content()
            .padding(14)
            .background {
                switch custom.surfaceStyle {
                case .frosted:
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(Color(.secondarySystemGroupedBackground))
                case .tinted:
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [primary.opacity(0.24), secondary.opacity(0.10)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                case .gradient:
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [primary, secondary],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                case .solid:
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(Color(red: 0.08, green: 0.09, blue: 0.12))
                case .oledBlack:
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(Color.black)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(Color.white.opacity(custom.prefersLightForeground ? 0.16 : 0.35), lineWidth: 1)
            )
    }

    // MARK: - Sections d'édition interactives

    private var displayModeSection: some View {
        Section {
            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 10),
                    GridItem(.flexible(), spacing: 10)
                ],
                spacing: 10
            ) {
                ForEach(OUTWidgetHomeDisplayMode.allCases) { mode in
                    let isSelected = custom.homeDisplayMode == mode
                    Button {
                        AppHaptics.selection()
                        widgetStore.customization.homeDisplayMode = mode
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: mode.symbolName)
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(isSelected ? .white : custom.effectivePrimaryColor)
                                .frame(width: 24)
                            Text(mode.displayName)
                                .font(.caption.weight(.semibold))
                                .foregroundColor(isSelected ? .white : .primary)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 10)
                        .background(
                            isSelected ? custom.effectivePrimaryColor : Color(.tertiarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text("Quoi mettre dans le Widget")
        } footer: {
            Text(custom.homeDisplayMode.fullTitle)
        }
    }

    private var colorsAndSurfaceSection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(OUTWidgetAccentTheme.allCases) { theme in
                        let selected = (custom.accentTheme == theme)
                        let pColor = theme == .custom ? custom.customPrimaryRGB.swiftUIColor : theme.primaryColor
                        let sColor = theme == .custom ? custom.customSecondaryRGB.swiftUIColor : theme.secondaryColor
                        Button {
                            AppHaptics.selection()
                            widgetStore.customization.accentTheme = theme
                        } label: {
                            VStack(spacing: 6) {
                                Circle()
                                    .fill(
                                        LinearGradient(
                                            colors: [pColor, sColor],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        )
                                    )
                                    .frame(width: 34, height: 34)
                                    .overlay(
                                        Circle()
                                            .strokeBorder(Color.primary.opacity(selected ? 0.85 : 0.12), lineWidth: selected ? 2.5 : 1)
                                    )
                                    .overlay {
                                        if selected {
                                            Image(systemName: "checkmark")
                                                .font(.caption.weight(.bold))
                                                .foregroundColor(.white)
                                        }
                                    }

                                Text(theme.displayName)
                                    .font(.caption2.weight(selected ? .semibold : .regular))
                                    .foregroundColor(selected ? .primary : .secondary)
                            }
                            .padding(.vertical, 4)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
            }

            ColorPicker(
                "Couleur principale personnalisée",
                selection: Binding(
                    get: { custom.effectivePrimaryColor },
                    set: { newColor in
                        widgetStore.customization.accentTheme = .custom
                        widgetStore.customization.customPrimaryRGB = Self.rgbFromSwiftUIColor(newColor)
                    }
                ),
                supportsOpacity: false
            )

            ColorPicker(
                "Couleur secondaire (dégradé)",
                selection: Binding(
                    get: { custom.effectiveSecondaryColor },
                    set: { newColor in
                        widgetStore.customization.accentTheme = .custom
                        widgetStore.customization.customSecondaryRGB = Self.rgbFromSwiftUIColor(newColor)
                    }
                ),
                supportsOpacity: false
            )

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(OUTWidgetSurfaceStyle.allCases) { style in
                        let selected = custom.surfaceStyle == style
                        Button {
                            AppHaptics.selection()
                            widgetStore.customization.surfaceStyle = style
                        } label: {
                            Text(style.displayName)
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(
                                    selected ? custom.effectivePrimaryColor : Color(.tertiarySystemGroupedBackground),
                                    in: Capsule()
                                )
                                .foregroundColor(selected ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)
            }

            Picker("Densité", selection: $widgetStore.customization.density) {
                ForEach(OUTWidgetDensity.allCases) { density in
                    Text(density.displayName).tag(density)
                }
            }
            .pickerStyle(.segmented)
        } header: {
            Text("Couleurs & Apparence")
        } footer: {
            Text(custom.surfaceStyle.descriptionText)
        }
    }

    private var contentDetailsSection: some View {
        Section {
            TextField("Titre personnalisé (ex : Ma Journée)", text: $widgetStore.customization.customTitle)
            Toggle("Menu : afficher entrée, fromage & dessert", isOn: $widgetStore.customization.showCantineStarterAndDessert)
            Toggle("Menu : afficher le nom de l'établissement", isOn: $widgetStore.customization.showCantineSchoolName)
            Toggle("Cours : afficher la salle & source", isOn: $widgetStore.customization.showCourseRoomAndSource)
            Stepper(value: $widgetStore.customization.maxCoursesInWidget, in: 1...4) {
                HStack {
                    Text("Cours affichés")
                    Spacer()
                    Text("\(custom.maxCoursesInWidget)")
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                }
            }
        } header: {
            Text("Détails Menu & Cours")
        }
    }

    private var metricsSection: some View {
        Section {
            Toggle("Afficher le débit en temps réel", isOn: $widgetStore.customization.showSpeed)
            Toggle("Afficher le temps restant (ETA)", isOn: $widgetStore.customization.showETA)
            Toggle("Afficher le serveur FTP", isOn: $widgetStore.customization.showServer)
            Toggle("Afficher le compteur de file", isOn: $widgetStore.customization.showQueue)
            Stepper(value: $widgetStore.customization.maxHistoryCount, in: 2...6) {
                HStack {
                    Text("Nombre d'activités")
                    Spacer()
                    Text("\(custom.maxHistoryCount)")
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                }
            }
        } header: {
            Text("Métriques Transferts & Activités")
        }
    }

    private var widgetsOrderSection: some View {
        Section {
            let ordered = custom.normalizedOrderedKinds
            ForEach(ordered) { kind in
                HStack(spacing: 10) {
                    Image(systemName: kind.symbolName)
                        .font(.body.weight(.semibold))
                        .foregroundColor(custom.effectivePrimaryColor)
                        .frame(width: 24)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(kind.displayName)
                            .font(.subheadline.weight(.medium))
                        Text(kind.subtitle)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }

                    Spacer(minLength: 4)

                    HStack(spacing: 4) {
                        Button {
                            AppHaptics.selection()
                            widgetStore.moveWidget(kind, direction: -1)
                        } label: {
                            Image(systemName: "chevron.up")
                                .font(.caption.weight(.bold))
                                .padding(6)
                        }
                        .buttonStyle(.borderless)
                        .disabled(ordered.first == kind)

                        Button {
                            AppHaptics.selection()
                            widgetStore.moveWidget(kind, direction: 1)
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.caption.weight(.bold))
                                .padding(6)
                        }
                        .buttonStyle(.borderless)
                        .disabled(ordered.last == kind)
                    }

                    Toggle("", isOn: Binding(
                        get: { custom.isEnabled(kind) },
                        set: { enabled in
                            AppHaptics.selection()
                            widgetStore.setWidget(kind, enabled: enabled)
                        }
                    ))
                    .labelsHidden()
                }
            }
            .onMove { source, destination in
                widgetStore.moveWidgets(from: source, to: destination)
            }
        } header: {
            Text("Modules sur l'accueil OUT & mode Au choix")
        }
    }

    private var systemWidgetInfoSection: some View {
        Section {
            Label {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Ajouter sur l'écran d'accueil iPhone")
                        .font(.subheadline.weight(.medium))
                    Text("Appui long sur l'écran d'accueil, touchez +, cherchez OUT et choisissez Petit, Moyen ou Grand : votre réglage ci-dessus s'applique directement.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            } icon: {
                Image(systemName: "iphone.gen3")
                    .foregroundColor(custom.effectivePrimaryColor)
            }
        } header: {
            Text("Widget iOS")
        }
    }

    private var resetSection: some View {
        Section {
            Button(role: .destructive) {
                AppHaptics.medium()
                widgetStore.resetDefaults()
            } label: {
                HStack {
                    Spacer()
                    Text("Réinitialiser l'éditeur")
                    Spacer()
                }
            }
        }
    }

    // MARK: - Helpers

    private func resolvedEffectiveMode(for snap: OUTWidgetSnapshot) -> OUTWidgetHomeDisplayMode {
        switch custom.homeDisplayMode {
        case .auto:
            if snap.activeTransfer != nil { return .transfersAndVault }
            return .coursesAndCantine
        case .customModules:
            let enabled = custom.visibleOrderedKinds
            let hasCantine = enabled.contains(.cantineMenu) || enabled.contains(.coursesAndMenu)
            let hasCourses = enabled.contains(.calendarUpcoming) || enabled.contains(.coursesAndMenu)
            if hasCantine && hasCourses { return .coursesAndCantine }
            if hasCantine { return .cantineToday }
            if hasCourses { return .coursesOnly }
            return .transfersAndVault
        default:
            return custom.homeDisplayMode
        }
    }

    private func resolvedHeaderTitle(for mode: OUTWidgetHomeDisplayMode) -> String {
        let trimmed = custom.customTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        switch mode {
        case .coursesAndCantine: return "Menu & Cours"
        case .cantineToday: return "Menu du jour"
        case .coursesOnly: return "Prochains cours"
        case .transfersAndVault: return "Transferts OUT"
        case .customModules, .auto: return "OUT"
        }
    }

    private static func rgbFromSwiftUIColor(_ color: Color) -> OUTWidgetRGBColor {
        let uiColor = UIColor(color)
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        uiColor.getRed(&r, green: &g, blue: &b, alpha: &a)
        return OUTWidgetRGBColor(red: Double(r), green: Double(g), blue: Double(b))
    }

    private static let demoSnapshot = OUTWidgetSnapshot(
        updatedAt: Date(),
        isFTPConnected: true,
        ftpServerLabel: "192.168.1.21",
        wifiIPv4: "192.168.1.14",
        isVPNActive: false,
        localFilesCount: 14,
        localTotalSizeText: "640 Mo",
        latestLocalFilename: "Sauvegarde_OUT.zip",
        activeTransfer: nil,
        recentEvents: [],
        nextCalendarEvents: [
            OUTWidgetSnapshot.UpcomingCalendarSummary(
                id: "demo1",
                title: "Mathématiques",
                timeText: "10:00 - 11:00",
                location: "Salle B204",
                sourceName: "Pronote",
                isHappeningNow: true
            ),
            OUTWidgetSnapshot.UpcomingCalendarSummary(
                id: "demo2",
                title: "Physique-Chimie",
                timeText: "11:05 - 12:00",
                location: "Labo C12",
                sourceName: "Pronote",
                isHappeningNow: false
            ),
            OUTWidgetSnapshot.UpcomingCalendarSummary(
                id: "demo3",
                title: "Anglais LV1",
                timeText: "14:00 - 15:00",
                location: "Salle A108",
                sourceName: "Pronote",
                isHappeningNow: false
            )
        ],
        todayMenu: OUTWidgetSnapshot.CantineTodaySummary(
            schoolName: "Lycée Saint-Exupéry",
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
