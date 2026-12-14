#if os(iOS)
import SwiftUI
import HomeKit
import Combine

/// HomeKit access for the HomeKit page and the Dashboard's lights card. HomeKit is only available on
/// iPhone and iPad. No HomeKit objects reach the UI: views read snapshots, and every change goes
/// through this controller. Home data is read live from HomeKit and is never written to the
/// household store.
@MainActor final class HomeController: NSObject, ObservableObject {
    static let shared = HomeController()

    enum Status: Equatable { case notStarted, waiting, denied, restricted, noHomes, ready }
    struct HomeChoice: Identifiable, Equatable { let id: String; let name: String }

    @Published private(set) var status: Status = .notStarted
    @Published private(set) var homes: [HomeChoice] = []
    @Published private(set) var homeID: String?
    @Published private(set) var homeName = ""
    @Published private(set) var rooms: [HomeRoomSnapshot] = []
    @Published private(set) var scenes: [HomeSceneSnapshot] = []
    @Published private(set) var automations: [HomeAutomationSnapshot] = []
    @Published private(set) var runningScenes: Set<String> = []
    /// The scene that last finished running, briefly shown with a checkmark.
    @Published private(set) var completedScene: String?
    @Published private(set) var busyControls: Set<String> = []
    @Published var message: String?

    private let defaults: UserDefaults
    private var manager: HMHomeManager?
    private weak var home: HMHome?
    private var observedAccessories = Set<UUID>()
    private var rebuildScheduled = false
    /// HomeKit reports an empty home list until it has loaded, so "no homes" waits for this.
    private var homesLoaded = false
    /// Characteristics the visible scenes set, read and watched so scenes can show as active.
    private var sceneCharacteristicIDs = Set<UUID>()
    /// Values written but not yet confirmed by HomeKit, so switches respond at once.
    private var pendingPower: [String: Bool] = [:]
    private var pendingBrightness: [String: Int] = [:]

    init(defaults: UserDefaults = HouseHippoRuntime.defaults) {
        self.defaults = defaults
        super.init()
    }

    var isConnectedOnThisDevice: Bool { defaults.bool(forKey: HomeControlRules.connectedKey) }
    var controls: [HomeControlSnapshot] { rooms.flatMap(\.controls) }

    /// Creating the home manager asks for HomeKit access the first time.
    func start() {
        guard manager == nil else { return }
        status = .waiting
        let manager = HMHomeManager()
        manager.delegate = self
        self.manager = manager
        updateAuthorization()
    }

    func selectHome(_ id: String) {
        defaults.set(id, forKey: HomeControlRules.selectedHomeKey)
        rebuildNow()
    }

    /// Asks HomeKit for fresh readings from every light and sensor in the selected home.
    func refresh() {
        guard let home else { return }
        for accessory in home.accessories { read(accessory) }
    }

    // MARK: Scenes

