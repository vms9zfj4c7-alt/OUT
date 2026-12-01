import SwiftUI
import UIKit

/// Bloc de cours ou d'événement prépositionné dans la grille horaire d'une journée.
struct CalendarTableTimedBlock: Identifiable, Equatable {
    let id: String
    let event: CalendarUnifiedEvent
    let startMinute: Int
    let endMinute: Int
    let laneIndex: Int
    let laneCount: Int
    let isConflict: Bool

    var durationMinutes: Int {
        max(15, endMinute - startMinute)
    }
}

/// Colonne d'une journée dans le tableau hebdomadaire du calendrier.
struct CalendarTableDayColumn: Identifiable, Equatable {
    let id: Date
    let date: Date
    let shortWeekday: String
    let dayNumber: String
    let isToday: Bool
    let isWeekend: Bool
    let allDayEvents: [CalendarUnifiedEvent]
    let timedBlocks: [CalendarTableTimedBlock]
}

/// Modèle précalculé (O(N)) et immuable du tableau hebdomadaire pour un rendu sans allocations pendant le défilement.
struct CalendarWeekTableLayout: Equatable {
    let weekStart: Date
    let weekTitle: String
    let weekNumberLabel: String
    let isCurrentWeek: Bool
    let showingWeekend: Bool
    let hasWeekendEvents: Bool
    let startHour: Int
    let endHour: Int
    let days: [CalendarTableDayColumn]
    let maxAllDayRows: Int
    let isEmptyWeek: Bool

    static let empty = CalendarWeekTableLayout.build(
        for: Date(),
        events: [],
        conflictEventIDs: [],
        weekendPreference: nil
    )

