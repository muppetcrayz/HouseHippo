import Foundation

/// A Dashboard section that can be hidden or moved. The greeting, person picker, Add task and the
/// Inbox and Weekly review links stay at the top.
enum DashboardSection: String, CaseIterable, Identifiable, Hashable {
    case quickCapture, homeKit, calendars, dinner, followUps, todayTasks, flexibleTasks

    var id: String { rawValue }

    var title: String {
        switch self {
        case .quickCapture: return "Quick Capture"
        case .homeKit: return "HomeKit"
        case .calendars: return "Today's Calendars"
        case .dinner: return "Tonight's Dinner"
        case .followUps: return "Follow-ups"
        case .todayTasks: return "Today's Tasks"
        case .flexibleTasks: return "Flexible Tasks"
        }
    }

    var icon: String {
        switch self {
        case .quickCapture: return "tray.and.arrow.down"
        case .homeKit: return "homekit"
        case .calendars: return "calendar"
        case .dinner: return "fork.knife"
        case .followUps: return "clock.badge.exclamationmark"
        case .todayTasks: return "sun.max"
        case .flexibleTasks: return "leaf"
        }
    }

    /// When a section can be empty even while it's turned on.
    var note: String? {
        switch self {
        case .homeKit: return "Appears once Home access is allowed in More → HomeKit."
        case .followUps: return "Appears only when a Waiting For follow-up is due."
        default: return nil
        }
    }

    /// HomeKit is only available on iPhone and iPad.
    static var available: [DashboardSection] {
        #if os(iOS)
        return allCases
        #else
        return allCases.filter { $0 != .homeKit }
        #endif
    }
}

/// The order and visibility of Dashboard sections. Saved on each device, like the theme.
struct DashboardLayout: Equatable {
    static let orderKey = "househippo.dashboard.order"
    static let hiddenKey = "househippo.dashboard.hidden"

    var order: [DashboardSection]
    var hidden: Set<DashboardSection>

    init(order: [DashboardSection] = DashboardSection.available, hidden: Set<DashboardSection> = []) {
        self.order = order
        self.hidden = hidden
    }

    /// Reads the saved values. Unknown or repeated names are dropped, and sections the saved order
    /// doesn't mention (such as ones added in a later version) go back to their default place.
    init(storedOrder: String, storedHidden: String, available: [DashboardSection] = DashboardSection.available) {
        var order: [DashboardSection] = []
        for name in Self.names(storedOrder) {
            if let section = DashboardSection(rawValue: name), available.contains(section), !order.contains(section) {
                order.append(section)
            }
        }
        for (index, section) in available.enumerated() where !order.contains(section) {
            let before = available[..<index].last { order.contains($0) }
            let position = before.flatMap { order.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
            order.insert(section, at: position)
        }
        self.order = order
        hidden = Set(Self.names(storedHidden).compactMap(DashboardSection.init(rawValue:))).intersection(available)
    }

    var storedOrder: String { order.map(\.rawValue).joined(separator: ",") }
    var storedHidden: String { order.filter { hidden.contains($0) }.map(\.rawValue).joined(separator: ",") }
    var visible: [DashboardSection] { order.filter { !hidden.contains($0) } }
    var isDefault: Bool { order == DashboardSection.available && hidden.isEmpty }

    /// Visible sections grouped into rows. Calendars and dinner share a row when they sit next to
    /// each other, as they always have on wide windows.
    static func rows(_ visible: [DashboardSection]) -> [[DashboardSection]] {
        var rows: [[DashboardSection]] = []
        var index = 0
        while index < visible.count {
            let section = visible[index]
            if index + 1 < visible.count, Set([section, visible[index + 1]]) == [.calendars, .dinner] {
                rows.append([section, visible[index + 1]])
                index += 2
            } else {
                rows.append([section])
                index += 1
            }
        }
        return rows
    }

    private static func names(_ stored: String) -> [String] {
        stored.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}
