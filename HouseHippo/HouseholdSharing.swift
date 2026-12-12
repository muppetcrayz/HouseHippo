import SwiftUI
import CloudKit
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@MainActor func acceptHousehold(_ metadata: CKShare.Metadata) {
    Task {
        do { try await CloudStore.shared.accept(metadata) }
        catch { CloudStore.shared.report(error) }
    }
}

#if os(macOS)
final class HouseHippoDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !HouseHippoRuntime.isUITesting else { return }
        NSApplication.shared.registerForRemoteNotifications(matching: [])
    }
    func application(_ application: NSApplication, userDidAcceptCloudKitShareWith metadata: CKShare.Metadata) { acceptHousehold(metadata) }
}
#else
final class HouseHippoDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        if !HouseHippoRuntime.isUITesting { application.registerForRemoteNotifications() }
        return true
    }
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = HouseholdSceneDelegate.self
        return configuration
    }
}
final class HouseholdSceneDelegate: NSObject, UIWindowSceneDelegate {
    func windowScene(_ windowScene: UIWindowScene, userDidAcceptCloudKitShareWith metadata: CKShare.Metadata) { acceptHousehold(metadata) }
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        if let metadata = options.cloudKitShareMetadata { acceptHousehold(metadata) }
    }
}
struct HouseholdShareSheet: UIViewControllerRepresentable {
    let share: CKShare
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIViewController(context: Context) -> UICloudSharingController {
        let controller = UICloudSharingController(share: share, container: CKContainer(identifier: CloudStore.containerID))
        controller.availablePermissions = [.allowPrivate, .allowReadWrite]
        controller.delegate = context.coordinator
        return controller
    }
    func updateUIViewController(_ controller: UICloudSharingController, context: Context) {}
    final class Coordinator: NSObject, UICloudSharingControllerDelegate {
        func itemTitle(for controller: UICloudSharingController) -> String? { "HouseHippo household" }
        func cloudSharingController(_ controller: UICloudSharingController, failedToSaveShareWithError error: Error) { Task { @MainActor in CloudStore.shared.report(error) } }
    }
}
#endif