    static let mondayCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.locale = Locale(identifier: "fr_FR")
        cal.firstWeekday = 2 // Lundi
        cal.minimumDaysInFirstWeek = 4
        return cal
    }()

    private static let weekdayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateFormat = "EEE"
        return f
    }()

    private static let dayNumberFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateFormat = "d"
        return f
    }()

    private static let rangeShortDayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateFormat = "d"
        return f
    }()

    private static let rangeDayMonthFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateFormat = "d MMM"
        return f
    }()

    private struct RawTimedItem {
        let event: CalendarUnifiedEvent
        let startMinute: Int
        let endMinute: Int
        let visualEndMinute: Int
        let isConflict: Bool
    }

    static func build(
        for referenceDate: Date,
        events: [CalendarUnifiedEvent],
        conflictEventIDs: Set<String>,
        weekendPreference: Bool?,
        now: Date = Date()
    ) -> CalendarWeekTableLayout {
        let cal = mondayCalendar
        let weekInterval = cal.dateInterval(of: .weekOfYear, for: referenceDate)
        let weekStart = cal.startOfDay(for: weekInterval?.start ?? referenceDate)
        let fullWeekEnd = cal.date(byAdding: .day, value: 7, to: weekStart) ?? weekStart.addingTimeInterval(7 * 86_400)

        let weekNumber = cal.component(.weekOfYear, from: weekStart)
        let weekNumberLabel = "Sem. \(weekNumber)"
        let currentWeekStart = cal.startOfDay(
            for: cal.dateInterval(of: .weekOfYear, for: now)?.start ?? now
        )
        let isCurrentWeek = cal.isDate(weekStart, inSameDayAs: currentWeekStart)

        let weekCandidates = events.filter { ev in
            ev.startDate < fullWeekEnd && ev.endDate > weekStart
        }

        // Pré-classement des 7 jours de la semaine pour détecter la présence d'événements le week-end.
        var allDayByDay = Array(repeating: [CalendarUnifiedEvent](), count: 7)
        var rawTimedByDay = Array(repeating: [RawTimedItem](), count: 7)

        for dayOffset in 0..<7 {
            guard let dayStart = cal.date(byAdding: .day, value: dayOffset, to: weekStart),
                  let dayEnd = cal.date(byAdding: .day, value: 1, to: dayStart) else {
                continue
            }

            for ev in weekCandidates where ev.startDate < dayEnd && ev.endDate > dayStart {
                let effectiveStart = max(ev.startDate, dayStart)
                let effectiveEnd = min(ev.endDate, dayEnd)
                let clippedDuration = effectiveEnd.timeIntervalSince(effectiveStart)

                if ev.isAllDay || clippedDuration >= 23 * 3600 {
                    allDayByDay[dayOffset].append(ev)
                    continue
                }

                let startMin = minuteOfDay(effectiveStart, relativeTo: dayStart, calendar: cal)
                let rawEndMin = minuteOfDay(effectiveEnd, relativeTo: dayStart, calendar: cal)
                let endMin = max(startMin + 15, min(1440, rawEndMin))
                let visualEndMin = max(startMin + 22, endMin)

                rawTimedByDay[dayOffset].append(
                    RawTimedItem(
                        event: ev,
                        startMinute: startMin,
                        endMinute: endMin,
                        visualEndMinute: min(1440, visualEndMin),
                        isConflict: conflictEventIDs.contains(ev.id)
                    )
                )
            }
        }

        let hasWeekendEvents = !allDayByDay[5].isEmpty
            || !allDayByDay[6].isEmpty
            || !rawTimedByDay[5].isEmpty
            || !rawTimedByDay[6].isEmpty

        let selectedIsWeekend: Bool = {
            let wd = cal.component(.weekday, from: referenceDate)
            return wd == 1 || wd == 7
        }()

        let showingWeekend = weekendPreference ?? (hasWeekendEvents || selectedIsWeekend)
        let visibleDayCount = showingWeekend ? 7 : 5

        // Calcul dynamique de la plage horaire sur les jours visibles.
        var earliestMinute = Int.max
        var latestMinute = Int.min
        var totalTimed = 0
        var totalAllDay = 0

        for dayOffset in 0..<visibleDayCount {
            totalAllDay += allDayByDay[dayOffset].count
            for item in rawTimedByDay[dayOffset] {
                totalTimed += 1
                earliestMinute = min(earliestMinute, item.startMinute)
                latestMinute = max(latestMinute, item.endMinute)
            }
        }

        let startHour: Int
        let endHour: Int
        if totalTimed > 0 {
            let earliestHour = max(0, min(23, earliestMinute / 60))
            let latestHour = max(1, min(24, (latestMinute + 59) / 60))
            if earliestHour >= 12 {
                startHour = max(0, earliestHour - 1)
                endHour = min(24, max(startHour + 4, latestHour))
            } else {
                startHour = min(8, earliestHour)
                endHour = min(24, max(17, latestHour))
            }
        } else {
            startHour = 8
            endHour = 17
        }

        var columns: [CalendarTableDayColumn] = []
        var maxAllDayRows = 0

        for dayOffset in 0..<visibleDayCount {
            guard let dayStart = cal.date(byAdding: .day, value: dayOffset, to: weekStart) else { continue }
            let allDay = allDayByDay[dayOffset]
            maxAllDayRows = max(maxAllDayRows, min(allDay.count, 2))
            let packed = packTimedItems(rawTimedByDay[dayOffset], dayStart: dayStart)

            let rawWeekday = weekdayFormatter.string(from: dayStart)
                .replacingOccurrences(of: ".", with: "")
                .capitalized
            let dayNum = dayNumberFormatter.string(from: dayStart)

            columns.append(
                CalendarTableDayColumn(
                    id: dayStart,
                    date: dayStart,
                    shortWeekday: rawWeekday,
                    dayNumber: dayNum,
                    isToday: cal.isDate(dayStart, inSameDayAs: now),
                    isWeekend: dayOffset >= 5,
                    allDayEvents: allDay,
                    timedBlocks: packed
                )
            )
        }

        let lastVisibleDay = columns.last?.date ?? weekStart
        let sameMonth = cal.component(.month, from: weekStart) == cal.component(.month, from: lastVisibleDay)
        let weekTitle: String = {
            if sameMonth {
                return "\(rangeShortDayFormatter.string(from: weekStart)) – \(rangeDayMonthFormatter.string(from: lastVisibleDay))"
            }
            return "\(rangeDayMonthFormatter.string(from: weekStart)) – \(rangeDayMonthFormatter.string(from: lastVisibleDay))"
        }()

        return CalendarWeekTableLayout(
            weekStart: weekStart,
            weekTitle: weekTitle,
            weekNumberLabel: weekNumberLabel,
            isCurrentWeek: isCurrentWeek,
            showingWeekend: showingWeekend,
            hasWeekendEvents: hasWeekendEvents,
            startHour: startHour,
            endHour: endHour,
            days: columns,
            maxAllDayRows: maxAllDayRows,
            isEmptyWeek: (totalTimed == 0 && totalAllDay == 0)
        )
    }

    private static func minuteOfDay(_ date: Date, relativeTo dayStart: Date, calendar: Calendar) -> Int {
        let diff = Int(round(date.timeIntervalSince(dayStart) / 60.0))
        return max(0, min(1440, diff))
    }

    /// Regroupe les cours chevauchants en grappes connexes puis attribue des sous-colonnes sans collision.
    private static func packTimedItems(_ items: [RawTimedItem], dayStart: Date) -> [CalendarTableTimedBlock] {
        guard !items.isEmpty else { return [] }

        let sorted = items.sorted { lhs, rhs in
            if lhs.startMinute != rhs.startMinute {
                return lhs.startMinute < rhs.startMinute
            }
            if lhs.visualEndMinute != rhs.visualEndMinute {
                return lhs.visualEndMinute > rhs.visualEndMinute
            }
            return lhs.event.id < rhs.event.id
        }

        var result: [CalendarTableTimedBlock] = []
        result.reserveCapacity(sorted.count)

        var cluster: [RawTimedItem] = []
        var clusterMaxEnd = 0

        func flushCluster() {
            guard !cluster.isEmpty else { return }
            var laneEnds: [Int] = []
            var assigned: [(item: RawTimedItem, lane: Int)] = []
            assigned.reserveCapacity(cluster.count)

            for item in cluster {
                if let reusableLane = laneEnds.firstIndex(where: { $0 <= item.startMinute }) {
                    laneEnds[reusableLane] = item.visualEndMinute
                    assigned.append((item, reusableLane))
                } else {
                    let newLane = laneEnds.count
                    laneEnds.append(item.visualEndMinute)
                    assigned.append((item, newLane))
                }
            }

            let laneCount = max(1, laneEnds.count)
            let dayStamp = Int(dayStart.timeIntervalSince1970)

            for entry in assigned {
                result.append(
                    CalendarTableTimedBlock(
                        id: "\(dayStamp)-\(entry.item.event.id)",
                        event: entry.item.event,
                        startMinute: entry.item.startMinute,
                        endMinute: entry.item.endMinute,
                        laneIndex: entry.lane,
                        laneCount: laneCount,
                        isConflict: entry.item.isConflict
                    )
                )
            }
            cluster.removeAll(keepingCapacity: true)
        }

        for item in sorted {
            if cluster.isEmpty {
                cluster.append(item)
                clusterMaxEnd = item.visualEndMinute
            } else if item.startMinute < clusterMaxEnd {
                cluster.append(item)
                clusterMaxEnd = max(clusterMaxEnd, item.visualEndMinute)
            } else {
                flushCluster()
                cluster.append(item)
                clusterMaxEnd = item.visualEndMinute
            }
        }
        flushCluster()

        return result
    }
}

