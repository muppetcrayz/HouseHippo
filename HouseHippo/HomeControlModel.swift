import Foundation

// Platform-neutral pieces of HomeKit control. HomeKit itself is only available on iPhone and iPad,
// so these snapshots and rules carry no HomeKit types and can be tested on the Mac.

enum HomeControlRules {
    /// The home chosen when this device has not picked one.
    static let defaultHomeName = "Turner"
    /// Scenes shown first, in this order: the evening and bedtime lights.
    static let featuredSceneNames = ["Evening Lights", "Lights Off"]
    /// Device-local: set once HomeKit access is granted, so the Dashboard can show the lights card
    /// without asking for HomeKit permission itself.
    static let connectedKey = "househippo.homekit.connected"
    /// Device-local: the identifier of the home picked on this device.
    static let selectedHomeKey = "househippo.homekit.home"

    /// The saved home if it still exists, else the home named "Turner", else the first home.
    static func preferredHomeIndex(names: [String], ids: [String], savedID: String?) -> Int? {
        guard !names.isEmpty else { return nil }
        if let savedID, let index = ids.firstIndex(of: savedID) { return index }
        if let index = names.firstIndex(where: { matches($0, defaultHomeName) }) { return index }
        return 0
    }

    /// Featured scenes first (in their listed order), then the rest alphabetically.
    static func orderedSceneNames(_ names: [String]) -> [String] {
        let featured = featuredSceneNames.compactMap { wanted in names.first { matches($0, wanted) } }
        let rest = names.filter { name in !featured.contains(name) }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return featured + rest
    }

    static func isFeatured(_ name: String) -> Bool {
        featuredSceneNames.contains { matches(name, $0) }
    }

    /// "2 hours before sunset", "At sunrise", "45 minutes after sunset".
    static func solarDescription(_ event: HomeSolarEvent, offsetMinutes: Int) -> String {
        guard offsetMinutes != 0 else { return "At \(event.rawValue)" }
        let minutes = abs(offsetMinutes)
        let hours = minutes / 60, remainder = minutes % 60
        var parts: [String] = []
        if hours > 0 { parts.append(hours == 1 ? "1 hour" : "\(hours) hours") }
        if remainder > 0 { parts.append(remainder == 1 ? "1 minute" : "\(remainder) minutes") }
        return parts.joined(separator: " ") + (offsetMinutes < 0 ? " before " : " after ") + event.rawValue
    }