    func runScene(_ id: String) {
        guard let home, let actionSet = home.actionSets.first(where: { $0.uniqueIdentifier.uuidString == id }),
              !runningScenes.contains(id) else { return }
        runningScenes.insert(id)
        Task {
            do {
                try await home.executeActionSet(actionSet)
                completedScene = id
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    if completedScene == id { completedScene = nil }
                }
            } catch {
                message = "Couldn't run \(actionSet.name). \(error.localizedDescription)"
            }
            runningScenes.remove(id)
            rebuildNow()
            refresh()
        }
    }

    // MARK: Lights, outlets and switches

    func setPower(_ on: Bool, for controlID: String) {
        guard let power = characteristic(HMCharacteristicTypePowerState, of: controlID) else { return }
        pendingPower[controlID] = on
        busyControls.insert(controlID)
        rebuildNow()
        Task {
            do { try await power.writeValue(on) }
            catch { message = "Couldn't turn \(on ? "on" : "off") \(name(of: controlID)). \(error.localizedDescription)" }
            pendingPower[controlID] = nil
            busyControls.remove(controlID)
            rebuildNow()
        }
    }

    func setBrightness(_ value: Int, for controlID: String) {
        guard let brightness = characteristic(HMCharacteristicTypeBrightness, of: controlID) else { return }
        let value = min(max(value, 0), 100)
        let power = characteristic(HMCharacteristicTypePowerState, of: controlID)
        let turnOn = value > 0 && (power?.value as? Bool) != true
        pendingBrightness[controlID] = value
        if turnOn { pendingPower[controlID] = true }
        busyControls.insert(controlID)
        rebuildNow()
        Task {
            do {
                try await brightness.writeValue(value)
                // Some lights stay off when only their brightness changes.
                if turnOn, let power { try await power.writeValue(true) }
            } catch {
                message = "Couldn't dim \(name(of: controlID)). \(error.localizedDescription)"
            }
            pendingBrightness[controlID] = nil
            pendingPower[controlID] = nil
            busyControls.remove(controlID)
            rebuildNow()
        }
    }

    /// Turns every reachable light in a room on or off together.
    func setLights(_ on: Bool, inRoom roomID: String) {
        guard let room = rooms.first(where: { $0.id == roomID }) else { return }
        for control in room.controls where control.kind == .light && control.isReachable && control.isOn != on {
            setPower(on, for: control.id)
        }
    }

    // MARK: Snapshots

    private func updateAuthorization() {
        guard let manager else { return }
        let authorization = manager.authorizationStatus
        if authorization.contains(.restricted) {
            status = .restricted
        } else if authorization.contains(.authorized) {
            defaults.set(true, forKey: HomeControlRules.connectedKey)
            if status == .denied || status == .restricted || status == .notStarted { status = .waiting }
        } else if authorization.contains(.determined) {
            status = .denied
            defaults.set(false, forKey: HomeControlRules.connectedKey)
        }
    }

    private func scheduleRebuild() {
        guard !rebuildScheduled else { return }
        rebuildScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.rebuildScheduled = false
            self?.rebuildNow()
        }
    }

    private func rebuildNow() {
        guard let manager, homesLoaded else { return }
        let allHomes = manager.homes
        homes = allHomes.map { HomeChoice(id: $0.uniqueIdentifier.uuidString, name: $0.name) }
        guard manager.authorizationStatus.contains(.authorized) else { return }
        guard let index = HomeControlRules.preferredHomeIndex(
            names: allHomes.map(\.name), ids: homes.map(\.id),
            savedID: defaults.string(forKey: HomeControlRules.selectedHomeKey)) else {
            home = nil; homeID = nil; homeName = ""; rooms = []; scenes = []; automations = []
            status = .noHomes
            return
        }
        let selected = allHomes[index]
        if home !== selected {
            home?.delegate = nil
            home = selected
            selected.delegate = self
            observedAccessories = []
        }
        let sceneIDs = Set(Self.visibleActionSets(in: selected).flatMap(Self.writeActions).map(\.characteristic.uniqueIdentifier))
        if sceneIDs != sceneCharacteristicIDs {
            // Scenes changed: observe every accessory again so new scene settings are read.
            sceneCharacteristicIDs = sceneIDs
            observedAccessories = []
        }
        for accessory in selected.accessories where !observedAccessories.contains(accessory.uniqueIdentifier) {
            observedAccessories.insert(accessory.uniqueIdentifier)
            accessory.delegate = self
            observe(accessory)
        }
        homeID = selected.uniqueIdentifier.uuidString
        homeName = selected.name
        rooms = roomSnapshots(in: selected)
        scenes = sceneSnapshots(in: selected)
        automations = automationSnapshots(in: selected)
        status = .ready
    }

    private func roomSnapshots(in home: HMHome) -> [HomeRoomSnapshot] {
        let catchAll = home.roomForEntireHome()
        return (home.rooms + [catchAll]).map { room in
            var controls: [HomeControlSnapshot] = []
            var climate: [HomeClimateSnapshot] = []
            for accessory in room.accessories {
                let switchable = accessory.services.filter { Self.controlKind(of: $0) != nil }
                for service in switchable {
                    guard let kind = Self.controlKind(of: service) else { continue }
                    let id = service.uniqueIdentifier.uuidString
                    let power = service.characteristics.first { $0.characteristicType == HMCharacteristicTypePowerState }
                    let level = service.characteristics.first { $0.characteristicType == HMCharacteristicTypeBrightness }
                    controls.append(HomeControlSnapshot(
                        id: id,
                        name: switchable.count == 1 ? accessory.name : service.name,
                        kind: kind,
                        isOn: pendingPower[id] ?? (power?.value as? Bool),
                        brightness: level.map { pendingBrightness[id] ?? (($0.value as? NSNumber)?.intValue ?? 0) },
                        isReachable: accessory.isReachable))
                }
                if let reading = climateSnapshot(of: accessory) { climate.append(reading) }
            }
            controls.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            return HomeRoomSnapshot(id: room.uniqueIdentifier.uuidString, name: room.name,
                                    isDefaultRoom: room == catchAll, controls: controls, climate: climate)
        }
    }

    private func climateSnapshot(of accessory: HMAccessory) -> HomeClimateSnapshot? {
        var reading = HomeClimateSnapshot(id: accessory.uniqueIdentifier.uuidString, name: accessory.name,
                                          isReachable: accessory.isReachable)
        var isSensor = false
        for service in accessory.services where Self.sensorServices.contains(service.serviceType) {
            isSensor = true
            for characteristic in service.characteristics {
                let number = characteristic.value as? NSNumber
                switch characteristic.characteristicType {
                case HMCharacteristicTypeCurrentTemperature: reading.temperatureCelsius = number?.doubleValue
                case HMCharacteristicTypeCurrentRelativeHumidity: reading.humidityPercent = number?.doubleValue
                case HMCharacteristicTypeAirQuality: reading.airQuality = number.flatMap { HomeAirQuality(rawValue: $0.intValue) }
                case HMCharacteristicTypePM2_5Density: reading.pm25 = number?.doubleValue
                case HMCharacteristicTypeCarbonDioxideLevel: reading.carbonDioxide = number?.doubleValue
                default: break
                }
            }
        }
        return isSensor ? reading : nil
    }

    private func sceneSnapshots(in home: HMHome) -> [HomeSceneSnapshot] {
        // Hidden action sets that belong to automations, and empty built-in scenes, aren't shown.
        let byName = Dictionary(Self.visibleActionSets(in: home).map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        return HomeControlRules.orderedSceneNames(Array(byName.keys)).compactMap { name in
            byName[name].map { actionSet in
                HomeSceneSnapshot(id: actionSet.uniqueIdentifier.uuidString, name: actionSet.name,
                                  isActive: !runningScenes.contains(actionSet.uniqueIdentifier.uuidString)
                                    && HomeControlRules.sceneIsActive(sceneTargets(of: actionSet)))
            }
        }
    }

    private static func visibleActionSets(in home: HMHome) -> [HMActionSet] {
        home.actionSets.filter { $0.actionSetType != HMActionSetTypeTriggerOwned && !$0.actions.isEmpty }
    }

    private static func writeActions(of actionSet: HMActionSet) -> [HMCharacteristicWriteAction<NSCopying>] {
        actionSet.actions.compactMap { $0 as? HMCharacteristicWriteAction<NSCopying> }
    }

    /// Each setting the scene makes, with the value HomeKit last reported. Pending switch changes
    /// count as the current value so the highlight follows a tap at once.
    private func sceneTargets(of actionSet: HMActionSet) -> [HomeSceneTarget] {
        Self.writeActions(of: actionSet).compactMap { action in
            let characteristic = action.characteristic
            guard let target = Self.number(action.targetValue) else { return nil }
            let service = characteristic.service
            let serviceID = service?.uniqueIdentifier.uuidString ?? ""
            let isPower = characteristic.characteristicType == HMCharacteristicTypePowerState
            var current = Self.number(characteristic.value)
            if isPower, let pending = pendingPower[serviceID] { current = pending ? 1 : 0 }
            if characteristic.characteristicType == HMCharacteristicTypeBrightness, let pending = pendingBrightness[serviceID] { current = Double(pending) }
            return HomeSceneTarget(serviceID: serviceID, isPower: isPower, target: target, current: current,
                                   isReachable: service?.accessory?.isReachable ?? false)
        }
    }

    private static func number(_ value: Any?) -> Double? {
        (value as? NSNumber)?.doubleValue
    }

    private func automationSnapshots(in home: HMHome) -> [HomeAutomationSnapshot] {
        home.triggers.map { trigger in
            let sceneNames = trigger.actionSets.filter { $0.actionSetType != HMActionSetTypeTriggerOwned }.map(\.name)
            return HomeAutomationSnapshot(
                id: trigger.uniqueIdentifier.uuidString,
                name: sceneNames.isEmpty ? trigger.name : sceneNames.joined(separator: ", "),
                schedule: Self.schedule(of: trigger),
                scenes: sceneNames,
                isEnabled: trigger.isEnabled)
        }
        .sorted { lhs, rhs in
            if HomeControlRules.isFeatured(lhs.name) != HomeControlRules.isFeatured(rhs.name) { return HomeControlRules.isFeatured(lhs.name) }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    private static func schedule(of trigger: HMTrigger) -> String? {
        if let timer = trigger as? HMTimerTrigger {
            return "At " + timer.fireDate.formatted(date: .omitted, time: .shortened)
        }
        guard let eventTrigger = trigger as? HMEventTrigger else { return nil }
        for event in eventTrigger.events {
            if let solar = event as? HMSignificantTimeEvent {
                let kind: HomeSolarEvent = solar.significantEvent == .sunrise ? .sunrise : .sunset
                let offset = solar.offset.map { ($0.hour ?? 0) * 60 + ($0.minute ?? 0) } ?? 0
                return HomeControlRules.solarDescription(kind, offsetMinutes: offset)
            }
            if let calendarEvent = event as? HMCalendarEvent,
               let hour = calendarEvent.fireDateComponents.hour,
               let time = Calendar.current.date(bySettingHour: hour, minute: calendarEvent.fireDateComponents.minute ?? 0, second: 0, of: Date()) {
                return "At " + time.formatted(date: .omitted, time: .shortened)
            }
        }
        return nil
    }

    // MARK: HomeKit plumbing

    private static let sensorServices: Set<String> = [
        HMServiceTypeTemperatureSensor, HMServiceTypeHumiditySensor, HMServiceTypeAirQualitySensor,
        HMServiceTypeCarbonDioxideSensor
    ]
    private static let watchedCharacteristics: Set<String> = [
        HMCharacteristicTypePowerState, HMCharacteristicTypeBrightness,
        HMCharacteristicTypeCurrentTemperature, HMCharacteristicTypeCurrentRelativeHumidity,
        HMCharacteristicTypeAirQuality, HMCharacteristicTypePM2_5Density, HMCharacteristicTypeCarbonDioxideLevel
    ]

    private static func controlKind(of service: HMService) -> HomeControlSnapshot.Kind? {
        // An outlet or switch set to "Display As: Light" in the Home app counts as a light.
        if service.serviceType == HMServiceTypeOutlet || service.serviceType == HMServiceTypeSwitch,
           service.associatedServiceType == HMServiceTypeLightbulb {
            return .light
        }
        switch service.serviceType {
        case HMServiceTypeLightbulb: return .light
        case HMServiceTypeOutlet: return .outlet
        case HMServiceTypeSwitch: return .switch
        default: return nil
        }
    }

    private func watched(_ accessory: HMAccessory) -> [HMCharacteristic] {
        accessory.services
            .filter { Self.controlKind(of: $0) != nil || Self.sensorServices.contains($0.serviceType) }
            .flatMap(\.characteristics)
            .filter { Self.watchedCharacteristics.contains($0.characteristicType) }
            + accessory.services.flatMap(\.characteristics).filter { characteristic in
                sceneCharacteristicIDs.contains(characteristic.uniqueIdentifier)
                    && !Self.watchedCharacteristics.contains(characteristic.characteristicType)
            }
    }

    /// Reads current values and subscribes to changes while HouseHippo is open.
    private func observe(_ accessory: HMAccessory) {
        for characteristic in watched(accessory) {
            if characteristic.properties.contains(HMCharacteristicPropertySupportsEventNotification) {
                characteristic.enableNotification(true) { _ in }
            }
        }
        read(accessory)
    }

    private func read(_ accessory: HMAccessory) {
        guard accessory.isReachable else { return }
        for characteristic in watched(accessory) where characteristic.properties.contains(HMCharacteristicPropertyReadable) {
            characteristic.readValue { [weak self] _ in
                DispatchQueue.main.async { self?.scheduleRebuild() }
            }
        }
    }

    private func service(_ controlID: String) -> HMService? {
        home?.accessories.lazy.flatMap(\.services).first { $0.uniqueIdentifier.uuidString == controlID }
    }

    private func characteristic(_ type: String, of controlID: String) -> HMCharacteristic? {
        service(controlID)?.characteristics.first { $0.characteristicType == type }
    }

    private func name(of controlID: String) -> String {
        controls.first { $0.id == controlID }?.name ?? "the light"
    }
}

// HomeKit calls these on the main queue; each just refreshes the snapshots.
extension HomeController: HMHomeManagerDelegate, HMHomeDelegate, HMAccessoryDelegate {
    nonisolated func homeManagerDidUpdateHomes(_ manager: HMHomeManager) {
        Task { @MainActor in self.homesLoaded = true; self.updateAuthorization(); self.rebuildNow() }
    }
    nonisolated func homeManager(_ manager: HMHomeManager, didUpdate status: HMHomeManagerAuthorizationStatus) {
        Task { @MainActor in self.updateAuthorization(); self.rebuildNow() }
    }
    nonisolated func homeDidUpdateName(_ home: HMHome) { changed() }
    nonisolated func home(_ home: HMHome, didAdd accessory: HMAccessory) { changed() }
    nonisolated func home(_ home: HMHome, didRemove accessory: HMAccessory) { changed() }
    nonisolated func home(_ home: HMHome, didAdd room: HMRoom) { changed() }
    nonisolated func home(_ home: HMHome, didRemove room: HMRoom) { changed() }
    nonisolated func home(_ home: HMHome, didUpdateNameFor room: HMRoom) { changed() }
    nonisolated func home(_ home: HMHome, didUpdate room: HMRoom, for accessory: HMAccessory) { changed() }
    nonisolated func home(_ home: HMHome, didAdd actionSet: HMActionSet) { changed() }
    nonisolated func home(_ home: HMHome, didRemove actionSet: HMActionSet) { changed() }
    nonisolated func home(_ home: HMHome, didUpdateNameFor actionSet: HMActionSet) { changed() }
    nonisolated func home(_ home: HMHome, didUpdateActionsFor actionSet: HMActionSet) { changed() }
    nonisolated func home(_ home: HMHome, didAdd trigger: HMTrigger) { changed() }
    nonisolated func home(_ home: HMHome, didRemove trigger: HMTrigger) { changed() }
    nonisolated func home(_ home: HMHome, didUpdate trigger: HMTrigger) { changed() }
    nonisolated func accessoryDidUpdateName(_ accessory: HMAccessory) { changed() }
    nonisolated func accessoryDidUpdateReachability(_ accessory: HMAccessory) { changed() }
    nonisolated func accessoryDidUpdateServices(_ accessory: HMAccessory) { changed() }
    nonisolated func accessory(_ accessory: HMAccessory, didUpdateNameFor service: HMService) { changed() }
    nonisolated func accessory(_ accessory: HMAccessory, service: HMService, didUpdateValueFor characteristic: HMCharacteristic) { changed() }

    private nonisolated func changed() {
        Task { @MainActor in self.scheduleRebuild() }
    }
}

// MARK: - HomeKit page

/// The More → HomeKit page: scenes, climate, rooms and automations for the selected home.
struct HomeControlView: View {
    @ObservedObject private var home = HomeController.shared
    @Environment(\.openURL) private var openURL
    var body: some View {
        HippoCanvas {
            HippoPageHeader(title: "HomeKit", summary: summary) {
                if home.homes.count > 1 {
                    Picker("Home", selection: Binding(get: { home.homeID ?? "" }, set: { home.selectHome($0) })) {
                        ForEach(home.homes) { Text($0.name).tag($0.id) }
                    }.pickerStyle(.menu)
                }
            }
            switch home.status {
            case .notStarted, .waiting:
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Connecting to HomeKit…").foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }.padding(16).hippoCard()
            case .denied:
                accessNotice("HouseHippo doesn't have access to your homes. Turn on Home Data for HouseHippo in Settings.")
            case .restricted:
                HippoNotice(text: "Home access is restricted on this device.", icon: "lock", accent: .orange)
            case .noHomes:
                HippoNotice(text: "No homes found. Set up a home in the Home app, then come back.", icon: "house", accent: .orange)
            case .ready:
                content
            }
        }
        .hippoCanvasPage("HomeKit")
        .refreshable { home.refresh() }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Open Home app", systemImage: "arrow.up.forward.app") { openHomeApp() }
            }
        }
        .task { home.start(); home.refresh() }
        .alert("HomeKit", isPresented: Binding(get: { home.message != nil }, set: { if !$0 { home.message = nil } })) {
            Button("OK") { home.message = nil }
        } message: { Text(home.message ?? "") }
        .accessibilityIdentifier("home-control-page")
    }

    private var summary: Text? {
        guard home.status == .ready else { return nil }
        return Text("\(home.homeName) · \(HomeControlRules.lightSummary(home.controls))")
    }

    @ViewBuilder private var content: some View {
        let rooms = HomeControlRules.orderedRooms(home.rooms)
        let climate = home.rooms.flatMap { room in room.climate.map { (room: room.name, reading: $0) } }
        if !home.scenes.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HippoSectionHeader("Scenes", icon: "sparkles", count: home.scenes.count)
                HippoGrid(minimum: 150) {
                    ForEach(home.scenes) { HomeSceneButton(scene: $0, home: home) }
                }
            }
        }
        if !climate.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HippoSectionHeader("Climate", icon: "thermometer.medium", count: climate.count, accent: .teal)
                HippoGrid(minimum: 220) {
                    ForEach(climate, id: \.reading.id) { HomeClimateCard(room: $0.room, climate: $0.reading) }
                }
            }
        }
        VStack(alignment: .leading, spacing: 12) {
            HippoSectionHeader("Rooms", icon: "square.split.2x2", count: rooms.count)
            if rooms.isEmpty {
                HippoNotice(text: "No lights, outlets, or switches in \(home.homeName).", icon: "lightbulb")
            } else {
                HippoGrid {
                    ForEach(rooms) { HomeRoomCard(room: $0, home: home) }
                }
            }
        }
        if !home.automations.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HippoSectionHeader("Automations", icon: "clock.arrow.2.circlepath", count: home.automations.count, accent: .orange)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(home.automations) { automation in
                        HStack(spacing: 12) {
                            Image(systemName: HomeControlRules.sceneIcon(for: automation.name)).foregroundStyle(.orange).frame(width: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(automation.name).font(.headline)
                                Text(automation.schedule ?? "Runs on another trigger").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            Text(automation.isEnabled ? "On" : "Off").font(.caption.bold())
                                .foregroundStyle(automation.isEnabled ? Color.green : Color.secondary)
                        }
                        .padding(.vertical, 10)
                        .accessibilityElement(children: .combine)
                        if automation.id != home.automations.last?.id { Divider() }
                    }
                }.padding(.horizontal, 16).padding(.vertical, 6).hippoCard()
                Text("Automations are shown here for reference. Change them in the Home app.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        VStack(alignment: .leading, spacing: 8) {
            Text("Apple TV and HomePod playback can't be controlled by other apps through HomeKit. Use the Home app or Control Center for those.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Open Home app", systemImage: "arrow.up.forward.app") { openHomeApp() }.buttonStyle(.borderless)
        }
    }

    private func accessNotice(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HippoNotice(text: text, icon: "lock", accent: .orange)
            Button("Open Settings", systemImage: "gear") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }.buttonStyle(.bordered)
        }
    }

    private func openHomeApp() {
        if let url = URL(string: "com.apple.home://") { openURL(url) }
    }
}

