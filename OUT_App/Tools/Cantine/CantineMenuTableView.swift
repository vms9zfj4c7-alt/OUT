import SwiftUI
import UIKit

/// Modèle précalculé du tableau structuré des menus de cantine.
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

        /// Découpe proprement les choix multiples ("•", ";", retours ligne) pour éviter un bloc compact illisible.
        func items(in day: CantineDayMenu) -> [String] {
            guard let text = text(in: day) else { return [] }
            let normalized = text
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: " • ", with: "\n")
                .replacingOccurrences(of: "• ", with: "\n")
                .replacingOccurrences(of: " ; ", with: "\n")
                .replacingOccurrences(of: "; ", with: "\n")

            let parts = normalized
                .components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            return parts.isEmpty ? [text] : parts
        }
    }

    struct DayColumn: Identifiable, Equatable {
        let id: String
        let day: CantineDayMenu
        let shortChipTitle: String
        let headerTitle: String
        let periodLabel: String?
    }

    let columns: [DayColumn]
    let visibleCategories: [RowCategory]
    let focusDayID: String?

    private static let shortChipFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateFormat = "E d"
        return f
    }()

    private static let fullHeaderFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateFormat = "EEEE d MMMM"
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
            let chipTitle: String = {
                if let resolved = day.resolvedDate {
                    return shortChipFormatter.string(from: resolved)
                        .replacingOccurrences(of: ".", with: "")
                        .capitalized
                }
                return String(day.dayLabel.prefix(10))
            }()

            let fullTitle: String = {
                if let resolved = day.resolvedDate {
                    return fullHeaderFormatter.string(from: resolved).capitalized
                }
                return day.dayLabel
            }()

            let normPeriod = normalizePeriod(day.mealPeriod)
            let isDefaultLunch = (normPeriod == "dejeuner" || normPeriod == "midi" || normPeriod.isEmpty)
            let periodLabel = (showPeriodOnAll || !isDefaultLunch) ? day.mealPeriod : nil

            return DayColumn(
                id: day.id,
                day: day,
                shortChipTitle: chipTitle,
                headerTitle: fullTitle,
                periodLabel: periodLabel
            )
        }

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

/// Barre de filtre rapide par jour (toute la semaine ou un jour précis).
struct CantineMenuDayFilterBar: View {
    let columns: [CantineMenuTableLayout.DayColumn]
    @Binding var selectedDayID: String?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                filterPill(
                    title: "Semaine (\(columns.count))",
                    dotColor: nil,
                    isSelected: selectedDayID == nil
                ) {
                    AppHaptics.selection()
                    selectedDayID = nil
                }

                ForEach(columns) { col in
                    let dot: Color? = col.day.isToday
                        ? .orange
                        : (col.day.isTomorrow ? .teal : nil)
                    filterPill(
                        title: col.shortChipTitle,
                        dotColor: dot,
                        isSelected: selectedDayID == col.id
                    ) {
                        AppHaptics.selection()
                        selectedDayID = (selectedDayID == col.id) ? nil : col.id
                    }
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 3)
        }
    }

    private func filterPill(
        title: String,
        dotColor: Color?,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let dotColor {
                    Circle()
                        .fill(isSelected ? Color.white : dotColor)
                        .frame(width: 6, height: 6)
                }
                Text(title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(
                isSelected
                    ? Color.orange
                    : Color(uiColor: .secondarySystemGroupedBackground),
                in: Capsule()
            )
            .foregroundColor(isSelected ? .white : .primary)
            .overlay(
                Capsule()
                    .strokeBorder(
                        isSelected ? Color.clear : Color.primary.opacity(0.08),
                        lineWidth: 0.75
                    )
            )
        }
        .buttonStyle(.borderless)
    }
}

/// Tableau aéré à 2 colonnes (Catégorie | Aliments complets) pour une journée de cantine.
struct CantineDayTableCard: View {
    let column: CantineMenuTableLayout.DayColumn
    let onInspect: (CantineDayMenu) -> Void

    private var day: CantineDayMenu { column.day }

