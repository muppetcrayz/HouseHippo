import SwiftUI
import EventKit
import Combine

/// This boundary intentionally exposes no calendar mutation operations.
@MainActor protocol DashboardCalendarReading {
    var authorizationStatus: EKAuthorizationStatus { get }
    func requestAccess() async throws -> Bool
    func reset()
    func calendars() -> [DashboardCalendarStore.CalendarChoice]
    func items(in day: DateInterval, calendarIDs: Set<String>) -> [DashboardCalendarStore.Item]
}

@MainActor private final class AppleDashboardCalendarReader: DashboardCalendarReading {
    private lazy var events = EKEventStore()
    var authorizationStatus: EKAuthorizationStatus { EKEventStore.authorizationStatus(for: .event) }
    func requestAccess() async throws -> Bool { try await events.requestFullAccessToEvents() }
    func reset() { events.reset() }
    func calendars() -> [DashboardCalendarStore.CalendarChoice] {
        events.calendars(for: .event).map {
            .init(id: $0.calendarIdentifier, label: "\($0.title) · \($0.source.title)", sourceType: $0.source.sourceType.rawValue)
        }
    }
    func items(in day: DateInterval, calendarIDs: Set<String>) -> [DashboardCalendarStore.Item] {
        let selected = events.calendars(for: .event).filter { calendarIDs.contains($0.calendarIdentifier) }
        // Never pass nil calendars: that would search every calendar.
        guard !selected.isEmpty else { return [] }
        let predicate = events.predicateForEvents(withStart: day.start, end: day.end, calendars: selected)
        return events.events(matching: predicate).map {
            .init(id: ($0.eventIdentifier ?? $0.calendarItemIdentifier) + ":" + String($0.startDate.timeIntervalSince1970),
                  calendarID: $0.calendar.calendarIdentifier, title: $0.title ?? "Untitled event",
                  start: $0.startDate, end: $0.endDate, allDay: $0.isAllDay, canceled: $0.status == .canceled)
        }
    }
}

/// Calendar access is deliberately confined to reads. No EventKit objects reach the UI.
@MainActor final class DashboardCalendarStore: ObservableObject {
    enum Scope { case today, upcomingWeek }
    let scope: Scope
    func window(at now: Date, calendar: Calendar = .current) -> DateInterval? {
        guard let day = calendar.dateInterval(of: .day, for: now) else { return nil }
        if scope == .today { return day }
        guard let end = calendar.date(byAdding: .day, value: 7, to: day.end) else { return nil }
        return DateInterval(start: day.end, end: end)
    }
    struct CalendarChoice: Identifiable {
        let id: String
        let label: String
        var sourceType: Int = -1
    }
    struct Item: Identifiable {
        let id: String
        let calendarID: String
        let title: String
        let start: Date
        let end: Date
        let allDay: Bool
        var canceled = false
    }
    @Published private(set) var choices: [CalendarChoice] = []
    @Published private(set) var items: [Item] = []
    @Published private(set) var authorized = false
    @Published private(set) var message: String?
    @Published private(set) var requesting = false
    @Published var sageID: String { didSet { guard !restoringSelections else { return }; defaults.set(sageID, forKey: Self.sageKey); refresh() } }
    @Published var danID: String { didSet { guard !restoringSelections else { return }; defaults.set(danID, forKey: Self.danKey); refresh() } }
    private static let sageKey = "househippo.calendar.sage"
    private static let danKey = "househippo.calendar.dan"
    private var restoringSelections = false
    private let defaults: UserDefaults
    private let reader: DashboardCalendarReading