/// A scene button. Like the Home app, it's filled while every accessory matches the scene.
struct HomeSceneButton: View {
    let scene: HomeSceneSnapshot
    @ObservedObject var home: HomeController
    @Environment(\.hippoTheme) private var theme
    /// Every scene button shares one height: room for a two-line name plus "Active".
    @ScaledMetric(relativeTo: .headline) private var height: CGFloat = 84
    var body: some View {
        let running = home.runningScenes.contains(scene.id)
        let done = home.completedScene == scene.id
        let active = scene.isActive
        Button { home.runScene(scene.id) } label: {
            HStack(spacing: 10) {
                Group {
                    if running { ProgressView() }
                    else { Image(systemName: done ? "checkmark.circle.fill" : HomeControlRules.sceneIcon(for: scene.name)) }
                }
                .font(.title3).frame(width: 28)
                .foregroundStyle(active ? Color.white : theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(scene.name).font(.headline).multilineTextAlignment(.leading)
                        .lineLimit(2).minimumScaleFactor(0.85)
                        .foregroundStyle(active ? Color.white : Color.primary)
                    if active {
                        Text("Active").font(.caption.weight(.semibold)).foregroundStyle(Color.white.opacity(0.85))
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .leading)
            .background(active ? AnyShapeStyle(theme.accent) : AnyShapeStyle(.background),
                        in: RoundedRectangle(cornerRadius: HippoLayout.cornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: HippoLayout.cornerRadius)
                    .strokeBorder(scene.isFeatured && !active ? theme.accent.opacity(0.5) : Color.primary.opacity(0.08),
                                  lineWidth: scene.isFeatured && !active ? 1.5 : 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: HippoLayout.cornerRadius))
            .animation(.easeInOut(duration: 0.2), value: active)
        }
        .buttonStyle(.plain)
        .disabled(running)
        .accessibilityLabel("Run \(scene.name)")
        .accessibilityValue(running ? "Running" : active ? "Active" : done ? "Done" : "")
    }
}

struct HomeClimateCard: View {
    let room: String
    let climate: HomeClimateSnapshot
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HippoGroupLabel(room)
            Text(climate.name).font(.headline)
            if !climate.isReachable {
                Text("No Response").font(.callout).foregroundStyle(.red)
            } else {
                if let celsius = climate.temperatureCelsius {
                    Text(HomeControlRules.temperatureText(celsius: celsius))
                        .font(.system(.largeTitle, design: .rounded).bold()).monospacedDigit()
                }
                HomeClimateDetails(climate: climate)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(16).hippoCard()
        .accessibilityElement(children: .combine)
    }
}

/// Humidity and air readings as small labels.
struct HomeClimateDetails: View {
    let climate: HomeClimateSnapshot
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let humidity = climate.humidityPercent {
                Label(HomeControlRules.humidityText(humidity), systemImage: "humidity")
            }
            if let quality = climate.airQuality, quality != .unknown {
                Label("\(quality.label) air quality", systemImage: "aqi.medium")
                    .foregroundStyle(quality.isConcerning ? Color.orange : Color.secondary)
            }
            if let pm25 = climate.pm25 {
                Label("PM2.5 \(Int(pm25.rounded())) µg/m³", systemImage: "circle.dotted")
            }
            if let co2 = climate.carbonDioxide {
                Label("CO₂ \(Int(co2.rounded())) ppm", systemImage: "carbon.dioxide.cloud")
            }
        }.font(.callout).foregroundStyle(.secondary)
    }
}