struct CloudStatusView: View {
    @ObservedObject var calendar: DashboardCalendarStore
    @State private var configuringCalendar = false
    @State private var configuringHousehold = false
    @ObservedObject private var cloud = CloudStore.shared
    @State private var importingBackup = false
    @State private var exportingBackup = false
    @State private var backup = HouseholdBackupDocument()
    @State private var transferMessage: String?
    @State private var sharing = false
    @State private var invitationError: String?
    @State private var share: CKShare?
    #if os(macOS)
    @State private var sharingService: NSSharingService?
    #endif
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(cloud.status, systemImage: "icloud").font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            Text(cloud.householdConnection).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            if let date = cloud.lastSync { Text("Last synced \(date.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundStyle(.secondary) }
            Button(sharing ? "Preparing invitation…" : "Share household…") {
                sharing = true
                Task {
                    defer { sharing = false }
                    do {
                        let prepared = try await cloud.prepareShare()
                        #if os(macOS)
                        let provider = NSItemProvider()
                        provider.registerCloudKitShare(prepared, container: CKContainer(identifier: CloudStore.containerID))
                        guard let service = NSSharingService(named: .cloudSharing) else { return }
                        sharingService = service
                        service.perform(withItems: [provider])
                        #else
                        share = prepared
                        #endif
                    } catch { cloud.report(error); invitationError = CloudStore.cloudErrorDescription(error) }
                }
            }.disabled(sharing || cloud.loadError != nil)
            HStack {
                Button("Export backup…") {
                    do { backup = HouseholdBackupDocument(data: try cloud.exportBackup()); exportingBackup = true }
                    catch { transferMessage = error.localizedDescription }
                }
                Button("Import backup…") { importingBackup = true }
            }.disabled(cloud.loadError != nil)
            Text("Moving from an Xcode Mac build? Import its backup into the TestFlight app once to sync that content to your other TestFlight devices. Existing saved items are kept.")
                .font(.caption).foregroundStyle(.secondary)
            if let transferMessage { Text(transferMessage).font(.caption).textSelection(.enabled) }
            Button("Household Settings", systemImage: "person.2.badge.gearshape") { configuringHousehold = true }
            AppleSyncControls()
            Divider()
            Label("Dashboard Calendars", systemImage: "calendar").font(.headline)
            HStack {
                Button("Refresh calendars", systemImage: "arrow.clockwise") { calendar.reload() }
                Button("Calendars", systemImage: "gearshape") { configuringCalendar = true }
            }

            Text("Invite only someone you want to share your household with. Your household includes both members’ tasks, notes, meals and groceries; dashboard filters do not make personal tasks private.").font(.caption).foregroundStyle(.secondary)
        }
        .sheet(isPresented: $configuringHousehold) { HouseholdSettingsView().frame(minWidth: 340, minHeight: 500) }
        .sheet(isPresented: $configuringCalendar) { DashboardCalendarSettings(calendar: calendar) }
        .alert("Could not prepare invitation", isPresented: Binding(get: { invitationError != nil }, set: { if !$0 { invitationError = nil } })) {
            Button("OK") { invitationError = nil }
        } message: { Text(invitationError ?? "") }
        .fileExporter(isPresented: $exportingBackup, document: backup, contentType: .json, defaultFilename: "HouseHippo-backup") { result in
            if case .failure(let error) = result { transferMessage = error.localizedDescription }
        }
        .fileImporter(isPresented: $importingBackup, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let count = try cloud.importBackup(Data(contentsOf: url))
                transferMessage = "Processed \(count) records. Leave the app open while iCloud uploads the changes."
            } catch { transferMessage = error.localizedDescription }
        }
        #if os(iOS)
        .sheet(isPresented: Binding(get: { share != nil }, set: { if !$0 { share = nil } })) {
            if let share { HouseholdShareSheet(share: share) }
        }
        #endif
    }
}

extension CloudStore {
    func textBinding(_ key: String) -> Binding<String> {
        Binding(get: { (try? self.read(key)).flatMap { String(data: $0, encoding: .utf8) } ?? "" }, set: {
            do { try self.put(Data($0.utf8), key: key) } catch { self.report(error) }
        })
    }
}