    init(defaults: UserDefaults = HouseHippoRuntime.defaults, reader: DashboardCalendarReading? = nil, scope: Scope = .today) {
        self.scope = scope
        self.reader = reader ?? AppleDashboardCalendarReader()
        self.defaults = defaults
        // Retain the device's existing IDs; never resolve selections from shared labels.
        sageID = defaults.string(forKey: Self.sageKey) ?? ""
        danID = defaults.string(forKey: Self.danKey) ?? ""
    }
    func reload(at now: Date = Date(), calendar: Calendar = .current) {
        guard !HouseHippoRuntime.isUITesting, reader.authorizationStatus == .fullAccess else { refresh(at: now, calendar: calendar); return }
        reader.reset()
        refresh(at: now, calendar: calendar)
    }
    func connect() async {
        guard !HouseHippoRuntime.isUITesting, !requesting else { return }
        requesting = true
        defer { requesting = false }
        do {
            let granted = try await reader.requestAccess()
            if granted { reader.reset() }
            refresh()
        } catch {
            refresh()
            message = error.localizedDescription
        }
    }
    func refresh(at now: Date = Date(), calendar: Calendar = .current) {
        // Dashboard and Review have separate readers but share this device's choices.
        restoringSelections = true
        let savedSage = defaults.string(forKey: Self.sageKey) ?? ""
        let savedDan = defaults.string(forKey: Self.danKey) ?? ""
        if sageID != savedSage { sageID = savedSage }
        if danID != savedDan { danID = savedDan }
        restoringSelections = false
        items = []
        choices = []
        guard !HouseHippoRuntime.isUITesting else { return }
        authorized = reader.authorizationStatus == .fullAccess
        guard authorized else {
            let status = reader.authorizationStatus
            message = status == .denied || status == .restricted
                ? "Calendar access is unavailable. Allow access in system Settings to show calendar events."
                : "Connect Apple Calendar to show household events."
            return
        }
        message = nil
        choices = reader.calendars().sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
        let ids = Set([sageID, danID].filter { !$0.isEmpty })
            .intersection(Set(choices.map(\.id)))
        guard !ids.isEmpty, let day = window(at: now, calendar: calendar) else { return }
        items = reader.items(in: day, calendarIDs: ids).filter {
            ids.contains($0.calendarID) && !$0.canceled && $0.start < day.end && $0.end > day.start
                && $0.title.trimmingCharacters(in: .whitespacesAndNewlines).localizedCaseInsensitiveCompare("Buffer time") != .orderedSame
                && $0.title.range(of: "travel time", options: .caseInsensitive) == nil
                && $0.title.range(of: "travel back", options: .caseInsensitive) == nil
        }.sorted {
            if scope == .upcomingWeek {
                let firstDay = calendar.startOfDay(for: max($0.start, day.start))
                let secondDay = calendar.startOfDay(for: max($1.start, day.start))
                if firstDay != secondDay { return firstDay < secondDay }
            }
            if $0.allDay != $1.allDay { return $0.allDay }
            if $0.start != $1.start { return $0.start < $1.start }
            return $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
    }
}

struct DashboardCalendar: View {
    @Environment(\.hippoTheme) private var theme
    @ObservedObject var calendar: DashboardCalendarStore
    @Environment(\.scenePhase) private var scenePhase
    let now: Date
    @State private var showingSettings = false
    private var upcoming: Bool { calendar.scope == .upcomingWeek }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(upcoming ? "Next Week's Calendars" : "Today's Calendars", systemImage: "calendar").font(.title3.bold())
                Spacer()
                if upcoming { Button("Calendars", systemImage: "gearshape") { showingSettings = true }.buttonStyle(.bordered) }
            }
            if upcoming, let window = calendar.window(at: now) {
                Text("\(window.start.formatted(date: .abbreviated, time: .omitted)) – \(window.end.addingTimeInterval(-1).formatted(date: .abbreviated, time: .omitted)) · Next 7 days, starting tomorrow")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !calendar.authorized {
                Text(calendar.message ?? "Connect your calendars.").font(.callout).foregroundStyle(.secondary)
                Text("Apple requires Full Access to read events. HouseHippo only displays them and never changes your calendars.").font(.caption).foregroundStyle(.secondary)
                Text(upcoming ? "Use Calendars above to connect and choose a calendar for each person." : "Open Settings → Calendars to connect your calendars.").font(.caption).foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 12)], alignment: .leading, spacing: 12) {
                    personCard(Reminder.Owner.me.displayName, id: calendar.sageID, accent: theme.accent)
                    personCard(Reminder.Owner.husband.displayName, id: calendar.danID, accent: .indigo)
                }
            }
        }
        .task { calendar.refresh(at: now) }
        .onChange(of: now) { _, value in calendar.refresh(at: value) }
        .onChange(of: scenePhase) { _, phase in if phase == .active { calendar.refresh(at: Date()) } }
        .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in calendar.refresh(at: Date()) }
        .sheet(isPresented: $showingSettings) { DashboardCalendarSettings(calendar: calendar) }
    }
    private func eventDay(_ item: DashboardCalendarStore.Item) -> Date {
        Calendar.current.startOfDay(for: max(item.start, calendar.window(at: now)?.start ?? now))
    }
    private func weeklyDateLabel(_ item: DashboardCalendarStore.Item) -> String {
        let dateStyle = Date.FormatStyle.dateTime.weekday(.abbreviated).month(.abbreviated).day()
        if item.allDay {
            // EventKit's all-day end is exclusive; show the last included date.
            let lastDay = max(item.start, item.end.addingTimeInterval(-1))
            let dates = Calendar.current.isDate(item.start, inSameDayAs: lastDay)
                ? item.start.formatted(dateStyle)
                : "\(item.start.formatted(dateStyle)) – \(lastDay.formatted(dateStyle))"
            return dates + " · All day"
        }
        let endLabel = Calendar.current.isDate(item.start, inSameDayAs: item.end)
            ? item.end.formatted(date: .omitted, time: .shortened)
            : "\(item.end.formatted(dateStyle)), \(item.end.formatted(date: .omitted, time: .shortened))"
        return "\(item.start.formatted(dateStyle)), \(item.start.formatted(date: .omitted, time: .shortened)) – \(endLabel)"
    }
    private func personCard(_ name: String, id: String, accent: Color) -> some View {
        let items = calendar.items.filter { $0.calendarID == id }
        return VStack(alignment: .leading, spacing: 10) {
            Text(name).font(.headline).foregroundStyle(accent)
            if id.isEmpty {
                Text(upcoming ? "Choose a calendar for \(name) using Calendars above." : "Choose a calendar for \(name). Open Connections → Calendars to get started.").font(.callout).foregroundStyle(.secondary)
            } else if !calendar.choices.contains(where: { $0.id == id }) {
                Text("Selected calendar unavailable. Check Apple Calendar or choose another calendar.").font(.callout).foregroundStyle(.secondary)
            } else if items.isEmpty {
                Text(upcoming ? "No events in the coming week." : "No events today.").font(.callout).foregroundStyle(.secondary)
            } else {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    if upcoming, index == 0 || eventDay(item) != eventDay(items[index - 1]) {
                        if index > 0 { Divider().padding(.vertical, 4) }
                        Text(eventDay(item).formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))
                            .font(.subheadline.bold()).padding(.top, index == 0 ? 0 : 4)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title).font(.callout.weight(.medium))
                        if upcoming {
                            Text(weeklyDateLabel(item)).font(.caption).foregroundStyle(.secondary)
                        } else if item.allDay {
                            Text("All day").font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text("\(max(item.start, Calendar.current.startOfDay(for: now)).formatted(date: .omitted, time: .shortened)) – \(item.end.formatted(date: Calendar.current.isDate(item.end, inSameDayAs: now) ? .omitted : .abbreviated, time: .shortened))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    if !upcoming && item.id != items.last?.id { Divider() }
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(16)
            .background(.background, in: RoundedRectangle(cornerRadius: 14))
    }
}

struct DashboardCalendarSettings: View {
    @ObservedObject var calendar: DashboardCalendarStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Choose one calendar for each person. Both appear on the Dashboard and Weekly Review, regardless of the selected task profile. Events are view-only.")
                    Text("Calendar choices stay on this device and do not sync through iCloud. Choose the calendars by their names in Apple Calendar on this device.")
                        .foregroundStyle(.secondary)
                }
                if calendar.authorized {
                    Section("Calendars on This Device") {
                        calendarPicker(Reminder.Owner.me.displayName, selection: $calendar.sageID)
                        calendarPicker(Reminder.Owner.husband.displayName, selection: $calendar.danID)
                        Button("Refresh calendars", systemImage: "arrow.clockwise") { calendar.reload() }
                    }
                } else {
                    Section {
                        Text(calendar.message ?? "Connect your calendars.")
                        Button("Connect Apple Calendar") { Task { await calendar.connect() } }.disabled(calendar.requesting)
                    }
                }
                Section {
                    Text("Apple requires Full Access permission to read events. HouseHippo reads today’s events on the Dashboard and the next seven days starting tomorrow in Weekly Review, using only your selected calendars and never creates, edits, or deletes calendar events.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Household Calendars")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.accessibilityIdentifier("calendar-settings-done") } }
        }
        .frame(minWidth: 340, minHeight: 420)
        .task { calendar.refresh() }
    }
    private func calendarPicker(_ title: String, selection: Binding<String>) -> some View {
        Picker(title, selection: selection) {
            Text("Not selected").tag("")
            if !selection.wrappedValue.isEmpty && !calendar.choices.contains(where: { $0.id == selection.wrappedValue }) {
                Text("Selected calendar unavailable").tag(selection.wrappedValue)
            }
            ForEach(calendar.choices) { Text($0.label).tag($0.id) }
        }
    }
}