struct HomeRoomCard: View {
    let room: HomeRoomSnapshot
    @ObservedObject var home: HomeController
    var body: some View {
        let lights = room.controls.filter { $0.kind == .light && $0.isReachable }
        let anyOn = lights.contains { $0.isOn == true }
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(room.name).font(.headline)
                    Text(HomeControlRules.roomSummary(room.controls)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if lights.count > 1 {
                    Button(anyOn ? "All off" : "All on") { home.setLights(!anyOn, inRoom: room.id) }
                        .buttonStyle(.bordered).controlSize(.small)
                        .accessibilityLabel(anyOn ? "Turn off all lights in \(room.name)" : "Turn on all lights in \(room.name)")
                }
            }
            ForEach(room.controls) { control in
                Divider()
                HomeControlRow(control: control, home: home)
            }
        }
        .padding(16).hippoCard()
    }
}

struct HomeControlRow: View {
    let control: HomeControlSnapshot
    @ObservedObject var home: HomeController
    @State private var level: Double = 0
    @State private var dragging = false
    private var isOn: Bool { control.isOn == true }
    private var icon: String {
        switch control.kind {
        case .light: return isOn ? "lightbulb.fill" : "lightbulb"
        case .outlet: return "powerplug"
        case .switch: return "power"
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.title3)
                    .foregroundStyle(isOn && control.isReachable ? Color.yellow : Color.secondary)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(control.name)
                    if !control.isReachable {
                        Text("No Response").font(.caption).foregroundStyle(.red)
                    } else if isOn, let brightness = control.brightness {
                        Text("\(dragging ? Int(level) : brightness)%").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                Spacer(minLength: 8)
                if home.busyControls.contains(control.id) { ProgressView().controlSize(.small) }
                Toggle(control.name, isOn: Binding(get: { isOn }, set: { home.setPower($0, for: control.id) }))
                    .labelsHidden()
                    .disabled(!control.isReachable || control.isOn == nil)
            }
            if control.isReachable, isOn, control.brightness != nil {
                Slider(value: $level, in: 1...100, step: 1) {
                    Text("\(control.name) brightness")
                } onEditingChanged: { editing in
                    dragging = editing
                    if !editing { home.setBrightness(Int(level), for: control.id) }
                }
                .padding(.leading, 40)
            }
        }
        .onAppear { level = Double(max(control.brightness ?? 1, 1)) }
        .onChange(of: control.brightness) { _, value in
            if !dragging { level = Double(max(value ?? 1, 1)) }
        }
    }
}