struct HouseholdBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data = Data()
    init(data: Data = Data()) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct HouseholdSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var settings = HouseholdConfiguration()
    @State private var investment = "0.00"
    @State private var issue: String?
    @State private var loaded = false
    private let calendar = Calendar(identifier: .gregorian)
    private var prepared: HouseholdConfiguration? {
        guard loaded, let cents = MoneyEntry.amount(investment), cents >= 0 else { return nil }
        var result = settings
        result.ownerName = result.ownerName.trimmingCharacters(in: .whitespacesAndNewlines)
        result.partnerName = result.partnerName.trimmingCharacters(in: .whitespacesAndNewlines)
        result.workList = result.workList.trimmingCharacters(in: .whitespacesAndNewlines)
        result.defaultInvestmentCents = cents
        return result.isValid ? result : nil
    }
    var body: some View {
        NavigationStack {
            Form {
                Section("Household Members") {
                    HippoField("Household owner’s name", text: $settings.ownerName)
                    HippoField("Partner / second member’s name", text: $settings.partnerName)
                    Text("Names are labels. Renaming someone keeps their existing tasks, notifications, calendars and history assigned to them. This version supports two members plus Shared.").font(.caption).foregroundStyle(.secondary)
                }
                Section("Default Paycheck Estimates") {
                    HippoField(settings.ownerName + " · hourly rate ($)", text: $settings.ownerHourlyRate, prompt: "Optional")
                    HippoField(settings.ownerName + " · take-home %", text: $settings.ownerTakeHomePercent)
                    HippoField(settings.partnerName + " · hourly rate ($)", text: $settings.partnerHourlyRate, prompt: "Optional")
                    HippoField(settings.partnerName + " · take-home %", text: $settings.partnerTakeHomePercent)
                    Text("Used when adding new paycheck estimates. Existing paycheck entries keep their saved rates. Leave rates blank to enter them individually. Configure pay-period frequency and payday in Budget.").font(.caption).foregroundStyle(.secondary)
                }
                Section("Budget Defaults") {
                    HippoField("Investment per new period ($)", text: $investment)
                    DatePicker("Budget window starts", selection: Binding(get: { settings.budgetStart }, set: { settings.budgetStartDay = MoneyEntry.dayString($0) }), displayedComponents: .date)
                    DatePicker("Budget window ends", selection: Binding(get: {
                        calendar.date(byAdding: .day, value: -1, to: settings.budgetEnd)!
                    }, set: { settings.budgetEndDay = MoneyEntry.dayString(calendar.date(byAdding: .day, value: 1, to: $0)!) }), displayedComponents: .date)
                    Text("The budget window controls which recurring series appear and are imported. Existing bills and saved budgets are kept when you change it.").font(.caption).foregroundStyle(.secondary)
                }
                Section("Task Compatibility") {
                    Toggle("Treat midnight tasks as all day", isOn: $settings.midnightTasksAreAllDay)
                    Toggle("Apply legacy household list rules", isOn: $settings.applyLegacyListRules)
                    Text("Legacy list rules assign Personal / Chores and treat imported Errands / One-off task lists as flexible. Keep these on to preserve the original household’s conventions; new households start with both off.").font(.caption).foregroundStyle(.secondary)
                }
                Section("Workday Deferrals") {
                    HippoField("Work list name", text: $settings.workList, prompt: "Leave blank to disable")
                    Text("Move to tomorrow skips these nonworking days for tasks in this list. Other lists still move to the next calendar day.").font(.caption).foregroundStyle(.secondary)
                    ForEach(1...7, id: \.self) { day in
                        Toggle(calendar.weekdaySymbols[day - 1], isOn: Binding(get: {
                            settings.nonWorkingWeekdays.contains(day)
                        }, set: { enabled in
                            settings.nonWorkingWeekdays.removeAll { $0 == day }
                            if enabled { settings.nonWorkingWeekdays.append(day); settings.nonWorkingWeekdays.sort() }
                        }))
                    }
                    Text("Leave at least one working day.").font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    Text("These settings are shared with your household and included in backups. The person using each device and calendar selections remain device-specific. Amounts are currently in US dollars.").font(.caption).foregroundStyle(.secondary)
                }
            }.hippoForm()
            .navigationTitle("Household Settings")
            .task {
                do {
                    settings = try CloudStore.shared.householdConfiguration()
                    investment = String(format: "%.2f", Double(settings.defaultInvestmentCents) / 100)
                    loaded = true
                } catch { issue = error.localizedDescription }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard let prepared else { return }
                        do { try CloudStore.shared.saveHouseholdConfiguration(prepared); dismiss() }
                        catch { issue = error.localizedDescription }
                    }.disabled(prepared == nil)
                }
            }
            .alert("Household Settings", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
                Button("OK") { issue = nil }
            } message: { Text(issue ?? "") }
        }
    }
}


struct AppSettingsView: View {
    var body: some View {
        NavigationStack { AppSettingsContent() }
        #if os(macOS)
        .frame(width: 640, height: 650)
        #endif
    }
}

/// Settings without its own navigation stack, so the iPhone and iPad More page can push it.
struct AppSettingsContent: View {
    @StateObject private var calendar = DashboardCalendarStore()
    @ObservedObject private var cloud = CloudStore.shared
    var body: some View {
        ScrollView {
            CloudStatusView(calendar: calendar).padding(24)
        }
        .hippoCanvasBackground()
        .navigationTitle("Settings")
        .defaultAppStorage(HouseHippoRuntime.defaults)
        .onChange(of: cloud.revision) { _, _ in cloud.refreshHouseholdConfigurationCache() }
    }
}
