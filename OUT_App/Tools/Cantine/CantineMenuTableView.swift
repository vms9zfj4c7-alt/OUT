import SwiftUI
import UIKit

/// Modèle précalculé du tableau hebdomadaire des menus de cantine (catégories non vides uniquement).
struct CantineMenuTableLayout: Equatable {
    enum RowCategory: String, CaseIterable, Identifiable {
        case starter
        case mainCourse
        case sideDish
        case dairy
        case dessert
        case notes

        var id: String { rawValue }

        var title: String {
            switch self {
            case .starter: return "Entrée"
            case .mainCourse: return "Plat"
            case .sideDish: return "Accomp."
            case .dairy: return "Laitage"
            case .dessert: return "Dessert"
            case .notes: return "Notes"
            }
        }

        var fullTitle: String {
            switch self {
            case .starter: return "Entrée"
            case .mainCourse: return "Plat principal"
            case .sideDish: return "Accompagnement"
            case .dairy: return "Laitage / Fromage"
            case .dessert: return "Dessert"
            case .notes: return "Informations"
            }
        }

        var symbolName: String {
            switch self {
            case .starter: return "leaf.fill"
            case .mainCourse: return "fork.knife"
            case .sideDish: return "carrot.fill"
            case .dairy: return "cup.and.saucer.fill"
            case .dessert: return "birthday.cake.fill"
            case .notes: return "info.circle.fill"
            }
        }

        var accentColor: Color {
            switch self {
            case .starter: return .green
            case .mainCourse: return .orange
            case .sideDish: return .teal
            case .dairy: return .blue
            case .dessert: return .pink
            case .notes: return .indigo
            }
        }

        func text(in day: CantineDayMenu) -> String? {
            let raw: String?
            switch self {
            case .starter: raw = day.starter
            case .mainCourse: raw = day.mainCourse
            case .sideDish: raw = day.sideDish
            case .dairy: raw = day.dairyOrCheese
            case .dessert: raw = day.dessert
            case .notes: raw = day.extraNotes
            }
            guard let cleaned = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !cleaned.isEmpty,
                  cleaned.lowercased() != "null",
                  cleaned != "-" else {
                return nil
            }
            return cleaned
        }
    }

    struct DayColumn: Identifiable, Equatable {
        let id: String
        let day: CantineDayMenu
        let headerTitle: String
        let periodLabel: String?
    }

    let columns: [DayColumn]
    let visibleCategories: [RowCategory]
    let focusDayID: String?

    private static let shortHeaderFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateFormat = "E d MMM"
        return f
    }()

    static func build(from result: CantineMenuResult) -> CantineMenuTableLayout? {
        guard !result.days.isEmpty else { return nil }

        // Tri chronologique doux quand les dates ISO sont disponibles.
        let indexed = Array(result.days.enumerated())
        let sortedDays = indexed.sorted { lhs, rhs in
            let lDate = lhs.element.resolvedDate
            let rDate = rhs.element.resolvedDate
            switch (lDate, rDate) {
            case let (l?, r?):
                if l != r { return l < r }
                let lp = periodRank(lhs.element.mealPeriod)
                let rp = periodRank(rhs.element.mealPeriod)
                if lp != rp { return lp < rp }
                return lhs.offset < rhs.offset
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                return lhs.offset < rhs.offset
            }
        }.map(\.element)

        let normalizedPeriods = Set(sortedDays.map { normalizePeriod($0.mealPeriod) })
        let showPeriodOnAll = normalizedPeriods.count > 1

        let columns: [DayColumn] = sortedDays.map { day in
            let header: String = {
                if let resolved = day.resolvedDate {
                    return shortHeaderFormatter.string(from: resolved)
                        .replacingOccurrences(of: ".", with: "")
                        .capitalized
                }
                return day.dayLabel
            }()

            let normPeriod = normalizePeriod(day.mealPeriod)
            let isDefaultLunch = (normPeriod == "dejeuner" || normPeriod == "midi" || normPeriod.isEmpty)
            let periodLabel = (showPeriodOnAll || !isDefaultLunch) ? day.mealPeriod : nil

            return DayColumn(
                id: day.id,
                day: day,
                headerTitle: header,
                periodLabel: periodLabel
            )
        }

        // Ne conserve que les catégories ayant au moins une valeur réelle (aucune ligne morte).
        let visibleCategories = RowCategory.allCases.filter { category in
            if category == .mainCourse { return true }
            return sortedDays.contains { category.text(in: $0) != nil }
        }

        let focusID = sortedDays.first(where: \.isToday)?.id
            ?? sortedDays.first(where: \.isTomorrow)?.id
            ?? sortedDays.first(where: \.matchedLastMeal)?.id
            ?? sortedDays.first?.id

        return CantineMenuTableLayout(
            columns: columns,
            visibleCategories: visibleCategories,
            focusDayID: focusID
        )
    }

    private static func normalizePeriod(_ raw: String) -> String {
        raw
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "fr_FR"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    private static func periodRank(_ raw: String) -> Int {
        let p = normalizePeriod(raw)
        if p.contains("matin") { return 0 }
        if p.contains("soir") || p.contains("diner") { return 2 }
        return 1
    }
}

