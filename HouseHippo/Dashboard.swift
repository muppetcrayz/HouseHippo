import SwiftUI
import Combine

struct HomeDashboard: View {
    @Environment(\.hippoTheme) private var theme
    @EnvironmentObject private var store: ReminderStore
    @ObservedObject private var cloud = CloudStore.shared
    @AppStorage("househippo.person") private var person = Reminder.Owner.me.rawValue
    @StateObject private var calendar = DashboardCalendarStore()
    @State private var now = Date()
    @State private var search = ""
    @State private var followUps: [WaitingRecord] = []
    @State private var followUpIssue: String?
    @State private var editing: Reminder?
    @State private var randomPick: Reminder?
    @State private var randomToday = false
    @State private var customizing = false
    @AppStorage(DashboardLayout.orderKey, store: HouseHippoRuntime.defaults) private var sectionOrder = ""
    @AppStorage(DashboardLayout.hiddenKey, store: HouseHippoRuntime.defaults) private var hiddenSections = ""
    var navigate: (Int) -> Void
    private var owner: Reminder.Owner { Reminder.Owner(rawValue: person) ?? .me }
    private var personalTasks: [Reminder] {
        store.reminders.filter { !$0.isNotification && ($0.owner == .shared || $0.owner == owner) }
    }
    private var visible: [Reminder] {
        personalTasks.filter { search.isEmpty || ($0.title + " " + $0.list).localizedCaseInsensitiveContains(search) }
    }
    private var dinner: String {
        (try? cloud.read(MealWeek.storageKey(for: now))).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }
    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: now)
        return hour < 12 ? "Good morning" : hour < 17 ? "Good afternoon" : "Good evening"
    }
    var body: some View {
        // Sort the combined pool so overdue tasks follow the same dashboard ordering.
        let tasks = visible
        let today = tasks.filter { $0.isOnTodayDashboard(at: now) }.sorted(by: Reminder.dashboardOrderedBefore)
        let flexible = tasks.filter { $0.isAvailableFlexible(at: now) }.sorted(by: Reminder.flexibleOrderedBefore)
        return NavigationStack {
            GeometryReader { geometry in
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        header
                        let wide = geometry.size.width >= 880
                        let layout = DashboardLayout(storedOrder: sectionOrder, storedHidden: hiddenSections)
                        ForEach(DashboardLayout.rows(layout.visible), id: \.self) { row in
                            if row.count == 2 {
                                // Calendars and dinner sit side by side on wide windows when next to each other.
                                let pairLayout = wide
                                    ? AnyLayout(HStackLayout(alignment: .top, spacing: 12))
                                    : AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                                pairLayout {
                                    ForEach(row, id: \.self) { section in
                                        dashboardSection(section, today: today, flexible: flexible)
                                            .frame(width: wide && section == .dinner ? 260 : nil)
                                    }
                                }
                            } else if let section = row.first {
                                dashboardSection(section, today: today, flexible: flexible)
                            }
                        }
                    }.padding(20)
                }
            }
            .hippoCanvasBackground()
            .navigationTitle("Dashboard")
            .searchable(text: $search, prompt: "Find a task")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Customize Dashboard", systemImage: "slider.horizontal.3") { customizing = true }
                        .help("Choose and order Dashboard sections")
                }
            }
            .sheet(isPresented: $customizing) {
                DashboardCustomizeSheet(sectionOrder: $sectionOrder, hiddenSections: $hiddenSections)
            }
            .sheet(item: $editing) { ReminderEditor(reminder: $0).frame(minWidth: 340, minHeight: 500) }
            .sheet(item: $randomPick) { task in
                RandomPickSheet(task: task, candidates: {
                    randomToday ? today.filter { $0.isEligibleForTodayRandom(at: Date()) } : flexible.filter { $0.isAvailableFlexible(at: Date()) }
                })
            }
            .task { do { try cloud.migrateMealDates() } catch { cloud.report(error) } }
            #if os(iOS)
            .task { HomeLightsCard.startIfConnected() }
            #endif
            .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { now = $0 }
            .onAppear { now = Date(); reloadFollowUps() }
            .onChange(of: cloud.revision) { _, _ in reloadFollowUps() }
        }
    }
    @ViewBuilder private func dashboardSection(_ section: DashboardSection, today: [Reminder], flexible: [Reminder]) -> some View {
        switch section {
        case .quickCapture: QuickCaptureCard()
        case .homeKit:
            #if os(iOS)
            // Shown only once HomeKit access was granted from More → HomeKit.
            HomeLightsCard()
            #else
            EmptyView()
            #endif
        case .calendars:
            DashboardCalendar(calendar: calendar, now: now).frame(maxWidth: .infinity, alignment: .leading)
        case .dinner: dinnerCard
        case .followUps: followUpBoard
        case .todayTasks: taskBoard("Today's Tasks", icon: "sun.max", tasks: today, accent: theme.accent, todayRandom: true)
        case .flexibleTasks: taskBoard("Flexible Tasks", icon: "leaf", tasks: flexible, accent: .orange)
        }
    }
    private func reloadFollowUps() {
        do { followUps = try cloud.waitingRecords(); followUpIssue = nil }
        catch { followUpIssue = error.localizedDescription }
    }
    private var followUpBoard: some View {
        let due = followUps.filter { $0.needsFollowUp(at: now) }.sorted { ($0.followUpDate ?? .distantFuture) < ($1.followUpDate ?? .distantFuture) }
        return VStack(alignment: .leading, spacing: 12) {
            if let followUpIssue { Text(followUpIssue).foregroundStyle(.red) }
            if !due.isEmpty {
                boardTitle("Follow-ups", icon: "clock.badge.exclamationmark", count: due.count, accent: .orange)
                ForEach(due) { record in
                    NavigationLink { WaitingRecordView(record: record) } label: {
                        HStack {
                            Text(record.title).font(.headline)
                            Spacer()
                            if let date = record.followUpDate { Text(date.formatted(date: .abbreviated, time: .omitted)).font(.caption) }
                            Image(systemName: "chevron.right")
                        }.padding(16).hippoCard()
                    }.buttonStyle(.plain)
                }
            }
        }
    }
    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center) { welcome; Spacer(minLength: 20); profile }
                VStack(alignment: .leading, spacing: 12) { welcome; profile }
            }
            HStack(spacing: 10) {
                Spacer(minLength: 8)
                Button("Add task", systemImage: "plus") {
                    var task = Reminder(title: "", message: "", date: Calendar.current.startOfDay(for: Date()), frequency: .once)
                    task.kind = .task; task.owner = owner
                    task.allDay = true // Match the Tasks page's Add task.
                    editing = task
                }.buttonStyle(.borderedProminent)
            }
            HStack(spacing: 12) {
                NavigationLink { InboxView() } label: { Label("Inbox", systemImage: "tray") }
                NavigationLink { HouseholdReviewView() } label: { Label("Weekly review", systemImage: "calendar.badge.checkmark") }
            }.buttonStyle(.bordered)
        }
    }
    private var welcome: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(greeting), \(owner.displayName)").font(.system(.largeTitle, design: .rounded).bold())
            Text(now.formatted(.dateTime.weekday(.wide).month(.wide).day())).foregroundStyle(.secondary)
        }
    }
    private var profile: some View {
        Picker("Viewing as", selection: $person) {
            Text(Reminder.Owner.me.displayName).tag(Reminder.Owner.me.rawValue)
            Text(Reminder.Owner.husband.displayName).tag(Reminder.Owner.husband.rawValue)
        }.pickerStyle(.segmented).frame(width: 170)
    }
    private func taskBoard(_ title: String, icon: String, tasks: [Reminder], accent: Color, todayRandom: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack { boardTitle(title, icon: icon, count: tasks.count, accent: accent); Spacer(); randomButton(tasks, title: title, todayRandom: todayRandom) }
                VStack(alignment: .leading, spacing: 8) { boardTitle(title, icon: icon, count: tasks.count, accent: accent); randomButton(tasks, title: title, todayRandom: todayRandom) }
            }
            if tasks.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle").foregroundStyle(accent)
                    Text(search.isEmpty ? "All clear here. Your other tasks are in Tasks." : "No matching tasks in this list.").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                }.padding(16).background(.background, in: RoundedRectangle(cornerRadius: 14))
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 12)], alignment: .leading, spacing: 12) {
                    ForEach(tasks) { task in DashboardTaskCard(task: task, accent: accent, now: now, open: { editing = task }) }
                }
            }
        }
    }
    private func boardTitle(_ title: String, icon: String, count: Int, accent: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(accent)
            Text(title).font(.title3.bold())
            Text(count, format: .number).font(.caption.bold()).padding(.horizontal, 8).padding(.vertical, 3).background(accent.opacity(0.1), in: Capsule())
        }
    }
    private func randomButton(_ tasks: [Reminder], title: String, todayRandom: Bool) -> some View {
        Button("Random pick", systemImage: "dice") {
            randomToday = todayRandom
            randomPick = tasks.filter { !todayRandom || $0.isEligibleForTodayRandom(at: now) }.randomElement()
        }
            .buttonStyle(.bordered)
            .disabled(!tasks.contains { !todayRandom || $0.isEligibleForTodayRandom(at: now) })
            .accessibilityLabel("Pick a random task from " + title)
    }
    private var dinnerCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Tonight's Dinner", systemImage: "fork.knife").font(.headline)
            Text(dinner.isEmpty ? "What sounds good tonight?" : dinner).font(.callout).foregroundStyle(dinner.isEmpty ? .secondary : .primary).lineLimit(3)
            Button("Plan meals", systemImage: "arrow.right") { navigate(5) }.buttonStyle(.borderless)
            Spacer(minLength: 0)
        }.frame(maxWidth: .infinity, minHeight: 110, alignment: .topLeading).padding(16)
            .background(.background, in: RoundedRectangle(cornerRadius: 14))
    }

}

