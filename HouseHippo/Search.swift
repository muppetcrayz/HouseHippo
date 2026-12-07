import SwiftUI

/// One search field for the whole household: tasks, notes, Life Management records, finances, inventory and meals.
struct HouseholdSearchView: View {
    @EnvironmentObject private var store: ReminderStore
    @ObservedObject private var cloud = CloudStore.shared
    @State private var query = ""
    @State private var items: [HouseholdSearch.Item] = []
    @State private var issue: String?
    @State private var kindFilter: HouseholdSearch.Kind?
    @State private var expanded: Set<HouseholdSearch.Kind> = []
    @State private var editingTask: Reminder?
    @State private var editingNote: HouseNote?
    @State private var editingCapture: InboxCapture?
    @State private var editingGrocery: GroceryItem?
    private static let collapsedCount = 5

    var body: some View {
        let results = HouseholdSearch.search(query, in: items)
        let sections = HouseholdSearch.sections(results)
        let shown = sections.filter { kindFilter == nil || $0.kind == kindFilter }
        return HippoCanvas {
            HippoPageHeader(title: "Search", summary: summary(results)) {
                if !sections.isEmpty {
                    Picker("Show", selection: $kindFilter) {
                        Text("Everything").tag(Optional<HouseholdSearch.Kind>.none)
                        ForEach(sections, id: \.kind) { section in
                            Text("\(section.kind.title) (\(section.results.count))").tag(Optional(section.kind))
                        }
                    }.fixedSize()
                }
            }
            if let issue { HippoNotice(text: issue, icon: "exclamationmark.triangle", accent: .orange) }
            if HouseholdSearch.tokens(in: query).isEmpty {
                HippoEmptyState(title: "Search the whole household", icon: "magnifyingglass",
                                message: "Find tasks, notes, Waiting For updates, checklists, groceries, dinners, Last Time markers, borrowed items, money, bills, debts and inventory records in one place.")
                    .hippoCard()
            } else if shown.isEmpty {
                HippoNotice(text: "No matches for “\(query.trimmingCharacters(in: .whitespaces))”. Every word must appear in the record.", icon: "magnifyingglass", accent: .secondary)
            } else {
                ForEach(shown, id: \.kind) { section in
                    resultSection(section.kind, section.results)
                }
            }
        }
        .hippoCanvasPage("Search")
        .searchable(text: $query, prompt: "Tasks, notes, records, bills…")
        .onChange(of: query) { _, _ in kindFilter = nil; expanded = [] }
        .task { reload() }
        .onChange(of: cloud.revision) { _, _ in reload() }
        .onChange(of: store.reminders) { _, _ in reload() }
        .sheet(item: $editingTask) { ReminderEditor(reminder: $0).frame(minWidth: 340, minHeight: 500) }
        .sheet(item: $editingNote) { NoteEditor(note: $0) }
        .sheet(item: $editingCapture) { InboxCaptureEditor(capture: $0).frame(minWidth: 340, minHeight: 450) }
        .sheet(item: $editingGrocery) { GroceryEditor(item: $0).frame(minWidth: 340, minHeight: 260) }
    }

    private func summary(_ results: [HouseholdSearch.Result]) -> Text {
        if HouseholdSearch.tokens(in: query).isEmpty {
            return Text(items.count == 1 ? "1 record searchable" : "\(items.count) records searchable")
        }
        return Text(results.count == 1 ? "1 match" : "\(results.count) matches")
    }

    private func resultSection(_ kind: HouseholdSearch.Kind, _ results: [HouseholdSearch.Result]) -> some View {
        let showAll = expanded.contains(kind) || kindFilter == kind
        let visible = showAll ? results : Array(results.prefix(Self.collapsedCount))
        return VStack(alignment: .leading, spacing: 10) {
            HippoSectionHeader(title: kind.title, icon: kind.icon, count: results.count) {
                if results.count > Self.collapsedCount && kindFilter == nil {
                    Button(showAll ? "Show fewer" : "Show all \(results.count)") {
                        if showAll { expanded.remove(kind) } else { expanded.insert(kind) }
                    }.buttonStyle(.borderless)
                }
            }
            VStack(spacing: 0) {
                ForEach(Array(visible.enumerated()), id: \.element.id) { index, result in
                    if index > 0 { Divider().padding(.leading, 46) }
                    row(result)
                }
            }.hippoCard()
        }
    }

