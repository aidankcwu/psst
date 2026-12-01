//
//  ScheduledSection.swift
//  psst
//

import SwiftUI

// Everything parked outside the session (DESIGN §6.1): Today's day items, the rest of what's
// scheduled (by day), and Later. One quiet line of counts; click one to open that group. Click a
// task to add it to the session; right-click for the rest.
struct ScheduledSection: View {
    enum Group: Hashable { case today, scheduled, later }

    let store: AppStore
    let now: Date
    @State private var open: Group?
    @Environment(\.calendar) private var calendar

    init(store: AppStore, now: Date, initiallyOpen: Group? = nil) {
        self.store = store
        self.now = now
        _open = State(initialValue: initiallyOpen)
    }

    var body: some View {
        let state = store.state
        let today = state.today(now: now, calendar: calendar)
        let upcoming = state.upcoming(now: now, calendar: calendar)
        let later = state.later
        let groups: [(group: Group, name: String, count: Int)] = [
            (.today, "Today", today.count),
            (.scheduled, "Scheduled", upcoming.reduce(0) { $0 + $1.tasks.count }),
            (.later, "Later", later.count),
        ].filter { $0.count > 0 }

        if !groups.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 16) {
                    ForEach(groups, id: \.group) { group in
                        toggle(group.group, name: group.name, count: group.count)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, Theme.gutter)
                .padding(.vertical, 6)

                switch open {
                case .today:
                    rows(today)
                case .scheduled:
                    ForEach(upcoming) { day in
                        Text(PlanDiff.day(day.day, now: now, calendar: calendar,
                                          dayStartHour: state.settings.dayStartHour).capitalizedFirst)
                            .font(Theme.small.weight(.semibold))
                            .foregroundStyle(Theme.quiet)
                            .padding(.horizontal, Theme.gutter)
                            .padding(.leading, Theme.indent)
                            .padding(.top, 6)
                            .padding(.bottom, 2)
                        rows(day.tasks)
                    }
                case .later:
                    rows(later)
                case nil:
                    EmptyView()
                }
            }
        }
    }

    private func toggle(_ group: Group, name: String, count: Int) -> some View {
        Button {
            withAnimation(Theme.motion) { open = open == group ? nil : group }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .rotationEffect(.degrees(open == group ? 90 : 0))
                Text(name)
                Text("\(count)")
                    .foregroundStyle(Theme.faint)
                    .monospacedDigit()
            }
            .font(Theme.meta)
            .foregroundStyle(open == group ? .primary : Theme.quiet)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func rows(_ tasks: [Commitment]) -> some View {
        ForEach(tasks) { task in
            ParkedTaskRow(store: store, task: task, now: now)
                .transition(.opacity)
        }
    }
}

// A task waiting outside the session. Click to add it to the end of the session (a new one if
// there's none); right-click for Tomorrow, Later and Delete.
private struct ParkedTaskRow: View {
    let store: AppStore
    let task: Commitment
    let now: Date
    @State private var hovering = false
    @Environment(\.calendar) private var calendar

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Image(systemName: hovering ? "arrow.up.circle" : "circle.dotted")
                .font(.system(size: Theme.checkbox, weight: .light))
                .foregroundStyle(hovering ? Theme.accent : Theme.faint)
                .frame(width: Theme.indent, alignment: .leading)
            Text(task.title)
                .lineLimit(2)
            Spacer(minLength: 8)
            if let when {
                Text(when)
                    .font(Theme.meta)
                    .foregroundStyle(Theme.quiet)
                    .monospacedDigit()
            }
        }
        .font(Theme.title)
        .padding(.horizontal, Theme.gutter)
        .padding(.vertical, Theme.rowPadding)
        .background {
            if hovering { RoundedRectangle(cornerRadius: Theme.corner).fill(Theme.hover).padding(.horizontal, 4) }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { withAnimation(Theme.motion) { store.addToSession(task.id) } }
        .help("Add to the session")
        .contextMenu {
            Button("Add to session") { withAnimation(Theme.motion) { store.addToSession(task.id) } }
            if !isTomorrow { Button("Tomorrow") { store.deferToTomorrow(task.id, calendar: calendar) } }
            if task.placement != .later { Button("Later") { store.moveToLater(task.id) } }
            Divider()
            Button("Delete", role: .destructive) { store.delete(task.id) }
        }
    }

    // A reminder's time; day items and Later need none, their group says it.
    private var when: String? {
        switch task.placement.schedule {
        case .at(let date): PlanDiff.time(date, calendar: calendar)
        case .whenBack(let from, _): "back " + PlanDiff.time(from, calendar: calendar)
        case .day, nil: nil
        }
    }

    private var isTomorrow: Bool {
        guard case .scheduled(.day(let day)) = task.placement else { return false }
        return calendar.logicalDayOffset(of: day, now: now, dayStartHour: store.state.settings.dayStartHour) == 1
    }
}