/// A random pick shows only the task's name and a way to finish it; full details stay in the editor.
struct RandomPickSheet: View {
    @EnvironmentObject private var store: ReminderStore
    @Environment(\.dismiss) private var dismiss
    let candidates: () -> [Reminder]
    @State private var task: Reminder
    @State private var completing = false

    init(task: Reminder, candidates: @escaping () -> [Reminder]) {
        _task = State(initialValue: task)
        self.candidates = candidates
    }

    var body: some View {
        VStack(spacing: 20) {
            Label("Random Pick", systemImage: "dice").font(.headline).foregroundStyle(.tint)
            Text(task.title).font(.system(.title, design: .rounded).bold()).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("random-task-selection")
            Button {
                completing = true
                Task {
                    // Complete the latest saved version in case it synced while the sheet was open.
                    await store.complete(store.reminders.first { $0.id == task.id } ?? task)
                    dismiss()
                }
            } label: {
                Label("Mark done", systemImage: "checkmark.circle").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .disabled(completing)
            Button("Pick again", systemImage: "dice") {
                if let next = candidates().filter({ $0.id != task.id }).randomElement() { task = next }
            }
            .buttonStyle(.bordered).controlSize(.large)
            .disabled(completing || !candidates().contains { $0.id != task.id })
            Button("Not now") { dismiss() }.buttonStyle(.borderless).keyboardShortcut(.cancelAction)
        }
        .padding(28)
        .frame(minWidth: 320, maxWidth: 420)
        .presentationDetents([.medium])
    }
}

private struct DashboardTaskCard: View {
    @EnvironmentObject private var store: ReminderStore
    let task: Reminder
    let accent: Color
    let now: Date
    let open: () -> Void
    private var overdue: Bool { task.isOverdue(at: now) }
    private var cardAccent: Color { overdue ? .red : accent }
    var body: some View {
        HStack(spacing: 0) {
            Button { Task { await store.complete(task) } } label: {
                Image(systemName: "circle").font(.title2).foregroundStyle(cardAccent)
                    .frame(width: 44).frame(maxHeight: .infinity).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("Complete " + task.title)
            Button(action: open) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(task.title).font(.headline).foregroundStyle(overdue ? .red : .primary).lineLimit(2)
                    Text(task.summary).font(.caption).foregroundStyle(overdue ? .red : .secondary).lineLimit(2)
                    HStack(spacing: 6) {
                        Text(task.list).lineLimit(1)
                        Text("·")
                        Text(task.owner.displayName)
                    }.font(.caption2).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, minHeight: 74, alignment: .leading).padding(.vertical, 10).padding(.trailing, 12).contentShape(Rectangle())
            }.buttonStyle(.plain).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(.background, in: RoundedRectangle(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(overdue ? Color.red.opacity(0.4) : Color.primary.opacity(0.08)) }
        .contextMenu {
            if task.canMoveToTomorrow {
                Button("Move to tomorrow", systemImage: "calendar.badge.clock") { Task { await store.moveToTomorrow(task) } }
            }
            if task.nextRepeatDate(at: now) != nil {
                Button("Move to next repeat", systemImage: "calendar.badge.arrow.right") { Task { await store.moveToNextRepeat(task) } }
            }
            if task.isFlexibleTask && !task.completed {
                Button("Convert to Waiting For", systemImage: "clock") { Task { await store.convertToWaitingFor(task) } }
            }
            Button("Delete task", role: .destructive) { Task { await store.delete(task) } }
        }
    }
}

struct HouseholdReviewView: View {
    @EnvironmentObject private var store: ReminderStore
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var cloud = CloudStore.shared
    @StateObject private var calendars = DashboardCalendarStore(scope: .upcomingWeek)
    @State private var now = Date()
    @State private var payments: [PaymentDue] = []
    @State private var recurring: [ReviewBill] = []
    @State private var waiting: [WaitingRecord] = []
    @State private var borrowed: [BorrowedItem] = []
    @State private var meals: [ReviewMeal] = []
    @State private var issue: String?
    @State private var editingTask: Reminder?
    private struct ReviewMeal: Identifiable {
        let date: Date
        let plan: String
        var id: Date { date }
    }
    private struct ReviewBill: Identifiable {
        let bill: RecurringBill
        let date: Date
        var id: String { bill.id.uuidString + ":" + String(date.timeIntervalSinceReferenceDate) }
    }
    private var overdueTasks: [Reminder] {
        store.reminders.filter { !$0.isNotification && !$0.completed && $0.deletedAt == nil && $0.isOverdue(at: now) }
            .sorted(by: Reminder.dashboardOrderedBefore)
    }
    var body: some View {
        HippoCanvas {
            HippoPageHeader(title: "Weekly Review", summary: Text("Shared household · next 7 days from \(now.formatted(date: .abbreviated, time: .omitted))")) {
                Button("Refresh", systemImage: "arrow.clockwise") { now = Date(); reload(); calendars.reload(at: now) }
            }
            if let issue { HippoNotice(text: issue, icon: "exclamationmark.triangle", accent: .orange) }
            DashboardCalendar(calendar: calendars, now: now)
            reviewSection("Overdue tasks", icon: "checklist", count: overdueTasks.count) {
                if overdueTasks.isEmpty { clear("No overdue tasks.") }
                ForEach(overdueTasks) { task in
                    Button { editingTask = task } label: {
                        reviewRow(task.title, detail: "\(task.owner.displayName) · \(task.effectiveDate.formatted(date: .abbreviated, time: .omitted))")
                    }.buttonStyle(.plain)
                }
            }
            reviewSection("Bills", icon: "creditcard", count: payments.count + recurring.count) {
                Text("Unpaid one-off bills overdue or due in the next 7 days, plus scheduled recurring bills. Recurring bills are assumed paid.")
                    .font(.caption).foregroundStyle(.secondary)
                if payments.isEmpty && recurring.isEmpty { clear("No bills in this window.") }
                ForEach(payments) { payment in
                    NavigationLink { FinancesView() } label: {
                        reviewRow(payment.title, detail: "\(payment.date.formatted(date: .abbreviated, time: .omitted)) · \(MoneyEntry.money(payment.cents))" + (payment.date < Calendar.current.startOfDay(for: now) ? " · Overdue" : ""))
                    }.buttonStyle(.plain)
                }
                ForEach(recurring) { occurrence in
                    NavigationLink { RecurringBillsView() } label: {
                        reviewRow(occurrence.bill.title, detail: "\(occurrence.date.formatted(date: .abbreviated, time: .omitted)) · \(MoneyEntry.money(occurrence.bill.cents)) · Recurring")
                    }.buttonStyle(.plain)
                }
            }
            reviewSection("Waiting For", icon: "clock", count: waiting.count) {
                Text("Follow-ups due now, or records without a follow-up date that have been quiet for at least 7 days.")
                    .font(.caption).foregroundStyle(.secondary)
                if waiting.isEmpty { clear("Nothing needs chasing.") }
                ForEach(waiting) { record in
                    NavigationLink { WaitingRecordView(record: record) } label: {
                        reviewRow(record.title, detail: record.followUpDate.map { "Follow up " + $0.formatted(date: .abbreviated, time: .omitted) } ?? "No update in at least 7 days")
                    }.buttonStyle(.plain)
                }
            }
            reviewSection("Borrowing & Lending", icon: "arrow.left.arrow.right", count: borrowed.count) {
                Text("All outstanding items; no return deadlines are assumed.").font(.caption).foregroundStyle(.secondary)
                if borrowed.isEmpty { clear("Everything has been returned.") }
                ForEach(borrowed) { item in
                    NavigationLink { BorrowingLendingView() } label: {
                        reviewRow(item.item, detail: "\(item.person) · \(item.direction.label)")
                    }.buttonStyle(.plain)
                }
            }
            reviewSection("Meals · next 7 days", icon: "fork.knife", count: meals.count) {
                let week = HouseholdReview.upcomingMealDays(from: now)
                Text("\(week[0].formatted(date: .abbreviated, time: .omitted)) – \(week[6].formatted(date: .abbreviated, time: .omitted)) · Starting tomorrow")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(meals) { meal in
                    reviewRow(meal.date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()), detail: meal.plan.isEmpty ? "Dinner not planned" : meal.plan)
                }
                NavigationLink { MealsPage(initialWeek: week[0]) } label: { Label("Plan meals", systemImage: "arrow.right") }
            }
            NavigationLink { InboxView() } label: { Label("Sort the household inbox", systemImage: "tray") }
        }.hippoCanvasPage("Weekly Review")
        .task { reload() }
        .onChange(of: cloud.revision) { _, _ in reload() }
        .onChange(of: scenePhase) { _, phase in if phase == .active { now = Date(); reload() } }
        .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { value in
            let changedDay = !Calendar.current.isDate(now, inSameDayAs: value)
            now = value
            if changedDay { reload() }
        }
        .sheet(item: $editingTask) { ReminderEditor(reminder: $0).frame(minWidth: 340, minHeight: 500) }
    }
    private func reviewSection<Content: View>(_ title: String, icon: String, count: Int, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(title, systemImage: icon).font(.title3.bold())
                Text(count, format: .number).font(.caption).foregroundStyle(.secondary)
            }
            content()
        }.padding(16).hippoCard()
    }
    private func reviewRow(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).foregroundStyle(.primary)
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
    }
    private func clear(_ message: String) -> some View { Text(message).foregroundStyle(.secondary).font(.callout) }
    private func reload() {
        do {
            try cloud.migrateMealDates()
            let start = Calendar.current.startOfDay(for: now)
            let end = HouseholdReview.end(from: now)
            let loadedPayments = try cloud.paymentsDue().filter { $0.paidAt == nil && $0.date < end }.sorted { $0.date < $1.date }
            let loadedRecurring = try cloud.recurringBills().flatMap { bill in
                bill.occurrences(from: start, to: end).map { ReviewBill(bill: bill, date: $0) }
            }.sorted { $0.date < $1.date }
            var loadedWaiting: [WaitingRecord] = []
            for record in try cloud.waitingRecords() {
                if HouseholdReview.needsAttention(record, updates: try cloud.waitingUpdates(for: record.id), at: now) { loadedWaiting.append(record) }
            }
            let loadedBorrowed = try cloud.borrowedItems().filter { $0.returnedAt == nil }
            let loadedMeals = try HouseholdReview.upcomingMealDays(from: now).map { date in
                let text = try cloud.read(MealWeek.storageKey(for: date)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
                return ReviewMeal(date: date, plan: text.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            payments = loadedPayments; recurring = loadedRecurring; waiting = loadedWaiting
            borrowed = loadedBorrowed; meals = loadedMeals; issue = nil
        } catch { issue = "Could not refresh the review. " + error.localizedDescription }
    }
}

/// Turn Dashboard sections on or off and drag them into a new order. Saved on this device only.
struct DashboardCustomizeSheet: View {
    @Binding var sectionOrder: String
    @Binding var hiddenSections: String
    @Environment(\.dismiss) private var dismiss
    private var layout: DashboardLayout { DashboardLayout(storedOrder: sectionOrder, storedHidden: hiddenSections) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(layout.order) { section in
                        Toggle(isOn: Binding(get: { !layout.hidden.contains(section) }, set: { setVisible($0, section) })) {
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Image(systemName: section.icon).foregroundStyle(.tint).frame(width: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(section.title)
                                    if let note = section.note {
                                        Text(note).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        .accessibilityIdentifier("dashboard-section-" + section.rawValue)
                    }
                    .onMove(perform: move)
                } footer: {
                    Text("Drag sections to reorder them, and turn off any you don't want. Today's Calendars and Tonight's Dinner share a row on wide windows when they're next to each other. This layout is saved on this device only.")
                }
                Section {
                    Button("Reset to default", systemImage: "arrow.counterclockwise") {
                        sectionOrder = ""; hiddenSections = ""
                    }.disabled(layout.isDefault)
                }
            }
            #if os(iOS)
            .environment(\.editMode, .constant(.active))
            #endif
            .navigationTitle("Customize Dashboard")
            .hippoInlineTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, idealWidth: 460, minHeight: 480, idealHeight: 540)
        #endif
    }

    private func move(from source: IndexSet, to destination: Int) {
        var updated = layout
        updated.order.move(fromOffsets: source, toOffset: destination)
        save(updated)
    }

    private func setVisible(_ visible: Bool, _ section: DashboardSection) {
        var updated = layout
        if visible { updated.hidden.remove(section) } else { updated.hidden.insert(section) }
        save(updated)
    }

    private func save(_ updated: DashboardLayout) {
        sectionOrder = updated.storedOrder
        hiddenSections = updated.storedHidden
    }
}