    private var activeCategories: [CantineMenuTableLayout.RowCategory] {
        CantineMenuTableLayout.RowCategory.allCases.filter { category in
            !category.items(in: day).isEmpty
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().opacity(0.6)
            rowsGrid
        }
        .appleGroupedCard(cornerRadius: 16)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    day.isToday ? Color.orange.opacity(0.55) : Color.clear,
                    lineWidth: day.isToday ? 1.25 : 0
                )
        )
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            Button {
                AppHaptics.selection()
                onInspect(day)
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(column.headerTitle)
                                .font(.subheadline.weight(.bold))
                                .foregroundColor(day.isToday ? .orange : .primary)

                            if let period = column.periodLabel, !period.isEmpty {
                                Text(period)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundColor(.secondary)
                            }
                        }

                        if day.isToday || day.isTomorrow || day.matchedLastMeal {
                            HStack(spacing: 6) {
                                if day.isToday {
                                    badgePill("Aujourd'hui", color: .orange)
                                } else if day.isTomorrow {
                                    badgePill("Demain", color: .teal)
                                }
                                if day.matchedLastMeal {
                                    badgePill("Dernier repas", color: .indigo)
                                }
                            }
                        }
                    }

                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)

            ShareLink(item: day.plainShareText) {
                Image(systemName: "square.and.arrow.up")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
                    .padding(6)
                    .background(Color(uiColor: .tertiarySystemFill), in: Circle())
            }
            .buttonStyle(.borderless)
            .fixedSize()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(
            day.isToday
                ? Color.orange.opacity(0.11)
                : (day.isTomorrow ? Color.teal.opacity(0.06) : Color(uiColor: .tertiarySystemGroupedBackground).opacity(0.55))
        )
    }

    private var rowsGrid: some View {
        let categories = activeCategories
        return VStack(spacing: 0) {
            ForEach(Array(categories.enumerated()), id: \.element.id) { index, category in
                let items = category.items(in: day)
                let isMain = (category == .mainCourse)

                Button {
                    AppHaptics.selection()
                    onInspect(day)
                } label: {
                    HStack(alignment: .top, spacing: 0) {
                        HStack(spacing: 7) {
                            Image(systemName: category.symbolName)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundColor(category.accentColor)
                                .frame(width: 15)

                            Text(category.title)
                                .font(.caption.weight(.semibold))
                                .foregroundColor(isMain ? .primary : .secondary)
                                .lineLimit(1)
                        }
                        .padding(.leading, 14)
                        .padding(.trailing, 8)
                        .padding(.vertical, 12)
                        .frame(width: 102, alignment: .leading)

                        VStack(alignment: .leading, spacing: 6) {
                            if items.count == 1, let single = items.first {
                                Text(single)
                                    .font(isMain ? .subheadline.weight(.semibold) : .footnote)
                                    .foregroundColor(category == .notes ? .indigo : .primary)
                                    .lineSpacing(2)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .multilineTextAlignment(.leading)
                            } else {
                                ForEach(Array(items.enumerated()), id: \.offset) { _, itemText in
                                    HStack(alignment: .top, spacing: 7) {
                                        Circle()
                                            .fill(category.accentColor.opacity(0.75))
                                            .frame(width: 4.5, height: 4.5)
                                            .padding(.top, isMain ? 6.5 : 5.5)

                                        Text(itemText)
                                            .font(isMain ? .subheadline.weight(.semibold) : .footnote)
                                            .foregroundColor(category == .notes ? .indigo : .primary)
                                            .lineSpacing(2)
                                            .fixedSize(horizontal: false, vertical: true)
                                            .multilineTextAlignment(.leading)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 12)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .overlay(alignment: .leading) {
                            Rectangle()
                                .fill(Color.primary.opacity(0.08))
                                .frame(width: 0.5)
                        }
                    }
                    .background(isMain ? Color.orange.opacity(0.05) : Color.clear)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)

                if index < categories.count - 1 {
                    Divider().opacity(0.45)
                }
            }
        }
    }

    private func badgePill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .bold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.16), in: Capsule())
            .foregroundColor(color)
            .lineLimit(1)
    }
}

/// Fiche complète d'un jour de cantine ouverte au clic sur une carte du tableau.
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

                Section("Composition complète du repas") {
                    ForEach(CantineMenuTableLayout.RowCategory.allCases) { category in
                        let items = category.items(in: day)
                        if !items.isEmpty {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: category.symbolName)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(category.accentColor)
                                    .frame(width: 22)
                                    .padding(.top, 2)

                                VStack(alignment: .leading, spacing: 4) {
                                    Text(category.fullTitle)
                                        .font(.caption.weight(.medium))
                                        .foregroundColor(.secondary)

                                    ForEach(Array(items.enumerated()), id: \.offset) { _, line in
                                        Text(line)
                                            .font(category == .mainCourse ? .body.weight(.semibold) : .subheadline)
                                            .foregroundColor(.primary)
                                    }
                                }
                            }
                            .padding(.vertical, 3)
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