    @ViewBuilder private func row(_ result: HouseholdSearch.Result) -> some View {
        switch result.item.target {
        case .task(let id):
            Button { editingTask = store.reminders.first { $0.id == id } } label: { rowLabel(result) }.buttonStyle(.plain)
        case .note(let id):
            Button { open { try cloud.note(id: id) } into: { editingNote = $0 } } label: { rowLabel(result) }.buttonStyle(.plain)
        case .inbox(let id):
            Button { open { try cloud.inboxCaptures().first { $0.id == id } } into: { editingCapture = $0 } } label: { rowLabel(result) }.buttonStyle(.plain)
        case .grocery(let id):
            Button { open { try cloud.groceries().first { $0.id == id } } into: { editingGrocery = $0 } } label: { rowLabel(result) }.buttonStyle(.plain)
        default:
            NavigationLink { destination(result.item.target) } label: { rowLabel(result) }.buttonStyle(.plain)
        }
    }

    private func open<T>(_ load: () throws -> T?, into show: (T) -> Void) {
        do {
            if let value = try load() { show(value) } else { issue = "That record is no longer available." }
        } catch { issue = error.localizedDescription }
    }

    @ViewBuilder private func destination(_ target: HouseholdSearch.Target) -> some View {
        switch target {
        case .waiting(let id):
            if let record = (try? cloud.waitingRecords(includeResolved: true))?.first(where: { $0.id == id }) {
                WaitingRecordView(record: record)
            } else { unavailable }
        case .inventory(let id):
            if let collection = (try? cloud.inventoryCollections())?.first(where: { $0.id == id }) {
                InventoryCollectionView(collection: collection)
            } else { unavailable }
        case .meal(let date): MealsPage(initialWeek: date)
        case .checklists: ChecklistsView()
        case .lastTime: LastTimeView()
        case .borrowing: BorrowingLendingView()
        case .finances: FinancesView()
        case .budget: RecurringBillsView()
        case .task, .note, .inbox, .grocery: unavailable
        }
    }

    private var unavailable: some View {
        HippoCanvas { HippoNotice(text: "That record is no longer available.", icon: "exclamationmark.triangle", accent: .orange) }
    }

    private func rowLabel(_ result: HouseholdSearch.Result) -> some View {
        let item = result.item
        let words = HouseholdSearch.tokens(in: query)
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: item.kind.icon).foregroundStyle(.teal).frame(width: 22).padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(Self.highlighted(item.title.isEmpty ? "Untitled" : item.title, words: words))
                        .font(.headline).foregroundStyle(item.status == nil ? .primary : .secondary)
                        .lineLimit(2)
                    if let status = item.status {
                        Text(status).font(.caption2.bold()).foregroundStyle(.secondary)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.12), in: Capsule())
                    }
                }
                if !item.subtitle.isEmpty {
                    Text(Self.highlighted(item.subtitle, words: words)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                if let snippet = result.snippet {
                    Text(Self.highlighted(snippet, words: words)).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary).padding(.top, 4)
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel([item.title, item.status, item.kind.title, item.subtitle, result.snippet].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
    }

    /// Bolds each query word where it appears, ignoring case and accents.
    static func highlighted(_ text: String, words: [String]) -> AttributedString {
        var attributed = AttributedString(text)
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        for word in words {
            var searchStart = text.startIndex
            while searchStart < text.endIndex, let range = text.range(of: word, options: options, range: searchStart..<text.endIndex) {
                if let lower = AttributedString.Index(range.lowerBound, within: attributed),
                   let upper = AttributedString.Index(range.upperBound, within: attributed) {
                    attributed[lower..<upper].inlinePresentationIntent = .stronglyEmphasized
                    attributed[lower..<upper].foregroundColor = .primary
                }
                searchStart = range.upperBound
            }
        }
        return attributed
    }

    private func reload() {
        do {
            var source = HouseholdSearch.Source()
            source.tasks = store.reminders
            source.notes = try cloud.notes()
            source.waitingRecords = try cloud.waitingRecords(includeResolved: true)
            source.waitingUpdates = try cloud.allWaitingUpdates()
            source.checklists = try cloud.checklists()
            source.inbox = try cloud.inboxCaptures()
            source.groceries = try cloud.groceries()
            source.dinners = try cloud.plannedDinners()
            source.lastTime = try cloud.lastTimeEntries()
            source.borrowed = try cloud.borrowedItems()
            source.money = try cloud.moneyEntries()
            source.debts = try cloud.debts()
            source.bills = try cloud.paymentsDue()
            source.recurringBills = try cloud.recurringBills()
            source.inventoryCollections = try cloud.inventoryCollections()
            source.inventoryRecords = try cloud.allInventoryRecords()
            items = HouseholdSearch.items(from: source)
            issue = nil
        } catch {
            issue = "Some records could not be read for search. " + error.localizedDescription
        }
    }
}