/// Vue tableau hebdomadaire simple, lisible et optimisée pour Pronote, MBN, iCal et Calendrier iPhone.
struct CalendarWeekTableView: View {
    let layout: CalendarWeekTableLayout
    let selectedDate: Date
    let hasAnySourceConfigured: Bool
    let onShiftWeek: (Int) -> Void
    let onJumpToToday: () -> Void
    let onToggleWeekend: () -> Void
    let onSelectDay: (Date) -> Void
    let onSelectEvent: (CalendarUnifiedEvent) -> Void
    let onOpenServices: () -> Void
    let onCreateEvent: () -> Void

    @State private var measuredWidth: CGFloat = 350

    private let timeColumnWidth: CGFloat = 38
    private let headerHeight: CGFloat = 42
    private let hourHeight: CGFloat = 44

    private var allDayStripHeight: CGFloat {
        guard layout.maxAllDayRows > 0 else { return 0 }
        return CGFloat(layout.maxAllDayRows) * 20 + 8
    }

    private var hourCount: Int {
        max(1, layout.endHour - layout.startHour)
    }

    private var hourlyGridHeight: CGFloat {
        CGFloat(hourCount) * hourHeight
    }

    private var totalGridHeight: CGFloat {
        headerHeight + allDayStripHeight + hourlyGridHeight
    }

    private func dayColumnWidth(for totalWidth: CGFloat) -> CGFloat {
        let count = max(1, layout.days.count)
        let available = max(200, totalWidth - timeColumnWidth)
        let minWidth: CGFloat = count <= 5 ? 58 : 64
        return max(minWidth, available / CGFloat(count))
    }