private struct CantineRowHeightKey: PreferenceKey {
    static var defaultValue: [Int: CGFloat] = [:]

    static func reduce(value: inout [Int: CGFloat], nextValue: () -> [Int: CGFloat]) {
        for (row, height) in nextValue() {
            value[row] = max(value[row] ?? 0, height)
        }
    }
}

/// Tableau structuré et optimisé des menus de cantine (catégories épinglées à gauche, jours alignés).
struct CantineMenuTableView: View {
    let layout: CantineMenuTableLayout
    let onSelectDay: (CantineDayMenu) -> Void

    @State private var measuredWidth: CGFloat = 350
    @State private var rowHeights: [Int: CGFloat] = [:]

    private let categoryColumnWidth: CGFloat = 78

    private func dayColumnWidth(for totalWidth: CGFloat) -> CGFloat {
        let count = max(1, layout.columns.count)
        let available = max(180, totalWidth - categoryColumnWidth)
        return max(130, available / CGFloat(count))
    }

    var body: some View {
        let colWidth = dayColumnWidth(for: measuredWidth)
        let daysTotalWidth = colWidth * CGFloat(max(1, layout.columns.count))
        let needsScroll = daysTotalWidth > (measuredWidth - categoryColumnWidth + 1)

        HStack(alignment: .top, spacing: 0) {
            pinnedCategoryColumn
                .frame(width: categoryColumnWidth)
                .overlay(alignment: .trailing) {
                    Rectangle()
                        .fill(Color.primary.opacity(0.08))
                        .frame(width: 0.5)
                }

            ScrollViewReader { scrollProxy in
                ScrollView(.horizontal, showsIndicators: needsScroll) {
                    daysMatrix(dayWidth: colWidth)
                        .frame(width: daysTotalWidth)
                }
                .onAppear {
                    scrollToFocusDay(proxy: scrollProxy, animated: false)
                }
                .onChange(of: layout.focusDayID) { _ in
                    scrollToFocusDay(proxy: scrollProxy, animated: true)
                }
            }
        }
        .onPreferenceChange(CantineRowHeightKey.self) { measured in
            if measured != rowHeights {
                rowHeights = measured
            }
        }
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear {
                        if geo.size.width > 10 && abs(measuredWidth - geo.size.width) > 1 {
                            measuredWidth = geo.size.width
                        }
                    }
                    .onChange(of: geo.size.width) { newWidth in
                        if newWidth > 10 && abs(measuredWidth - newWidth) > 1 {
                            measuredWidth = newWidth
                        }
                    }
            }
        )
        .appleGroupedCard(cornerRadius: 16)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var pinnedCategoryColumn: some View {
        VStack(spacing: 0) {
            Text("Menu")
                .font(.caption.weight(.bold))
                .foregroundColor(.secondary)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .frame(width: categoryColumnWidth, height: rowHeights[0], alignment: .leading)
                .frame(minHeight: 44)
                .background(Color(uiColor: .tertiarySystemGroupedBackground).opacity(0.55))

            Divider().opacity(0.6)

            ForEach(Array(layout.visibleCategories.enumerated()), id: \.element.id) { index, category in
                let rowIndex = index + 1
                HStack(spacing: 5) {
                    Image(systemName: category.symbolName)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(category.accentColor)
                        .frame(width: 12)

                    Text(category.title)
                        .font(.caption.weight(.semibold))
                        .foregroundColor(category == .mainCourse ? .primary : .secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .padding(.horizontal, 7)
                .frame(width: categoryColumnWidth, height: rowHeights[rowIndex], alignment: .leading)
                .frame(minHeight: 32)
                .background(category == .mainCourse ? Color.orange.opacity(0.04) : Color.clear)

                if index < layout.visibleCategories.count - 1 {
                    Divider().opacity(0.45)
                }
            }
        }
    }

    private func daysMatrix(dayWidth: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            // Fonds de colonnes continus + séparateurs verticaux fins
            HStack(spacing: 0) {
                ForEach(layout.columns) { col in
                    columnBackground(for: col.day)
                        .frame(width: dayWidth)
                }
            }

            Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                // Ligne 0 : en-têtes des jours
                GridRow {
                    ForEach(layout.columns) { col in
                        Button {
                            AppHaptics.selection()
                            onSelectDay(col.day)
                        } label: {
                            dayHeaderCell(col, width: dayWidth)
                                .background(rowHeightReporter(row: 0))
                                .frame(width: dayWidth, alignment: .topLeading)
                                .frame(minHeight: rowHeights[0], alignment: .topLeading)
                                .background(
                                    col.day.isToday
                                        ? Color.orange.opacity(0.10)
                                        : Color(uiColor: .tertiarySystemGroupedBackground).opacity(0.55)
                                )
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(col.id)
                    }
                }

                Divider().opacity(0.6)

                // Lignes 1...N : catégories de plats
                ForEach(Array(layout.visibleCategories.enumerated()), id: \.element.id) { index, category in
                    let rowIndex = index + 1
                    GridRow {
                        ForEach(layout.columns) { col in
                            Button {
                                AppHaptics.selection()
                                onSelectDay(col.day)
                            } label: {
                                dishCell(day: col.day, category: category, width: dayWidth)
                                    .background(rowHeightReporter(row: rowIndex))
                                    .frame(width: dayWidth, alignment: .topLeading)
                                    .frame(minHeight: rowHeights[rowIndex], alignment: .topLeading)
                                    .background(category == .mainCourse ? Color.orange.opacity(0.035) : Color.clear)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if index < layout.visibleCategories.count - 1 {
                        Divider().opacity(0.45)
                    }
                }
            }
        }
    }

    private func columnBackground(for day: CantineDayMenu) -> some View {
        Rectangle()
            .fill(
                day.isToday
                    ? Color.orange.opacity(0.065)
                    : (day.isTomorrow ? Color.teal.opacity(0.03) : (day.matchedLastMeal ? Color.indigo.opacity(0.04) : Color.clear))
            )
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(Color.primary.opacity(0.07))
                    .frame(width: 0.5)
            }
    }

    private func dayHeaderCell(_ col: CantineMenuTableLayout.DayColumn, width: CGFloat) -> some View {
        let day = col.day
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(col.headerTitle)
                    .font(.caption.weight(.bold))
                    .foregroundColor(day.isToday ? .orange : .primary)
                    .lineLimit(1)

                Spacer(minLength: 2)

                if let period = col.periodLabel, !period.isEmpty {
                    Text(period)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }

            if day.isToday {
                badgePill("Aujourd'hui", color: .orange)
            } else if day.isTomorrow {
                badgePill("Demain", color: .teal)
            } else if day.matchedLastMeal {
                badgePill("Dernier repas", color: .indigo)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .frame(width: width, alignment: .topLeading)
        .frame(minHeight: 44, alignment: .topLeading)
    }

    private func dishCell(
        day: CantineDayMenu,
        category: CantineMenuTableLayout.RowCategory,
        width: CGFloat
    ) -> some View {
        let value = category.text(in: day)
        return Group {
            if let value {
                Text(value)
                    .font(category == .mainCourse ? .caption.weight(.semibold) : .caption)
                    .foregroundColor(category == .notes ? .indigo : .primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
            } else {
                Text("—")
                    .font(.caption)
                    .foregroundColor(.secondary.opacity(0.6))
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .frame(width: width, alignment: .topLeading)
        .frame(minHeight: 32, alignment: .topLeading)
    }

    private func badgePill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .bold))
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(color.opacity(0.16), in: Capsule())
            .foregroundColor(color)
            .lineLimit(1)
    }

    private func rowHeightReporter(row: Int) -> some View {
        GeometryReader { geo in
            Color.clear
                .preference(key: CantineRowHeightKey.self, value: [row: geo.size.height])
        }
    }

    private func scrollToFocusDay(proxy: ScrollViewProxy, animated: Bool) {
        guard let focusID = layout.focusDayID else { return }
        DispatchQueue.main.async {
            if animated {
                withAnimation(AppleMotion.fluidSpring) {
                    proxy.scrollTo(focusID, anchor: .center)
                }
            } else {
                proxy.scrollTo(focusID, anchor: .center)
            }
        }
    }
}

/// Fiche complète d'un jour de cantine ouverte au clic sur une colonne du tableau.
struct CantineDayDetailSheet: View {
    let day: CantineDayMenu
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 8) {
                        Text(day.dayLabel)
                            .font(.headline)

                        Spacer()

                        if day.isToday {
                            statusTag("Aujourd'hui", color: .orange)
                        } else if day.isTomorrow {
                            statusTag("Demain", color: .teal)
                        }
                        if day.matchedLastMeal {
                            statusTag("Dernier repas", color: .indigo)
                        }
                    }

                    Label(day.mealPeriod, systemImage: "clock")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }

                Section("Composition du repas") {
                    ForEach(CantineMenuTableLayout.RowCategory.allCases) { category in
                        if let text = category.text(in: day) {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: category.symbolName)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(category.accentColor)
                                    .frame(width: 22)
                                    .padding(.top, 2)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(category.fullTitle)
                                        .font(.caption.weight(.medium))
                                        .foregroundColor(.secondary)
                                    Text(text)
                                        .font(category == .mainCourse ? .body.weight(.semibold) : .subheadline)
                                        .foregroundColor(.primary)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }

                Section {
                    ShareLink(item: day.plainShareText) {
                        Label("Partager ce menu", systemImage: "square.and.arrow.up")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Menu du jour")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fermer") {
                        dismiss()
                    }
                }
            }
        }
    }

    private func statusTag(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.bold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.16), in: Capsule())
            .foregroundColor(color)
    }
}