// MARK: - Dashboard card

/// The Dashboard's lights card: the evening and bedtime scenes plus the living-room reading.
/// It appears only after HomeKit access was granted on the HomeKit page, so the Dashboard never asks.
struct HomeLightsCard: View {
    @ObservedObject private var home = HomeController.shared
    @AppStorage(HomeControlRules.connectedKey, store: HouseHippoRuntime.defaults) private var connected = false
    @Environment(\.hippoTheme) private var theme
    var body: some View {
        // Nothing at all (and no Dashboard spacing) until HomeKit is connected and loaded.
        // The Dashboard starts HomeKit with startIfConnected(), since an absent view can't.
        if connected && home.status == .ready { card }
    }

    /// Starts HomeKit for the Dashboard on devices where Home access was already allowed.
    @MainActor static func startIfConnected() {
        guard HouseHippoRuntime.defaults.bool(forKey: HomeControlRules.connectedKey) else { return }
        HomeController.shared.start()
    }

    private var card: some View {
        let featured = home.scenes.filter(\.isFeatured)
        let shown = featured.isEmpty ? Array(home.scenes.prefix(2)) : featured
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Label(home.homeName, systemImage: "homekit").font(.headline)
                Spacer(minLength: 8)
                NavigationLink { HomeControlView() } label: { Label("All rooms", systemImage: "arrow.right") }
                    .buttonStyle(.borderless)
            }
            Text(HomeControlRules.lightSummary(home.controls)).font(.callout).foregroundStyle(.secondary)
            if let featuredClimate = HomeControlRules.featuredClimate(in: home.rooms), featuredClimate.climate.isReachable {
                climateLine(room: featuredClimate.room, climate: featuredClimate.climate)
            }
            if !shown.isEmpty {
                HippoGrid(minimum: 150, spacing: 10) {
                    ForEach(shown) { HomeSceneButton(scene: $0, home: home) }
                }
            }
        }
        .padding(16).hippoCard()
        .alert("HomeKit", isPresented: Binding(get: { home.message != nil }, set: { if !$0 { home.message = nil } })) {
            Button("OK") { home.message = nil }
        } message: { Text(home.message ?? "") }
    }

    private func climateLine(room: String, climate: HomeClimateSnapshot) -> some View {
        var parts = [room]
        if let celsius = climate.temperatureCelsius { parts.append(HomeControlRules.temperatureText(celsius: celsius)) }
        if let humidity = climate.humidityPercent { parts.append(HomeControlRules.humidityText(humidity)) }
        if let quality = climate.airQuality, quality != .unknown { parts.append("\(quality.label) air") }
        return Label(parts.joined(separator: " · "), systemImage: "thermometer.medium")
            .font(.callout)
            .foregroundStyle(climate.airQuality?.isConcerning == true ? Color.orange : Color.secondary)
    }
}
#endif