    var body: some View {
        VStack(spacing: 0) {
            navigationBar
            Divider().opacity(0.6)
            scheduleMatrix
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

    private var navigationBar: some View {
        HStack(spacing: 8) {
            Button {
                onShiftWeek(-1)
            } label: {
                Image(systemName: "chevron.left")
                    .font(.caption.weight(.bold))
                    .frame(width: 30, height: 30)
                    .background(Color(uiColor: .tertiarySystemFill), in: Circle())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityLabel("Semaine précédente")

            VStack(alignment: .leading, spacing: 1) {
                Text(layout.weekTitle)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                Text(layout.weekNumberLabel)
                    .font(.caption2.weight(.medium))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            if !layout.isCurrentWeek {
                Button("Aujourd'hui") {
                    onJumpToToday()
                }
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color.red.opacity(0.14), in: Capsule())
                .foregroundColor(.red)
                .buttonStyle(.plain)
                .fixedSize()
            }

            Button {
                onToggleWeekend()
            } label: {
                HStack(spacing: 3) {
                    Text(layout.showingWeekend ? "7j" : "5j")
                    if !layout.showingWeekend && layout.hasWeekendEvents {
                        Circle()
                            .fill(Color.orange)
                            .frame(width: 5, height: 5)
                    }
                }
                .font(.caption2.weight(.semibold).monospacedDigit())
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                .foregroundColor(.primary)
            }
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityLabel(layout.showingWeekend ? "Afficher 5 jours" : "Afficher 7 jours")

            Button {
                onShiftWeek(1)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .frame(width: 30, height: 30)
                    .background(Color(uiColor: .tertiarySystemFill), in: Circle())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityLabel("Semaine suivante")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private var scheduleMatrix: some View {
        let colWidth = dayColumnWidth(for: measuredWidth)
        let daysTotalWidth = colWidth * CGFloat(max(1, layout.days.count))
        let needsScroll = daysTotalWidth > (measuredWidth - timeColumnWidth + 1)

        return HStack(alignment: .top, spacing: 0) {
            timeRulerColumn
                .frame(width: timeColumnWidth, height: totalGridHeight)

            ScrollView(.horizontal, showsIndicators: needsScroll) {
                dayColumnsContent(colWidth: colWidth, totalWidth: daysTotalWidth)
                    .frame(width: daysTotalWidth, height: totalGridHeight)
            }
        }
    }

    private var timeRulerColumn: some View {
        VStack(spacing: 0) {
            Color(uiColor: .tertiarySystemGroupedBackground).opacity(0.45)
                .frame(height: headerHeight)
                .overlay(alignment: .bottom) {
                    Divider().opacity(0.5)
                }

            if allDayStripHeight > 0 {
                Text("Jour")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundColor(.secondary)
                    .frame(width: timeColumnWidth, height: allDayStripHeight)
                    .overlay(alignment: .bottom) {
                        Divider().opacity(0.45)
                    }
            }

            ZStack(alignment: .topTrailing) {
                ForEach(0..<hourCount, id: \.self) { offset in
                    let hour = layout.startHour + offset
                    Text(String(format: "%02dh", hour))
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundColor(.secondary)
                        .padding(.trailing, 5)
                        .offset(y: CGFloat(offset) * hourHeight + (offset == 0 ? 2 : -6))
                }
            }
            .frame(width: timeColumnWidth, height: hourlyGridHeight, alignment: .topTrailing)
        }
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(width: 0.5)
        }
    }

    private func dayColumnsContent(colWidth: CGFloat, totalWidth: CGFloat) -> some View {
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                dayHeadersRow(colWidth: colWidth)
                    .frame(height: headerHeight)

                if allDayStripHeight > 0 {
                    allDayRow(colWidth: colWidth)
                        .frame(height: allDayStripHeight)
                }

                hourlyGridBody(colWidth: colWidth, totalWidth: totalWidth)
                    .frame(height: hourlyGridHeight)
            }

            if layout.isEmptyWeek {
                emptyWeekOverlay
                    .padding(.top, headerHeight + allDayStripHeight)
            }
        }
    }

    private func dayHeadersRow(colWidth: CGFloat) -> some View {
        HStack(spacing: 0) {
            ForEach(layout.days) { day in
                let isSelected = CalendarWeekTableLayout.mondayCalendar.isDate(day.date, inSameDayAs: selectedDate)
                Button {
                    onSelectDay(day.date)
                } label: {
                    VStack(spacing: 2) {
                        Text(day.shortWeekday)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(day.isToday ? .red : (day.isWeekend ? .secondary : .primary.opacity(0.75)))

                        Text(day.dayNumber)
                            .font(.system(size: 12, weight: .bold).monospacedDigit())
                            .foregroundColor(day.isToday ? .white : (isSelected ? .red : .primary))
                            .frame(width: 22, height: 22)
                            .background(
                                Circle()
                                    .fill(day.isToday ? Color.red : (isSelected ? Color.red.opacity(0.14) : Color.clear))
                            )
                    }
                    .frame(width: colWidth, height: headerHeight)
                    .background(
                        day.isToday
                            ? Color.red.opacity(0.06)
                            : (isSelected ? Color.red.opacity(0.03) : Color(uiColor: .tertiarySystemGroupedBackground).opacity(0.45))
                    )
                    .overlay(alignment: .leading) {
                        Rectangle()
                            .fill(Color.primary.opacity(0.07))
                            .frame(width: 0.5)
                    }
                    .overlay(alignment: .bottom) {
                        Divider().opacity(0.5)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func allDayRow(colWidth: CGFloat) -> some View {
        HStack(spacing: 0) {
            ForEach(layout.days) { day in
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(day.allDayEvents.prefix(2)) { ev in
                        Button {
                            AppHaptics.selection()
                            onSelectEvent(ev)
                        } label: {
                            Text(ev.title)
                                .font(.system(size: 9.5, weight: .semibold))
                                .lineLimit(1)
                                .foregroundColor(ev.isCancelled ? .secondary : .primary)
                                .strikethrough(ev.isCancelled)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    (ev.isCancelled ? Color.orange : ev.source.accentColor).opacity(0.16),
                                    in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 2)
                .padding(.vertical, 3)
                .frame(width: colWidth, height: allDayStripHeight, alignment: .topLeading)
                .background(day.isToday ? Color.red.opacity(0.03) : Color.clear)
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(Color.primary.opacity(0.07))
                        .frame(width: 0.5)
                }
                .overlay(alignment: .bottom) {
                    Divider().opacity(0.45)
                }
            }
        }
    }

    private func hourlyGridBody(colWidth: CGFloat, totalWidth: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            // Lignes horizontales des heures
            ForEach(0..<hourCount, id: \.self) { offset in
                if offset > 0 {
                    Rectangle()
                        .fill(Color.primary.opacity(0.07))
                        .frame(width: totalWidth, height: 0.5)
                        .offset(y: CGFloat(offset) * hourHeight)
                }
            }

            // Colonnes de jours + cours positionnés
            HStack(spacing: 0) {
                ForEach(layout.days) { day in
                    dayColumnBody(day, colWidth: colWidth)
                        .frame(width: colWidth, height: hourlyGridHeight)
                }
            }

            if layout.isCurrentWeek {
                TimelineView(.everyMinute) { context in
                    currentTimeLineOverlay(now: context.date, colWidth: colWidth)
                }
            }
        }
    }

    private func dayColumnBody(_ day: CalendarTableDayColumn, colWidth: CGFloat) -> some View {
        let isSelected = CalendarWeekTableLayout.mondayCalendar.isDate(day.date, inSameDayAs: selectedDate)
        let startMinBoundary = layout.startHour * 60
        let totalVisibleMinutes = hourCount * 60

        return ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(
                    day.isToday
                        ? Color.red.opacity(0.035)
                        : (isSelected ? Color.primary.opacity(0.025) : Color.clear)
                )

            ForEach(day.timedBlocks) { block in
                let clampedStart = max(startMinBoundary, block.startMinute)
                let clampedEnd = min(startMinBoundary + totalVisibleMinutes, max(clampedStart + 18, block.endMinute))
                let rawTopY = CGFloat(clampedStart - startMinBoundary) / 60.0 * hourHeight + 1
                let rawH = CGFloat(clampedEnd - clampedStart) / 60.0 * hourHeight - 2
                let blockHeight = max(18, rawH)
                let topY = min(max(0, hourlyGridHeight - blockHeight), max(0, rawTopY))

                let laneWidth = (colWidth - 3) / CGFloat(max(1, block.laneCount))
                let leftX = 1.5 + laneWidth * CGFloat(block.laneIndex)
                let blockWidth = max(18, laneWidth - 1.5)

                Button {
                    AppHaptics.selection()
                    onSelectEvent(block.event)
                } label: {
                    CalendarTableBlockCard(
                        block: block,
                        width: blockWidth,
                        height: blockHeight
                    )
                }
                .buttonStyle(.plain)
                .offset(x: leftX, y: topY)
            }
        }
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(Color.primary.opacity(0.07))
                .frame(width: 0.5)
        }
    }

    @ViewBuilder
    private func currentTimeLineOverlay(now: Date, colWidth: CGFloat) -> some View {
        if let todayIdx = layout.days.firstIndex(where: \.isToday) {
            let cal = CalendarWeekTableLayout.mondayCalendar
            let comps = cal.dateComponents([.hour, .minute], from: now)
            let nowMin = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
            let startMin = layout.startHour * 60
            let endMin = layout.endHour * 60

            if nowMin >= startMin && nowMin <= endMin {
                let y = CGFloat(nowMin - startMin) / 60.0 * hourHeight
                let x = CGFloat(todayIdx) * colWidth

                HStack(spacing: 0) {
                    Circle()
                        .fill(Color.red)
                        .frame(width: 6, height: 6)
                        .offset(x: -3)
                    Rectangle()
                        .fill(Color.red)
                        .frame(width: colWidth, height: 1.5)
                }
                .offset(x: x, y: y - 3)
                .allowsHitTesting(false)
            }
        }
    }

    private var emptyWeekOverlay: some View {
        VStack(spacing: 8) {
            Text("Aucun cours ou événement cette semaine")
                .font(.caption.weight(.semibold))
                .foregroundColor(.secondary)

            HStack(spacing: 8) {
                if !hasAnySourceConfigured {
                    Button("Connecter un service") {
                        AppHaptics.selection()
                        onOpenServices()
                    }
                    .font(.caption2.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                }

                Button("Nouvel événement") {
                    AppHaptics.selection()
                    onCreateEvent()
                }
                .font(.caption2.weight(.medium))
                .buttonStyle(.bordered)
                .tint(.red)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }
}

/// Cellule d'un cours / événement à l'intérieur du tableau hebdomadaire.
private struct CalendarTableBlockCard: View {
    let block: CalendarTableTimedBlock
    let width: CGFloat
    let height: CGFloat

    private var accent: Color {
        if block.event.isCancelled { return .orange }
        if block.isConflict { return .purple }
        return block.event.source.accentColor
    }

    private var showLocation: Bool {
        height >= 34 && width >= 36 && !(block.event.location ?? "").isEmpty
    }

    private var showTimeOrStatus: Bool {
        height >= 48 && width >= 46
    }

    private var titleLineLimit: Int {
        if height >= 68 { return 3 }
        if height >= 36 { return 2 }
        return 1
    }

    var body: some View {
        let ev = block.event

        HStack(spacing: 0) {
            Rectangle()
                .fill(accent)
                .frame(width: 2.5)

            VStack(alignment: .leading, spacing: 1.5) {
                Text(ev.title)
                    .font(.system(size: width < 52 ? 9.5 : 10.5, weight: .semibold))
                    .foregroundColor(ev.isCancelled ? .secondary : .primary)
                    .strikethrough(ev.isCancelled)
                    .lineLimit(titleLineLimit)
                    .multilineTextAlignment(.leading)

                if showLocation, let loc = ev.location {
                    Text(loc)
                        .font(.system(size: 8.5, weight: .medium))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }

                if showTimeOrStatus {
                    if ev.isCancelled {
                        Text(ev.absenceReason ?? "Annulé")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundColor(.orange)
                            .lineLimit(1)
                    } else if ev.modificationKind == .modifiedOrRoomChanged {
                        Text("Modifié")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundColor(.blue)
                            .lineLimit(1)
                    } else {
                        Text(ev.shortStartTime)
                            .font(.system(size: 8.5, weight: .medium).monospacedDigit())
                            .foregroundColor(ev.isHappeningNow ? .red : .secondary)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 3)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .background(
            accent.opacity(ev.isCancelled ? 0.10 : (ev.isHappeningNow ? 0.22 : 0.14))
        )
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(
                    accent.opacity(ev.isHappeningNow ? 0.85 : 0.30),
                    lineWidth: ev.isHappeningNow ? 1.2 : 0.6
                )
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(ev.title), \(ev.formattedTimeRange)\(ev.location.map { ", \($0)" } ?? "")")
    }
}