    /// Rooms with something to switch, in name order, with HomeKit's catch-all room last.
    /// Sensor-only rooms are left out here; their readings appear under Climate.
    static func orderedRooms(_ rooms: [HomeRoomSnapshot]) -> [HomeRoomSnapshot] {
        rooms.filter { !$0.controls.isEmpty }
            .sorted { lhs, rhs in
                if lhs.isDefaultRoom != rhs.isDefaultRoom { return rhs.isDefaultRoom }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
    }

    /// The sensor the Dashboard summarizes: the one reporting air quality (the dedicated
    /// living-room sensor), otherwise the one with the most readings.
    static func featuredClimate(in rooms: [HomeRoomSnapshot]) -> (room: String, climate: HomeClimateSnapshot)? {
        let all = rooms.flatMap { room in room.climate.map { (room: room.name, climate: $0) } }
        return all.first { $0.climate.airQuality != nil }
            ?? all.max { $0.climate.readingCount < $1.climate.readingCount }
    }

    /// Whether a scene's settings match the accessories right now, as the Home app shows a scene
    /// as on. A light the scene turns off only has to be off; its brightness or color doesn't matter.
    /// A target whose accessory isn't responding, or hasn't reported a value, means not active.
    static func sceneIsActive(_ targets: [HomeSceneTarget]) -> Bool {
        guard !targets.isEmpty else { return false }
        let switchedOff = Set(targets.filter { $0.isPower && $0.target == 0 }.map(\.serviceID))
        return targets.allSatisfy { target in
            if !target.isPower && switchedOff.contains(target.serviceID) { return true }
            guard target.isReachable, let current = target.current else { return false }
            return abs(current - target.target) < 0.5
        }
    }

    /// A room card's summary: lights when the room has any, otherwise its outlets and switches.
    static func roomSummary(_ controls: [HomeControlSnapshot]) -> String {
        if controls.contains(where: { $0.kind == .light && $0.isReachable }) { return lightSummary(controls) }
        let reachable = controls.filter(\.isReachable)
        guard !reachable.isEmpty else { return "No Response" }
        let on = reachable.filter { $0.isOn == true }.count
        if reachable.count == 1 { return on == 1 ? "On" : "Off" }
        if on == 0 { return "All off" }
        if on == reachable.count { return "All on" }
        return "\(on) of \(reachable.count) on"
    }

    /// "3 of 8 lights on", "All 8 lights off".
    static func lightSummary(_ controls: [HomeControlSnapshot]) -> String {
        let lights = controls.filter { $0.kind == .light && $0.isReachable }
        guard !lights.isEmpty else { return "No lights" }
        let on = lights.filter { $0.isOn == true }.count
        let noun = lights.count == 1 ? "light" : "lights"
        if on == 0 { return lights.count == 1 ? "1 light off" : "All \(lights.count) lights off" }
        if on == lights.count { return lights.count == 1 ? "1 light on" : "All \(lights.count) lights on" }
        return "\(on) of \(lights.count) \(noun) on"
    }

    static func temperatureText(celsius: Double, locale: Locale = .current) -> String {
        let formatter = MeasurementFormatter()
        formatter.locale = locale
        formatter.numberFormatter.maximumFractionDigits = 0
        return formatter.string(from: Measurement(value: celsius, unit: UnitTemperature.celsius))
    }

    static func humidityText(_ percent: Double) -> String { "\(Int(percent.rounded()))% humidity" }

    /// An SF Symbol suggested by a scene's name.
    static func sceneIcon(for name: String) -> String {
        let words = Set(name.lowercased().split { !$0.isLetter }.map(String.init))
        func has(_ candidates: String...) -> Bool { candidates.contains { words.contains($0) } }
        if has("off") { return "lightbulb.slash" }
        if has("evening", "sunset") { return "sunset" }
        if has("morning", "sunrise", "wake") { return "sunrise" }
        if has("night", "sleep", "bed", "bedtime") { return "moon" }
        if has("leave", "leaving", "away") { return "figure.walk.departure" }
        if has("arrive", "arriving", "home") { return "house" }
        if has("on", "light", "lights") { return "lightbulb" }
        return "sparkles"
    }

    private static func matches(_ lhs: String, _ rhs: String) -> Bool {
        lhs.trimmingCharacters(in: .whitespacesAndNewlines).compare(rhs, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }
}

enum HomeSolarEvent: String { case sunrise, sunset }

/// HomeKit's air quality scale (HMCharacteristicValueAirQuality).
enum HomeAirQuality: Int {
    case unknown = 0, excellent, good, fair, inferior, poor
    var label: String {
        switch self {
        case .unknown: return "Unknown"
        case .excellent: return "Excellent"
        case .good: return "Good"
        case .fair: return "Fair"
        case .inferior: return "Inferior"
        case .poor: return "Poor"
        }
    }
    var isConcerning: Bool { self == .inferior || self == .poor }
}

struct HomeControlSnapshot: Identifiable, Equatable {
    enum Kind: Equatable { case light, outlet, `switch` }
    let id: String
    let name: String
    let kind: Kind
    var isOn: Bool?
    /// 0–100, only for dimmable lights.
    var brightness: Int?
    var isReachable = true
}

struct HomeClimateSnapshot: Identifiable, Equatable {
    let id: String
    let name: String
    var temperatureCelsius: Double?
    var humidityPercent: Double?
    var airQuality: HomeAirQuality?
    var pm25: Double?
    var carbonDioxide: Double?
    var isReachable = true
    var readingCount: Int {
        [temperatureCelsius != nil, humidityPercent != nil, airQuality != nil, pm25 != nil, carbonDioxide != nil].filter { $0 }.count
    }
}

struct HomeRoomSnapshot: Identifiable, Equatable {
    let id: String
    let name: String
    var isDefaultRoom = false
    var controls: [HomeControlSnapshot]
    var climate: [HomeClimateSnapshot]
}

struct HomeSceneSnapshot: Identifiable, Equatable {
    let id: String
    let name: String
    /// Every accessory is in the state this scene sets, as the Home app highlights it.
    var isActive = false
    var isFeatured: Bool { HomeControlRules.isFeatured(name) }
}

/// One setting a scene makes, with the accessory's current value, for working out whether it's active.
/// Booleans are 0 or 1.
struct HomeSceneTarget: Equatable {
    let serviceID: String
    let isPower: Bool
    let target: Double
    var current: Double?
    var isReachable = true
}

struct HomeAutomationSnapshot: Identifiable, Equatable {
    let id: String
    let name: String
    /// When it runs, such as "2 hours before sunset"; nil when HomeKit gives no time-based event.
    let schedule: String?
    let scenes: [String]
    let isEnabled: Bool
}
