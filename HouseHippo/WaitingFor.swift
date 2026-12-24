import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct WaitingForView: View {
    @Environment(\.hippoTheme) private var theme
    @ObservedObject private var cloud = CloudStore.shared
    @AppStorage("househippo.waiting.sort") private var sort = "Recent"
    @State private var records: [WaitingRecord] = []
    @State private var showResolved = false
    @State private var updates: [UUID: [WaitingUpdate]] = [:]
    @State private var selection: UUID?
    @State private var search = ""
    @State private var adding = false
    @State private var issue: String?
    private func latest(_ record: WaitingRecord) -> Date { updates[record.id]?.first?.date ?? record.createdAt }
    private var visible: [WaitingRecord] {
        let matching = records.filter { record in
            search.isEmpty || record.title.localizedCaseInsensitiveContains(search) || (updates[record.id] ?? []).contains { $0.text.localizedCaseInsensitiveContains(search) }
        }
        return matching.sorted { sort == "Quiet" ? latest($0) < latest($1) : latest($0) > latest($1) }
    }
    var body: some View {
        GeometryReader { proxy in
            if proxy.size.width >= 760 { split } else { stacked }
        }
        .hippoCanvasBackground()
        .hippoCanvasPage("Waiting For")
        .searchable(text: $search, prompt: "Search records")
        .toolbar { ToolbarItem(placement: .primaryAction) { Button("Add record", systemImage: "plus") { adding = true } } }
        .onChange(of: showResolved) { _, _ in reload() }
        .task { reload() }
        .onChange(of: cloud.revision) { _, _ in reload() }
        .sheet(isPresented: $adding) { WaitingRecordCreator().frame(minWidth: 340, minHeight: 240) }
        .alert("Waiting For", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("OK") { issue = nil }
        } message: { Text(issue ?? "") }
    }
    private var header: some View {
        HippoPageHeader(title: "Waiting For", summary: summary) {
            Toggle("Show resolved", isOn: $showResolved)
            Picker("Sort", selection: $sort) { Text("Recently updated").tag("Recent"); Text("Quiet longest").tag("Quiet") }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
        }
    }
    private var summary: Text {
        let open = records.filter { $0.resolvedAt == nil }
        guard let quietest = open.map(latest).min() else { return Text("Nothing open") }
        return Text("\(open.count) open · oldest update \(quietest.formatted(.relative(presentation: .named)))")
    }
    /// Wide windows: records on the left, the selected record's history on the right.
    private var split: some View {
        VStack(alignment: .leading, spacing: 18) {
            header.padding([.horizontal, .top], 20)
            HStack(alignment: .top, spacing: 20) {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        if records.isEmpty { emptyState }
                        ForEach(visible) { record in
                            Button { selection = record.id } label: { recordCard(record, selected: record.id == currentSelection) }.buttonStyle(.plain)
                        }
                    }.padding(.bottom, 20)
                }.frame(width: 340)
                ScrollView {
                    if let record = records.first(where: { $0.id == currentSelection }) {
                        WaitingRecordView(record: record, embedded: true).id(record.id).padding(.bottom, 20)
                    } else if !records.isEmpty {
                        HippoNotice(text: "Choose a record to see its updates.", icon: "clock")
                    }
                }.frame(maxWidth: .infinity)
            }.padding(.horizontal, 20)
        }
    }
    private var currentSelection: UUID? {
        if let selection, records.contains(where: { $0.id == selection }) { return selection }
        return visible.first?.id
    }
    private var stacked: some View {
        HippoCanvas {
            header
            if records.isEmpty { emptyState }
            LazyVStack(spacing: 8) {
                ForEach(visible) { record in
                    NavigationLink { WaitingRecordView(record: record) } label: { recordCard(record, selected: false) }.buttonStyle(.plain)
                }
            }
        }
    }
    private var emptyState: some View {
        HippoEmptyState(title: "What are you waiting for?", icon: "clock", message: "Add a record, then keep dated updates as things happen.")
            .padding(.horizontal, 16).hippoCard()
    }
    private func recordCard(_ record: WaitingRecord, selected: Bool) -> some View {
        let history = updates[record.id] ?? []
        return VStack(alignment: .leading, spacing: 4) {
            Text(record.title + (record.resolvedAt == nil ? "" : " · Resolved")).font(.headline).foregroundStyle(.primary).multilineTextAlignment(.leading)
            if let date = record.followUpDate, record.resolvedAt == nil {
                Text("Follow up " + date.formatted(date: .abbreviated, time: .omitted))
                    .font(.caption).foregroundStyle(record.needsFollowUp() ? Color.orange : Color.secondary)
            }
            Text(history.first?.text ?? "No updates yet").font(.callout).foregroundStyle(.secondary).lineLimit(1)
            Text(latest(record).formatted(.relative(presentation: .named)) + " · " + (history.count == 1 ? "1 update" : "\(history.count) updates"))
                .font(.caption).foregroundStyle(.secondary).padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.vertical, 12)
        .background(selected ? theme.accent.opacity(0.06) : Color.clear, in: RoundedRectangle(cornerRadius: HippoLayout.cornerRadius))
        .hippoCard(border: selected ? theme.accent : Color.primary.opacity(0.08), lineWidth: selected ? 2 : 1)
    }
    private func reload() {
        do {
            records = try cloud.waitingRecords(includeResolved: showResolved)
            var loaded: [UUID: [WaitingUpdate]] = [:]
            for record in records { loaded[record.id] = try cloud.waitingUpdates(for: record.id) }
            updates = loaded
        } catch { issue = error.localizedDescription }
    }
}

private struct WaitingRecordCreator: View {
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var followUpEnabled = false
    @State private var followUpDate = Date()
    @State private var issue: String?
    var body: some View {
        NavigationStack {
            Form {
                HippoField("Waiting for", text: $title, prompt: "e.g. A call back from Doug", autofocus: true)
                Toggle("Schedule a follow-up", isOn: $followUpEnabled)
                if followUpEnabled { DatePicker("Follow up on", selection: $followUpDate, displayedComponents: .date) }
            }.hippoForm()
            .navigationTitle("Add Waiting For Record")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save).disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .alert("Could not create record", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
                Button("OK") { issue = nil }
            } message: { Text(issue ?? "") }
        }
    }
    private func save() {
        let value = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        do { try CloudStore.shared.saveWaitingRecord(WaitingRecord(title: value, followUpDate: followUpEnabled ? Calendar.current.startOfDay(for: followUpDate) : nil)); dismiss() }
        catch { issue = error.localizedDescription }
    }
}

struct WaitingRecordView: View {
    @Environment(\.hippoTheme) private var theme
    @ObservedObject private var cloud = CloudStore.shared
    @Environment(\.dismiss) private var dismiss
    @State var record: WaitingRecord
    var embedded = false
    @AppStorage("househippo.person") private var person = Reminder.Owner.me.rawValue
    @State private var taskDraft: Reminder?
    @State private var updates: [WaitingUpdate] = []
    @State private var editing: WaitingUpdate?
    @State private var issue: String?
    @State private var confirmingDelete = false
    @State private var editingTitle = false
    @State private var title = ""
    @State private var draft = ""
    @FocusState private var composing: Bool
    var body: some View {
        Group {
            if embedded { content }
            else {
                HippoCanvas { content }
                    .navigationTitle(record.title).hippoInlineTitle()
                    .toolbar { ToolbarItem(placement: .primaryAction) { optionsMenu } }
            }
        }
        .task { reload() }
        .onChange(of: cloud.revision) { _, _ in reload() }
        .sheet(item: $editing) { WaitingUpdateEditor(update: $0).frame(minWidth: 320, minHeight: 350) }
        .sheet(item: $taskDraft) { WaitingFlexibleTaskEditor(task: $0).frame(minWidth: 320, minHeight: 350) }
        .alert("Edit title", isPresented: $editingTitle) {
            TextField("Title", text: $title)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                var changed = record; changed.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !changed.title.isEmpty else { return }
                do { try cloud.saveWaitingRecord(changed); record = changed } catch { issue = error.localizedDescription }
            }.disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .confirmationDialog("Delete this record and its updates?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete record", role: .destructive) {
                var deleted = record; deleted.deletedAt = Date()
                do { try cloud.saveWaitingRecord(deleted); if !embedded { dismiss() } } catch { issue = error.localizedDescription }
            }
        }
        .alert("Waiting For", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("OK") { issue = nil }
        } message: { Text(issue ?? "") }
    }
    private var content: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(record.title).font(.title2.bold())
                    Text("Started \(record.createdAt.formatted(date: .abbreviated, time: .omitted)) · " + (updates.count == 1 ? "1 update" : "\(updates.count) updates"))
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if embedded { optionsMenu }
            }
            Toggle("Schedule a follow-up", isOn: Binding(get: { record.followUpDate != nil }, set: { enabled in
                saveFollowUp(enabled ? Calendar.current.startOfDay(for: Date()) : nil)
            }))
            if let date = record.followUpDate {
                DatePicker("Follow up on", selection: Binding(get: { date }, set: { saveFollowUp(Calendar.current.startOfDay(for: $0)) }), displayedComponents: .date)
            }
            HStack(alignment: .bottom, spacing: 10) {
                HippoField("Add an update", text: $draft, prompt: "What happened?").focused($composing).onSubmit(addUpdate)
                Button("Add", action: addUpdate).buttonStyle(.borderedProminent).frame(minHeight: 48)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if updates.isEmpty { Text("No updates yet.").foregroundStyle(.secondary) }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(updates.enumerated()), id: \.element.id) { index, update in
                    HStack(alignment: .top, spacing: 14) {
                        VStack(spacing: 4) {
                            Circle().fill(index == 0 ? theme.accent : Color.secondary.opacity(0.4)).frame(width: 10, height: 10).padding(.top, 4)
                            if index < updates.count - 1 { Rectangle().fill(Color.primary.opacity(0.08)).frame(width: 2) }
                        }.frame(width: 12)
                        VStack(alignment: .leading, spacing: 6) {
                            Button { editing = update } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(update.date.formatted(date: .abbreviated, time: .shortened)).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                    Text(update.text).foregroundStyle(.primary).multilineTextAlignment(.leading)
                                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityHint("Edit this update")
                            Button("Make a flexible task", systemImage: "plus.circle") {
                                taskDraft = update.flexibleTask(recordTitle: record.title, owner: Reminder.Owner(rawValue: person) ?? .me)
                            }.font(.caption).buttonStyle(.borderless)
                        }.padding(.bottom, 18)
                    }
                }
            }
        }
        .padding(20).hippoCard()
    }
    private var optionsMenu: some View {
        Menu {
            Button(record.resolvedAt == nil ? "Mark resolved" : "Reopen", systemImage: record.resolvedAt == nil ? "checkmark.circle" : "arrow.uturn.backward") {
                var changed = record
                changed.resolvedAt = record.resolvedAt == nil ? Date() : nil
                do {
                    try cloud.saveWaitingRecord(changed)
                    record = changed
                    if !embedded && changed.resolvedAt != nil { dismiss() }
                } catch { issue = error.localizedDescription }
            }
            Button("Edit title") { title = record.title; editingTitle = true }
            Button("Delete record", role: .destructive) { confirmingDelete = true }
        } label: { Label("Record options", systemImage: "ellipsis.circle").labelStyle(.iconOnly).font(.title3) }
        #if os(macOS)
        .menuStyle(.borderlessButton).fixedSize()
        #endif
    }
    private func saveFollowUp(_ date: Date?) {
        var changed = record
        changed.followUpDate = date
        do { try cloud.saveWaitingRecord(changed); record = changed }
        catch { issue = error.localizedDescription }
    }
    private func addUpdate() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        do { try cloud.saveWaitingUpdate(WaitingUpdate(recordID: record.id, text: text)); draft = ""; reload(); composing = true }
        catch { issue = error.localizedDescription }
    }
    private func reload() {
        do {
            guard let current = try cloud.waitingRecords(includeResolved: true).first(where: { $0.id == record.id }) else { if !embedded { dismiss() }; return }
            record = current
            updates = try cloud.waitingUpdates(for: record.id)
        } catch { issue = error.localizedDescription }
    }
}

private struct WaitingUpdateEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var update: WaitingUpdate
    @State private var issue: String?
    @State private var confirmingDelete = false
    var body: some View {
        NavigationStack {
            Form {
                Section("Update") {
                    HippoTextArea(label: "What happened?", text: $update.text)
                    DatePicker("Date and time", selection: $update.date, displayedComponents: [.date, .hourAndMinute])
                }
                Section {
                    Button("Delete update", role: .destructive) { confirmingDelete = true }
                }
            }.hippoForm()
            .navigationTitle("Waiting For Update")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.disabled(update.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .confirmationDialog("Delete this update?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete update", role: .destructive) { update.deletedAt = Date(); save() }
            }
            .alert("Could not save update", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
                Button("OK") { issue = nil }
            } message: { Text(issue ?? "") }
        }
    }
    private func save() {
        update.text = update.text.trimmingCharacters(in: .whitespacesAndNewlines)
        do { try CloudStore.shared.saveWaitingUpdate(update); dismiss() } catch { issue = error.localizedDescription }
    }
}

private struct WaitingFlexibleTaskEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var task: Reminder
    @State private var issue: String?
    var body: some View {
        NavigationStack {
            Form {
                Section("Flexible Task") {
                    HippoField("Task title", text: $task.title, prompt: "What needs doing?")
                    Picker("For", selection: $task.owner) {
                        ForEach(Reminder.Owner.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }
                    Text("No due date. This will appear with your flexible tasks.").font(.caption).foregroundStyle(.secondary)
                }
                TaskNoteSection(reminder: $task)
            }.hippoForm()
            .navigationTitle("Create Flexible Task")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        task.title = task.title.trimmingCharacters(in: .whitespacesAndNewlines)
                        task.list = task.owner == .shared ? "One-off general tasks" : "One-off personal tasks"
                        do {
                            try CloudStore.shared.save(task)
                            dismiss()
                        } catch { issue = error.localizedDescription }
                    }.disabled(task.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .alert("Could not create task", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
                Button("OK") { issue = nil }
            } message: { Text(issue ?? "") }
        }
    }
}

struct BorrowingLendingView: View {
    @Environment(\.hippoTheme) private var theme
    @ObservedObject private var cloud = CloudStore.shared
    @State private var items: [BorrowedItem] = []
    @State private var editing: BorrowedItem?
    @State private var showReturned = false
    @State private var issue: String?
    private var people: [String] { Array(Set(items.map(\.person))).sorted { $0.localizedStandardCompare($1) == .orderedAscending } }
    private var out: [BorrowedItem] { items.filter { $0.returnedAt == nil } }
    var body: some View {
        HippoCanvas {
            HippoPageHeader(title: "Borrowing & Lending", summary: Text(out.isEmpty ? "Nothing out right now" : "\(out.count) out with \(Set(out.map(\.person)).count) " + (Set(out.map(\.person)).count == 1 ? "person" : "people"))) {
                Picker("Show", selection: $showReturned) { Text("Out now").tag(false); Text("Include returned").tag(true) }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            if items.isEmpty {
                HippoEmptyState(title: "Keep track of who has what", icon: "arrow.left.arrow.right", message: "Add an item and a person. Check it off when it’s returned.")
                    .padding(.horizontal, 16).hippoCard()
            } else {
                if !showReturned && out.isEmpty {
                    HippoNotice(text: "Everything has been returned. Choose Include returned to see the history.")
                }
                HippoGrid(minimum: 280) {
                    ForEach(people, id: \.self) { person in
                        let visible = items.filter { $0.person == person && (showReturned || $0.returnedAt == nil) }
                        if !visible.isEmpty { personCard(person, items: visible) }
                    }
                }
            }
        }
        .hippoCanvasPage("Borrowing & Lending")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Add item", systemImage: "plus") { editing = BorrowedItem(person: "", item: "", direction: .borrowing) }
            }
        }
        .task { reload() }
        .onChange(of: cloud.revision) { _, _ in reload() }
        .sheet(item: $editing) { BorrowedItemEditor(item: $0, people: people).frame(minWidth: 320, minHeight: 350) }
        .alert("Borrowing & Lending", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("OK") { issue = nil }
        } message: { Text(issue ?? "") }
    }
    private func personCard(_ person: String, items: [BorrowedItem]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text(String(person.prefix(1)).uppercased()).font(.subheadline.bold()).foregroundStyle(.tint)
                    .frame(width: 32, height: 32).background(theme.accent.opacity(0.12), in: Circle()).accessibilityHidden(true)
                Text(person).font(.headline)
                Spacer()
                Text(items.count == 1 ? "1 item" : "\(items.count) items").font(.caption).foregroundStyle(.secondary)
            }.padding(.bottom, 6)
            ForEach(items) { item in
                Divider()
                HStack(spacing: 10) {
                    Button {
                        var changed = item
                        changed.returnedAt = item.returnedAt == nil ? Date() : nil
                        do { try cloud.saveBorrowedItem(changed); reload() } catch { issue = error.localizedDescription }
                    } label: {
                        Image(systemName: item.returnedAt == nil ? "circle" : "checkmark.circle.fill").font(.title3).foregroundStyle(.tint)
                            .frame(width: 32, height: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    .accessibilityLabel(item.returnedAt == nil ? "Mark \(item.item) returned" : "Mark \(item.item) not returned")
                    Button { editing = item } label: {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.item).strikethrough(item.returnedAt != nil).foregroundStyle(item.returnedAt == nil ? .primary : .secondary)
                                if let date = item.returnedAt {
                                    Text("Returned \(date.formatted(date: .abbreviated, time: .omitted))").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 4)
                            Text(item.direction.label).font(.caption2.weight(.semibold))
                                .foregroundStyle(item.direction == .borrowing ? Color.orange : theme.accent)
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background((item.direction == .borrowing ? Color.orange : theme.accent).opacity(0.12), in: Capsule())
                        }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        }.padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 4).hippoCard()
    }
    private func reload() {
        do { items = try cloud.borrowedItems() } catch { issue = error.localizedDescription }
    }
}

private struct BorrowedItemEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var item: BorrowedItem
    let people: [String]
    @State private var issue: String?
    @State private var confirmingDelete = false
    private var valid: Bool {
        !item.person.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !item.item.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HippoField("Person", text: $item.person, prompt: "Person’s name")
                    if !people.isEmpty {
                        Menu("Choose existing person") {
                            ForEach(people, id: \.self) { person in Button(person) { item.person = person } }
                        }
                    }
                    HippoField("Item", text: $item.item, prompt: "e.g. Ladder or a book")
                    Picker("Who has it?", selection: $item.direction) {
                        ForEach(BorrowedItem.Direction.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    Toggle("Returned", isOn: Binding(get: { item.returnedAt != nil }, set: { item.returnedAt = $0 ? Date() : nil }))
                    if item.returnedAt != nil {
                        DatePicker("Returned on", selection: Binding(get: { item.returnedAt ?? Date() }, set: { item.returnedAt = $0 }), displayedComponents: [.date])
                    }
                }
                Section { Button("Delete item", role: .destructive) { confirmingDelete = true } }
            }.hippoForm()
            .navigationTitle("Borrowing or Lending")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save() }.disabled(!valid) }
            }
            .confirmationDialog("Delete this item?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete item", role: .destructive) { item.deletedAt = Date(); save() }
            }
            .alert("Could not save item", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
                Button("OK") { issue = nil }
            } message: { Text(issue ?? "") }
        }
    }
    private func save() {
        item.person = item.person.trimmingCharacters(in: .whitespacesAndNewlines)
        // Reuse the existing spelling so choosing or typing a person's name groups their items together.
        if let existing = people.first(where: { $0.localizedCaseInsensitiveCompare(item.person) == .orderedSame }) { item.person = existing }
        item.item = item.item.trimmingCharacters(in: .whitespacesAndNewlines)
        do { try CloudStore.shared.saveBorrowedItem(item); dismiss() } catch { issue = error.localizedDescription }
    }
}

struct LastTimeView: View {
    @ObservedObject private var cloud = CloudStore.shared
    @AppStorage("househippo.lasttime.filter") private var filter = "All"
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    @State private var entries: [LastTimeEntry] = []
    @State private var editing: LastTimeEntry?
    @State private var markingToday: LastTimeEntry?
    @State private var issue: String?
    private var visibleEntries: [LastTimeEntry] {
        let all: [LastTimeEntry]
        if let owner = Reminder.Owner(rawValue: filter) {
            all = owner == .shared ? entries.filter { $0.assignedTo == .shared } : entries.filter { $0.isVisible(to: owner) }
        } else { all = entries }
        return all.sorted { $0.date() < $1.date() }
    }
    private var tileMinimum: CGFloat {
        #if os(iOS)
        sizeClass == .compact ? 150 : 220
        #else
        220
        #endif
    }
    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            HippoCanvas {
                HippoPageHeader(title: "Last Time", summary: Text(entries.isEmpty ? "No markers yet" : (visibleEntries.count == 1 ? "1 marker" : "\(visibleEntries.count) markers") + " · longest ago first")) {
                    Picker("Show", selection: $filter) {
                        Text("All").tag("All")
                        Text("Shared").tag(Reminder.Owner.shared.rawValue)
                        Text(Reminder.Owner.me.displayName).tag(Reminder.Owner.me.rawValue)
                        Text(Reminder.Owner.husband.displayName).tag(Reminder.Owner.husband.rawValue)
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                if entries.isEmpty {
                    HippoEmptyState(title: "Remember the last time", icon: "calendar.badge.clock", message: "Add a marker and a date. See how long it’s been at a glance.")
                        .padding(.horizontal, 16).hippoCard()
                } else if visibleEntries.isEmpty {
                    HippoNotice(text: "No markers for this filter.", icon: "calendar")
                }
                ForEach(bands(at: context.date), id: \.0) { band in
                    VStack(alignment: .leading, spacing: 12) {
                        HippoSectionHeader(band.0, count: band.1.count)
                        HippoGrid(minimum: tileMinimum, spacing: 10) {
                            ForEach(band.1) { tile($0, now: context.date) }
                        }
                    }
                }
            }
        }
        .hippoCanvasPage("Last Time")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Add marker", systemImage: "plus") {
                    var entry = LastTimeEntry(title: "")
                    entry.owner = Reminder.Owner(rawValue: filter) ?? .shared
                    editing = entry
                }
            }
        }
        .task { reload() }
        .onChange(of: cloud.revision) { _, _ in reload() }
        .sheet(item: $editing) { entry in
            LastTimeEditor(entry: entry, isNew: !entries.contains { $0.id == entry.id }).frame(minWidth: 320, minHeight: 350)
        }
        .confirmationDialog("Set this marker to today?", isPresented: Binding(get: { markingToday != nil }, set: { if !$0 { markingToday = nil } }), titleVisibility: .visible, presenting: markingToday) { entry in
            Button("Set “\(entry.title)” to today") {
                var changed = entry; changed.setDate(Date())
                do { try cloud.saveLastTimeEntry(changed); reload() } catch { issue = error.localizedDescription }
            }
        } message: { entry in Text("It was last set to \(entry.date().formatted(date: .abbreviated, time: .omitted)).") }
        .alert("Last Time", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("OK") { issue = nil }
        } message: { Text(issue ?? "") }
    }
    /// Markers grouped by how long ago they happened, oldest first.
    private func bands(at now: Date) -> [(String, [LastTimeEntry])] {
        let calendar = Calendar(identifier: .gregorian)
        func months(_ entry: LastTimeEntry) -> Int { calendar.dateComponents([.month], from: entry.date(), to: calendar.startOfDay(for: now)).month ?? 0 }
        return [
            ("Over 3 Months", visibleEntries.filter { months($0) >= 3 }),
            ("1 to 3 Months", visibleEntries.filter { (1..<3).contains(months($0)) }),
            ("This Month", visibleEntries.filter { months($0) < 1 })
        ].filter { !$0.1.isEmpty }
    }
    /// Splits the elapsed time into a large number and a unit, e.g. "7" and "months ago".
    private func elapsedParts(_ entry: LastTimeEntry, now: Date) -> (String, String) {
        let calendar = Calendar(identifier: .gregorian)
        let today = calendar.startOfDay(for: now)
        let days = calendar.dateComponents([.day], from: entry.date(), to: today).day ?? 0
        if days < 0 { return ("Soon", "") }
        if days == 0 { return ("Today", "") }
        if days == 1 { return ("Yesterday", "") }
        let parts = calendar.dateComponents([.year, .month], from: entry.date(), to: today)
        if let years = parts.year, years > 0 { return ("\(years)", years == 1 ? "year ago" : "years ago") }
        if let months = parts.month, months > 0 { return ("\(months)", months == 1 ? "month ago" : "months ago") }
        if days >= 7 { let weeks = days / 7; return ("\(weeks)", weeks == 1 ? "week ago" : "weeks ago") }
        return ("\(days)", "days ago")
    }
    private func tile(_ entry: LastTimeEntry, now: Date) -> some View {
        let elapsed = elapsedParts(entry, now: now)
        return VStack(alignment: .leading, spacing: 6) {
            Button { editing = entry } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(2).multilineTextAlignment(.leading)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(elapsed.0).font(.system(.title, design: .rounded).bold()).foregroundStyle(.tint).monospacedDigit()
                        Text(elapsed.1).font(.caption).foregroundStyle(.secondary)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("\(entry.title), \(entry.elapsed(since: now))")
            if elapsed.0 == "Today" { meta(entry) }
            else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) { meta(entry); Spacer(minLength: 4); todayButton(entry) }
                    VStack(alignment: .leading, spacing: 6) { meta(entry); todayButton(entry) }
                }
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading).hippoCard()
        .contextMenu {
            Button("Set to today", systemImage: "checkmark") { markingToday = entry }
            Button("Edit marker", systemImage: "pencil") { editing = entry }
        }
    }
    private func meta(_ entry: LastTimeEntry) -> some View {
        HStack(spacing: 6) {
            Text(entry.date().formatted(.dateTime.month(.abbreviated).day())).font(.caption).foregroundStyle(.secondary)
            Text(entry.assignedTo.displayName).font(.caption2).foregroundStyle(.secondary)
                .padding(.horizontal, 7).padding(.vertical, 2).background(Color.primary.opacity(0.06), in: Capsule())
        }.fixedSize()
    }
    private func todayButton(_ entry: LastTimeEntry) -> some View {
        Button("Today", systemImage: "checkmark") { markingToday = entry }
            .font(.caption).buttonStyle(.bordered).controlSize(.small)
            .accessibilityLabel("Set \(entry.title) to today")
    }
    private func reload() {
        do { entries = try cloud.lastTimeEntries() } catch { issue = error.localizedDescription }
    }
}

private struct LastTimeEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var entry: LastTimeEntry
    let isNew: Bool
    @State private var issue: String?
    @State private var confirmingDelete = false
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HippoField("Marker", text: $entry.title, prompt: "e.g. Cleaned the gutters")
                    Picker("For", selection: Binding(get: { entry.assignedTo }, set: { entry.owner = $0 })) {
                        ForEach(Reminder.Owner.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }
                    Text("These labels filter markers. All markers are shared with your household.")
                        .font(.caption).foregroundStyle(.secondary)
                    DatePicker("Last time", selection: Binding(get: { entry.date() }, set: { entry.setDate($0) }), in: ...Date(), displayedComponents: [.date])
                    Button("Set to today") { entry.setDate(Date()) }
                }
                if !isNew {
                    Section { Button("Delete marker", role: .destructive) { confirmingDelete = true } }
                }
            }.hippoForm()
            .navigationTitle(isNew ? "Add Last Time Marker" : "Edit Last Time Marker")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.disabled(entry.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .confirmationDialog("Delete this marker?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete marker", role: .destructive) { entry.deletedAt = Date(); save() }
            }
            .alert("Could not save marker", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
                Button("OK") { issue = nil }
            } message: { Text(issue ?? "") }
        }
    }
    private func save() {
        entry.title = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
        do { try CloudStore.shared.saveLastTimeEntry(entry); dismiss() } catch { issue = error.localizedDescription }
    }
}

/// iPhone and iPad tab that gathers the Life Management sections, keeping the tab bar to five tabs.
struct LifeHubView: View {
    @Environment(\.hippoTheme) private var theme
    @ObservedObject private var cloud = CloudStore.shared
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    @State private var waiting: [WaitingRecord] = []
    @State private var latestUpdates: [UUID: WaitingUpdate] = [:]
    @State private var borrowed: [BorrowedItem] = []
    @State private var markers: [LastTimeEntry] = []
    @State private var payments: [PaymentDue] = []
    private var checklistCount: Int { (try? cloud.checklists().filter { !$0.isTemplate && !$0.isComplete }.count) ?? 0 }
    @State private var noteCount = 0
    @State private var collections = 0
    @State private var records = 0
    @State private var issue: String?
    private var out: [BorrowedItem] { borrowed.filter { $0.returnedAt == nil } }
    private var recent: [WaitingRecord] {
        waiting.sorted { (latestUpdates[$0.id]?.date ?? $0.createdAt) > (latestUpdates[$1.id]?.date ?? $1.createdAt) }
    }
    var body: some View {
        NavigationStack {
            HippoCanvas {
                HippoPageHeader(title: "Life", summary: Text("What you're keeping track of"))
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: tileColumns), spacing: 10) {
                    NavigationLink { WaitingForView() } label: {
                        tile("Waiting For", value: waiting.count, icon: "clock", color: theme.accent,
                             caption: waiting.isEmpty ? "Nothing open" : "\(waiting.count) open")
                    }
                    NavigationLink { InboxView() } label: {
                        tile("Inbox", value: (try? cloud.inboxCaptures().count) ?? 0, icon: "tray", color: .orange, caption: "Capture now, sort later")
                    }
                    NavigationLink { HouseholdReviewView() } label: {
                        tile("Weekly Review", value: nil, icon: "calendar.badge.checkmark", color: .indigo, caption: "Plan the week together")
                    }
                    NavigationLink { ChecklistsView() } label: {
                        tile("Checklists", value: checklistCount, icon: "list.bullet.clipboard", color: theme.accent, caption: "Templates & active lists")
                    }
                    NavigationLink { BorrowingLendingView() } label: {
                        tile("Borrowing & Lending", value: out.count, icon: "arrow.left.arrow.right", color: .orange,
                             caption: out.isEmpty ? "Nothing out" : "With \(Set(out.map(\.person)).count) " + (Set(out.map(\.person)).count == 1 ? "person" : "people"))
                    }
                    NavigationLink { FinancesView() } label: {
                        let unpaid = payments.filter { $0.paidAt == nil }
                        tile("Finances", value: unpaid.count, icon: "creditcard", color: .purple,
                             caption: unpaid.isEmpty ? "Money, debts & bills" : MoneyEntry.money(unpaid.reduce(0) { $0 + $1.cents }) + " in unpaid bills")
                    }
                    NavigationLink { LastTimeView() } label: {
                        let oldest = markers.min { $0.date() < $1.date() }
                        tile("Last Time", value: markers.count, icon: "calendar.badge.clock", color: .indigo,
                             caption: oldest.map { "\($0.title), \($0.elapsed().lowercased())" } ?? "No markers yet")
                    }
                    NavigationLink { NotesHome() } label: {
                        tile("Notes", value: noteCount, icon: "note.text", color: theme.accent, caption: "Household notebook")
                    }
                    NavigationLink { InventoryHome() } label: {
                        tile("Inventory", value: collections, icon: "archivebox", color: .green,
                             caption: records == 1 ? "1 record" : "\(records) records")
                    }
                }.buttonStyle(.plain)
                if !recent.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HippoSectionHeader("Recently Updated", icon: "clock")
                        ForEach(recent.prefix(3)) { record in
                            NavigationLink { WaitingRecordView(record: record) } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(alignment: .firstTextBaseline) {
                                        Text(record.title).font(.headline).foregroundStyle(.primary)
                                        Spacer(minLength: 8)
                                        Text((latestUpdates[record.id]?.date ?? record.createdAt).formatted(.relative(presentation: .named)))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Text(latestUpdates[record.id]?.text ?? "No updates yet").font(.callout).foregroundStyle(.secondary).lineLimit(2)
                                }.frame(maxWidth: .infinity, alignment: .leading).padding(14).hippoCard()
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
            .hippoCanvasPage("Life")
            .task { reload() }
            .onChange(of: cloud.revision) { _, _ in reload() }
            .alert("Life", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
                Button("OK") { issue = nil }
            } message: { Text(issue ?? "") }
        }
    }
    private var tileColumns: Int {
        #if os(iOS)
        sizeClass == .compact ? 2 : 4
        #else
        4
        #endif
    }
    private func tile(_ title: String, value: Int?, icon: String, color: Color, caption: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: icon).foregroundStyle(color).frame(height: 22)
            if let value { Text(value, format: .number).font(.system(.title, design: .rounded).bold()).monospacedDigit().foregroundStyle(.primary) }
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1).minimumScaleFactor(0.8)
            Text(caption).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading).padding(14)
        .background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: HippoLayout.cornerRadius))
        .contentShape(RoundedRectangle(cornerRadius: HippoLayout.cornerRadius))
        .accessibilityElement(children: .combine)
    }
    private func reload() {
        do {
            noteCount = try cloud.notes().count
            waiting = try cloud.waitingRecords()
            var latest: [UUID: WaitingUpdate] = [:]
            for record in waiting { latest[record.id] = try cloud.waitingUpdates(for: record.id).first }
            latestUpdates = latest
            borrowed = try cloud.borrowedItems()
            markers = try cloud.lastTimeEntries()
            payments = try cloud.paymentsDue()
            let all = try cloud.inventoryCollections()
            collections = all.count
            records = try all.reduce(0) { $0 + (try cloud.inventoryRecords(for: $1.id).count) }
        } catch { issue = error.localizedDescription }
    }
}

private struct MoneyLedgerSection: View {
    @Environment(\.hippoTheme) private var theme
    @ObservedObject private var cloud = CloudStore.shared
    @State private var entries: [MoneyEntry] = []
    @State private var editing: MoneyEntry?
    @State private var importing = false
    @State private var payment: MoneyPayment?
    @State private var plannedPayments: [MoneyEntry] = []
    @State private var planning: PersonDebtPaymentDraft?
    @State private var showSettled = false
    @State private var issue: String?
    private var people: [String] { Array(Set(entries.map(\.person))).sorted { $0.localizedStandardCompare($1) == .orderedAscending } }
    private var visiblePeople: [String] { people.filter { person in showSettled || MoneyEntry.balance(entries.filter { $0.person == person }) != 0 } }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Owed").font(.title2.bold())
                Spacer()
                Button("Import list", systemImage: "doc.on.clipboard") { importing = true }
                Button("Add money", systemImage: "plus") {
                    editing = MoneyEntry(person: "", title: "", day: MoneyEntry.dayString(Date()), cents: 0)
                }
            }
            Text("Positive amounts: they owe me. Negative amounts: I owe them. Add repayments with the opposite sign.")
                .font(.callout).foregroundStyle(.secondary)
            if entries.isEmpty {
                Text("Add a charge, repayment, or import a list to start a balance for someone.").foregroundStyle(.secondary)
            } else {
                let balances = people.map { person in MoneyEntry.balance(entries.filter { $0.person == person }) }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) { totals(balances) }
                    VStack(alignment: .leading, spacing: 8) { totals(balances) }
                }
                Toggle("Show settled people", isOn: $showSettled)
                if visiblePeople.isEmpty {
                    Text("Everyone is settled up. Add a new charge when someone owes you again.").foregroundStyle(.secondary)
                }
                ForEach(visiblePeople, id: \.self) { person in
                    let ledger = entries.filter { $0.person == person }
                    let balance = MoneyEntry.balance(ledger)
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(person).font(.headline)
                                Text(balance > 0 ? "Owes me \(MoneyEntry.money(balance))" : balance < 0 ? "I owe \(MoneyEntry.money(-balance))" : "Settled up")
                                    .foregroundStyle(balance < 0 ? Color.orange : theme.accent).monospacedDigit()
                            }
                            Spacer()
                            ShareLink(item: MoneyEntry.summary(person: person, entries: ledger)) { Image(systemName: "square.and.arrow.up") }
                                .accessibilityLabel("Share summary for \(person)")
                            Button("Copy summary", systemImage: "doc.on.doc") { copy(MoneyEntry.summary(person: person, entries: ledger)) }
                                .labelStyle(.iconOnly).accessibilityLabel("Copy summary for \(person)")
                        }
                        if balance != 0 {
                            Button("Record payment", systemImage: "banknote") {
                                payment = MoneyPayment(person: person, balance: balance)
                            }
                        }
                        if balance < 0 {
                            let reserved = MoneyEntry.balance(plannedPayments.filter { $0.person == person && $0.isPlannedPayment })
                            let available = max(0, -balance - reserved)
                            Button("Plan in Budget", systemImage: "calendar") {
                                planning = PersonDebtPaymentDraft(person: person, day: MoneyEntry.dayString(Date()), available: available)
                            }.disabled(available == 0)
                        }
                        DisclosureGroup("\(ledger.count) entries · view or edit") {
                            ForEach(MoneyEntry.ordered(ledger)) { entry in
                                Button { editing = entry } label: {
                                    HStack(alignment: .firstTextBaseline) {
                                        VStack(alignment: .leading) {
                                            Text(entry.title).foregroundStyle(.primary)
                                            Text(entry.day).font(.caption).foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Text(MoneyEntry.money(entry.cents, signed: true)).monospacedDigit()
                                            .foregroundStyle(entry.cents < 0 ? Color.orange : theme.accent)
                                    }.padding(.vertical, 6).contentShape(Rectangle())
                                }.buttonStyle(.plain).disabled(entry.budgetDay != nil)
                                Divider()
                            }
                        }
                    }.padding(16).hippoCard()
                }
            }
        }
        .task { reload() }
        .onChange(of: cloud.revision) { _, _ in reload() }
        .sheet(item: $editing) { MoneyEntryEditor(entry: $0, people: people).frame(minWidth: 320, minHeight: 400) }
        .sheet(item: $payment) { payment in
            MoneyEntryEditor(entry: MoneyEntry(person: payment.person, title: "Payment", day: MoneyEntry.dayString(Date()), cents: 0), people: people, paymentBalance: payment.balance)
                .frame(minWidth: 320, minHeight: 400)
        }
        .sheet(item: $planning) { PersonDebtPaymentEditor(draft: $0).hippoFinanceSheet(width: 520, height: 420) }
        .sheet(isPresented: $importing) { MoneyListImporter(people: people).frame(minWidth: 340, minHeight: 480) }
        .alert("Owed", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("OK") { issue = nil }
        } message: { Text(issue ?? "") }
    }
    @ViewBuilder private func totals(_ balances: [Int]) -> some View {
        Text("Owed to me: \(MoneyEntry.money(balances.filter { $0 > 0 }.reduce(0, +)))")
        Text("I owe: \(MoneyEntry.money(-balances.filter { $0 < 0 }.reduce(0, +)))")
        Text("Net: \(MoneyEntry.money(balances.reduce(0, +), signed: true))").bold()
    }
    private func reload() {
        do {
            entries = try cloud.moneyEntries()
            plannedPayments = try cloud.budgetedMoneyPayments()
        } catch { issue = error.localizedDescription }
    }
    private func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}

private struct MoneyPayment: Identifiable {
    var id = UUID()
    let person: String
    let balance: Int
}

private struct MoneyEntryEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var entry: MoneyEntry
    let people: [String]
    var paymentBalance: Int? = nil
    @State private var amount = ""
    @State private var issue: String?
    @State private var confirmingDelete = false
    private var valid: Bool {
        !entry.person.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !entry.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        MoneyEntry.amount(amount).map { cents in
            if let balance = paymentBalance { return MoneyEntry.paymentCents(cents, balance: balance) != nil }
            return cents != 0
        } == true
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HippoField("Person", text: $entry.person, prompt: "Person’s name").disabled(paymentBalance != nil)
                    if paymentBalance == nil && !people.isEmpty {
                        Menu("Choose existing person") {
                            ForEach(people, id: \.self) { person in Button(person) { entry.person = person } }
                        }
                    }
                    HippoField("Description", text: $entry.title, prompt: "e.g. Groceries or repayment")
                    DatePicker("Date", selection: Binding(get: { entry.date }, set: { entry.day = MoneyEntry.dayString($0) }), displayedComponents: .date)
                    HippoField(paymentBalance == nil ? "Amount ($)" : "Payment amount ($)", text: $amount, prompt: paymentBalance == nil ? "e.g. +24.30 or -15.00" : "e.g. 25.00")
                    if let balance = paymentBalance {
                        Text(balance > 0 ? "Payment received from \(entry.person)" : "Payment made to \(entry.person)")
                        Text("Outstanding: \(MoneyEntry.money(abs(balance)))")
                        Text("Enter a positive amount up to the outstanding balance.").font(.caption).foregroundStyle(.secondary)
                        if let cents = MoneyEntry.amount(amount), let adjustment = MoneyEntry.paymentCents(cents, balance: balance) {
                            Text("Remaining: \(MoneyEntry.money(abs(balance + adjustment)))").bold()
                        }
                    } else {
                    Text("Positive: they owe me. Negative: I owe them. A repayment from them is negative; a repayment from me is positive. Use up to two decimal places.")
                        .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if entry.cents != 0 {
                    Section { Button("Delete entry", role: .destructive) { confirmingDelete = true } }
                }
            }.hippoForm()
            .navigationTitle(paymentBalance != nil ? "Record Payment" : entry.cents == 0 ? "Add Money Entry" : "Edit Money Entry")
            .onAppear {
                let cents = paymentBalance.map { abs($0) } ?? entry.cents
                amount = cents == 0 ? "" : String(format: "%.2f", Double(cents) / 100)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save() }.disabled(!valid) }
            }
            .confirmationDialog("Delete this money entry?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete entry", role: .destructive) { entry.deletedAt = Date(); save() }
            }
            .alert("Could not save entry", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
                Button("OK") { issue = nil }
            } message: { Text(issue ?? "") }
        }
    }
    private func save() {
        guard let cents = MoneyEntry.amount(amount) else { return }
        if let balance = paymentBalance {
            guard let adjustment = MoneyEntry.paymentCents(cents, balance: balance) else { return }
            entry.cents = adjustment
        } else { entry.cents = cents }
        entry.person = entry.person.trimmingCharacters(in: .whitespacesAndNewlines)
        if let existing = people.first(where: { $0.localizedCaseInsensitiveCompare(entry.person) == .orderedSame }) { entry.person = existing }
        entry.title = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
        do { try CloudStore.shared.saveMoneyEntry(entry); dismiss() } catch { issue = error.localizedDescription }
    }
}

private struct MoneyListImporter: View {
    @Environment(\.dismiss) private var dismiss
    let people: [String]
    @State private var person = ""
    @State private var year = Calendar.current.component(.year, from: Date())
    @State private var text = ""
    @State private var preview: [MoneyEntry] = []
    @State private var saved = 0
    @State private var issue: String?
    var body: some View {
        NavigationStack {
            Form {
                if preview.isEmpty && saved == 0 {
                    HippoField("Person", text: $person, prompt: "Who is this list with?")
                    if !people.isEmpty {
                        Menu("Choose existing person") {
                            ForEach(people, id: \.self) { name in Button(name) { person = name } }
                        }
                    }
                    Stepper("Year: \(String(year))", value: $year, in: 1900...9999)
                    HippoTextArea(label: "Paste your list", text: $text)
                    Text("One entry per line: 5/9 - Farmer’s Market - +24.30. Negative amounts subtract from what they owe you. Blank lines and standalone totals are ignored; the balance is recalculated.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Section("Review Before Importing") {
                        Text("\(preview.count) entries for \(person)")
                        Text("Net total: \(MoneyEntry.money(MoneyEntry.balance(preview), signed: true))").bold()
                        if saved > 0 { Text("\(saved) entries already saved. Retry to save the remaining entries.") }
                        ForEach(preview) { entry in
                            LabeledContent("\(entry.day) · \(entry.title)", value: MoneyEntry.money(entry.cents, signed: true))
                        }
                        if saved == 0 { Button("Back to list") { preview = [] } }
                    }
                }
            }.hippoForm()
            .navigationTitle("Import Money List")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if preview.isEmpty {
                        Button("Review") { review() }.disabled(person.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || text.isEmpty)
                    } else {
                        Button("Import \(preview.count) entries") { save() }
                    }
                }
            }
            .alert("Money import", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
                Button("OK") { issue = nil }
            } message: { Text(issue ?? "") }
        }
    }
    private func review() {
        person = person.trimmingCharacters(in: .whitespacesAndNewlines)
        if let existing = people.first(where: { $0.localizedCaseInsensitiveCompare(person) == .orderedSame }) { person = existing }
        do { preview = try MoneyEntry.parse(text, person: person, year: year) } catch { issue = error.localizedDescription }
    }
    private func save() {
        do {
            while let entry = preview.first {
                try CloudStore.shared.saveMoneyEntry(entry)
                preview.removeFirst(); saved += 1
            }
            dismiss()
        } catch { issue = error.localizedDescription }
    }
}

struct FinancesView: View {
    @ObservedObject private var cloud = CloudStore.shared
    @State private var payments: [PaymentDue] = []
    @State private var editing: PaymentDue?
    @State private var showPaid = false
    @State private var issue: String?
    @State private var markingPaid: PaymentDue?
    private var unpaid: [PaymentDue] { payments.filter { $0.paidAt == nil } }
    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            HippoCanvas {
                HippoPageHeader(title: "Finances", summary: Text("\(unpaid.count) unpaid bills · \(MoneyEntry.money(unpaid.reduce(0) { $0 + $1.cents })) outstanding")) {
                    Toggle("Show paid", isOn: $showPaid)
                }
                MoneyLedgerSection()
                DebtSection()
                Text("One-Off Bills").font(.title2.bold())
                if payments.isEmpty {
                    HippoEmptyState(title: "Keep track of one-off payments", icon: "creditcard", message: "Add tuition, HOA fees, or lessons with their own amounts and due dates.")
                        .padding(.horizontal, 16).hippoCard()
                } else {
                    let dueSoon = unpaid.filter { [.overdue, .today, .soon].contains($0.group(today: context.date)) }
                    Text("Due through the next 7 days: \(MoneyEntry.money(dueSoon.reduce(0) { $0 + $1.cents }))")
                        .font(.headline)
                    if unpaid.isEmpty && !showPaid {
                        HippoNotice(text: "All one-off bills are paid. Turn on Show paid to see their history.", icon: "checkmark.circle")
                    }
                    ForEach(PaymentDue.DueGroup.allCases, id: \.self) { group in
                        let rows = payments.filter { $0.group(today: context.date) == group && (showPaid || $0.paidAt == nil) }
                        if !rows.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    Text(group.rawValue).font(.headline).foregroundStyle(group == .overdue ? Color.orange : Color.primary)
                                    Spacer()
                                    Text(MoneyEntry.money(rows.reduce(0) { $0 + $1.cents })).monospacedDigit().foregroundStyle(.secondary)
                                }
                                ForEach(rows) { payment in paymentRow(payment) }
                            }
                        }
                    }
                }
            }
        }
        .hippoCanvasPage("Finances")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Add payment", systemImage: "plus") {
                    editing = PaymentDue(title: "", cents: 0, day: MoneyEntry.dayString(Date()))
                }
            }
        }
        .task { reload() }
        .onChange(of: cloud.revision) { _, _ in reload() }
        .sheet(item: $editing) { PaymentDueEditor(payment: $0).hippoFinanceSheet(width: 580, height: 650) }
        .confirmationDialog("Mark this payment as paid?", isPresented: Binding(get: { markingPaid != nil }, set: { if !$0 { markingPaid = nil } }), titleVisibility: .visible) {
            if let payment = markingPaid {
                Button("Mark \(MoneyEntry.money(payment.cents)) paid") { setPaid(payment, paid: true); markingPaid = nil }
            }
        }
        .alert("Finances", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("OK") { issue = nil }
        } message: { Text(issue ?? "") }
    }
    private func paymentRow(_ payment: PaymentDue) -> some View {
        HStack(spacing: 12) {
            Button {
                if payment.paidAt == nil { markingPaid = payment } else { setPaid(payment, paid: false) }
            } label: {
                Image(systemName: payment.paidAt == nil ? "circle" : "checkmark.circle.fill")
                    .font(.title2).foregroundStyle(.tint).frame(width: 36, height: 44)
            }.buttonStyle(.plain)
                .accessibilityLabel(payment.paidAt == nil ? "Mark \(payment.title) paid" : "Mark \(payment.title) unpaid")
            Button { editing = payment } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(payment.title).font(.headline).strikethrough(payment.paidAt != nil).foregroundStyle(.primary)
                        Text("Due \(payment.date.formatted(date: .abbreviated, time: .omitted))").font(.caption).foregroundStyle(.secondary)
                        if let date = payment.paidAt {
                            Text("Paid \(date.formatted(date: .abbreviated, time: .omitted))").font(.caption).foregroundStyle(.secondary)
                        }
                        if !payment.notes.isEmpty { Text(payment.notes).font(.callout).foregroundStyle(.secondary).lineLimit(2) }
                    }
                    Spacer(minLength: 8)
                    Text(MoneyEntry.money(payment.cents)).monospacedDigit().foregroundStyle(.primary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityHint("Edit payment")
        }.padding(14).hippoCard()
    }
    private func setPaid(_ payment: PaymentDue, paid: Bool) {
        var changed = payment; changed.paidAt = paid ? Date() : nil
        if !paid { changed.paidBudgetStartDay = nil }
        do { try cloud.savePaymentDue(changed); reload() } catch { issue = error.localizedDescription }
    }
    private func reload() {
        do { payments = try cloud.paymentsDue().filter { $0.explicitlyPaid != true } } catch { issue = error.localizedDescription }
    }
}

private struct PaymentDueEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var payment: PaymentDue
    @State private var amount = ""
    @State private var issue: String?
    @State private var confirmingDelete = false
    private var valid: Bool {
        !payment.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && MoneyEntry.amount(amount).map { $0 > 0 } == true
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HippoField("Payment", text: $payment.title, prompt: "e.g. Tuition or piano lesson")
                    HippoField("Amount ($)", text: $amount, prompt: "e.g. 75.00")
                    DatePicker("Due date", selection: Binding(get: { payment.date }, set: { payment.day = MoneyEntry.dayString($0) }), displayedComponents: .date)
                    HippoTextArea(label: "Notes", text: $payment.notes)
                    Toggle("Paid", isOn: Binding(get: { payment.paidAt != nil }, set: { paid in
                        payment.paidAt = paid ? Date() : nil
                        if !paid { payment.paidBudgetStartDay = nil }
                    }))
                    if payment.paidAt != nil {
                        DatePicker("Paid on", selection: Binding(get: { payment.paidAt ?? Date() }, set: { payment.paidAt = $0 }), displayedComponents: .date)
                    }
                    Text("Each entry is a single payment with its own amount and due date.").font(.caption).foregroundStyle(.secondary)
                }
                if payment.cents != 0 {
                    Section { Button("Delete payment", role: .destructive) { confirmingDelete = true } }
                }
            }.hippoForm()
            .navigationTitle(payment.cents == 0 ? "Add Payment" : "Edit Payment")
            .onAppear { amount = payment.cents == 0 ? "" : String(format: "%.2f", Double(payment.cents) / 100) }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save).disabled(!valid) }
            }
            .confirmationDialog("Delete this payment?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete payment", role: .destructive) { payment.deletedAt = Date(); save() }
            }
            .alert("Could not save payment", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
                Button("OK") { issue = nil }
            } message: { Text(issue ?? "") }
        }
    }
    private func save() {
        guard let cents = MoneyEntry.amount(amount), cents > 0 else { return }
        payment.cents = cents
        payment.title = payment.title.trimmingCharacters(in: .whitespacesAndNewlines)
        do { try CloudStore.shared.savePaymentDue(payment); dismiss() } catch { issue = error.localizedDescription }
    }
}

struct RecurringBillsView: View {
    @ObservedObject private var cloud = CloudStore.shared
    @State private var bills: [RecurringBill] = []
    @State private var ledgerEntries: [MoneyEntry] = []
    @State private var owedPayments: [MoneyEntry] = []
    @State private var editingInstallment: PersonDebtPaymentDraft?
    @State private var oneOff: [PaymentDue] = []
    @State private var anchor = Calendar.current.startOfDay(for: Date())
    @State private var configuration = HouseholdConfiguration()
    @State private var offset = 0
    @State private var periodDays = 14
    @State private var scheduleChanges: [PayScheduleChange] = []
    @State private var scheduleChangeToDelete: PayScheduleChange?
    @State private var newPeriodDays = 7
    @State private var scheduleStart = Date()
    @State private var showingBudgetSettings = false
    @State private var budgetDefaults = HouseholdConfiguration()
    @State private var defaultInvestment = "0.00"
    @State private var defaultSavings = "0.00"
    @State private var defaultAdditionalDebt = "0.00"
    @State private var budgetDefaultsLoaded = false
    @State private var budgetSettingsIssue: String?
    @State private var automaticOverdraft = 0
    @State private var editing: RecurringBill?
    @State private var priorCarryoverCents = 0
    @State private var budget: PayPeriodBudget?
    @State private var editingBudget: PayPeriodBudget?
    @State private var importing = false
    @State private var issue: String?
    private let calendar = Calendar(identifier: .gregorian)
    private var schedule: PaySchedule { PaySchedule(anchor: anchor, days: periodDays, changes: scheduleChanges) }
    private var start: Date {
        var result = schedule.start(containing: Date())
        for _ in 0..<abs(offset) { result = offset > 0 ? schedule.end(after: result) : schedule.previous(before: result) }
        return result
    }
    private var end: Date { schedule.end(after: start) }
    private func billKey(_ bill: RecurringBill, _ date: Date) -> String { PayPeriodBudget.billKey(bill, on: date) }
    private func paymentKey(_ payment: PaymentDue) -> String {
        PayPeriodBudget.paymentKey(payment)
    }
    private func isDeferred(_ key: String) -> Bool { budget?.deferredBillKeys?.contains(key) == true }
    private func totalBills(from start: Date, to end: Date, budget: PayPeriodBudget) -> Int {
        budget.billTotal(from: start, to: end, bills: bills, payments: oneOff)
    }
    private func toggleDeferred(_ key: String, recurring: RecurringBill? = nil, date: Date? = nil) {
        guard var changed = budget else { return }
        var keys = Set(changed.deferredBillKeys ?? [])
        let restoring = keys.contains(key)
        if restoring { keys.remove(key) } else { keys.insert(key) }
        changed.deferredBillKeys = keys.sorted()
        do {
            if let recurring, let date { try cloud.setRecurringBillUnpaid(recurring, on: date, unpaid: !restoring) }
            changed.overdraftCents = try cloud.payPeriodBudget(startDay: changed.startDay)?.overdraftCents
            changed.billsSnapshotCents = totalBills(from: start, to: end, budget: changed)
            try cloud.savePayPeriodBudget(changed)
            reload()
        } catch { issue = error.localizedDescription }
    }
    @State private var occurrences: [(bill: RecurringBill, date: Date)] = []
    private func updateOccurrences() {
        occurrences = bills.flatMap { bill in bill.occurrences(from: start, to: end).map { (bill: bill, date: $0) } }.sorted { $0.date < $1.date }
    }
    private var periodOneOff: [PaymentDue] { oneOff.filter { $0.recurringBillID == nil && $0.isInBudget(from: start, to: end) } }
    private var carriedRecurring: [PaymentDue] { oneOff.filter { $0.recurringBillID != nil && $0.isInBudget(from: start, to: end) } }
    private var billTotal: Int { totalBills(from: start, to: end, budget: budget ?? PayPeriodBudget(startDay: MoneyEntry.dayString(start))) }

    private var owedTotal: Int { MoneyEntry.budgetedPayments(owedPayments, from: start, to: end) }
    private var committedTotal: Int { billTotal + owedTotal }

    var body: some View {
        HippoCanvas {
            HippoPageHeader(title: "Budget", summary: Text("Recurring bills & pay periods · recurring bills assumed paid")) {
                Button("Budget settings", systemImage: "gearshape") { showingBudgetSettings = true }
            }
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Button("Previous") { offset -= 1 }
                    Spacer()
                    Button("Current period") { offset = 0 }
                    Spacer()
                    Button("Next") { offset += 1 }
                }
                Text("\(start.formatted(date: .abbreviated, time: .omitted)) – \(calendar.date(byAdding: .day, value: -1, to: end)!.formatted(date: .abbreviated, time: .omitted))").font(.headline)
                Text("Recurring: \(MoneyEntry.money(occurrences.filter { !isDeferred(billKey($0.bill, $0.date)) }.reduce(0) { $0 + $1.bill.cents }))")
                Text("One-off bills: \(MoneyEntry.money(periodOneOff.filter { !isDeferred(paymentKey($0)) }.reduce(0) { $0 + $1.cents }))")
                Text("Delayed recurring bills: \(MoneyEntry.money(carriedRecurring.filter { !isDeferred(paymentKey($0)) }.reduce(0) { $0 + $1.cents }))")
                Text("Total to budget: \(MoneyEntry.money(committedTotal + (budget?.overdraftCents ?? 0)))").font(.title2.bold())
                Text("Includes the start date through the day before the next period. Choose Pay later to move a bill to the next period. Marking a bill paid keeps its amount in the selected period.").font(.callout).foregroundStyle(.secondary)
                ForEach(Array(occurrences.enumerated()), id: \.offset) { _, item in
                    HStack {
                        Text(item.bill.title)
                        Spacer()
                        Text(item.date.formatted(date: .abbreviated, time: .omitted))
                        Text(MoneyEntry.money(item.bill.cents)).monospacedDigit()
                        let key = billKey(item.bill, item.date)
                        Button(isDeferred(key) ? "Budget this bill" : "Pay later") {
                            toggleDeferred(key, recurring: item.bill, date: item.date)
                        }
                    }
                }
                ForEach(periodOneOff) { item in
                    HStack { Text("\(item.title) (one-off)"); Spacer(); Text(item.date.formatted(date: .abbreviated, time: .omitted)); Text(MoneyEntry.money(item.cents)).monospacedDigit()
                        paymentActions(item)
                    }
                }
                ForEach(carriedRecurring) { payment in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(payment.title + " (delayed recurring)")
                            Text("Originally due " + payment.date.formatted(date: .abbreviated, time: .omitted)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(MoneyEntry.money(payment.cents)).monospacedDigit()
                        paymentActions(payment)
                    }
                }
                if occurrences.isEmpty && periodOneOff.isEmpty && carriedRecurring.isEmpty { Text("No bills in this pay period.").foregroundStyle(.secondary) }
            }.padding().hippoCard()
            budgetSummary
            personDebtSection
            Text("Recurring Bills").font(.title2.bold())
            if bills.isEmpty { Text("Add bills or import your Google Calendar .ics export.").foregroundStyle(.secondary) }
            ForEach(bills) { bill in
                Button { editing = bill } label: {
                    HStack { VStack(alignment: .leading) { Text(bill.title).font(.headline); Text("Every \(bill.interval) \(bill.yearly ? "year(s)" : "month(s)") · from \(bill.day)").font(.callout).foregroundStyle(.secondary) }; Spacer(); Text(MoneyEntry.money(bill.cents)) }.padding().hippoCard()
                }.buttonStyle(.plain)
            }
        }
        .hippoCanvasPage("Budget")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Import calendar", systemImage: "square.and.arrow.down") { importing = true }
                Button("Add bill", systemImage: "plus") { editing = RecurringBill(title: "", cents: 0, day: MoneyEntry.dayString(Date())) }
            }
        }
        .task { reload() }
        .onChange(of: cloud.revision) { _, _ in reload() }
        .onChange(of: start) { _, _ in updateOccurrences(); loadBudget() }
        .sheet(isPresented: $showingBudgetSettings) {
            budgetSettings.hippoFinanceSheet(width: 620, height: 690)
        }
        .sheet(item: $editingBudget) { PayPeriodBudgetEditor(budget: $0, billsCents: billTotal, owedCents: owedTotal, priorCarryoverCents: priorCarryoverCents, automaticOverdraft: automaticOverdraft, configuration: configuration).hippoFinanceSheet(width: 680, height: 720) }
        .sheet(item: $editingInstallment) { PersonDebtPaymentEditor(draft: $0).hippoFinanceSheet(width: 520, height: 420) }
        .sheet(item: $editing) { RecurringBillEditor(bill: $0).hippoFinanceSheet(width: 580, height: 650) }
        .sheet(isPresented: $importing) { RecurringBillImporter(configuration: configuration).hippoFinanceSheet(width: 680, height: 720) }
        .alert("Recurring bills", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) { Button("OK") { issue = nil } } message: { Text(issue ?? "") }
    }
    private var budgetSettings: some View {
        NavigationStack {
            Form {
                Section("Pay Periods") {
                    DatePicker("Pay-period anchor date", selection: Binding(get: { anchor }, set: { value in
                        do {
                            try cloud.savePaydayAnchor(MoneyEntry.dayString(value))
                            anchor = value
                            offset = 0
                            reload()
                        } catch { budgetSettingsIssue = error.localizedDescription }
                    }), displayedComponents: .date)
                }
                Section {
                    Stepper("New pay period: every \(newPeriodDays) days", value: $newPeriodDays, in: 1...366)
                    DatePicker("New schedule starts", selection: $scheduleStart, displayedComponents: .date)
                    Button("Save schedule change") {
                        do {
                            try cloud.savePayScheduleChange(PayScheduleChange(startDay: MoneyEntry.dayString(scheduleStart), days: newPeriodDays))
                            reload()
                        } catch { budgetSettingsIssue = error.localizedDescription }
                    }
                } header: {
                    Text("Change Schedule")
                } footer: {
                    Text("The existing schedule continues until this date. Use 7 for weekly or 14 for every two weeks. A change between paydays ends the preceding period on that date.")
                }
                if !scheduleChanges.isEmpty {
                    Section("Saved Schedule Changes") {
                        ForEach(scheduleChanges, id: \.startDay) { change in
                            HStack {
                                Text("Every \(change.days) days starting \(change.startDay)")
                                Spacer()
                                Button("Delete", systemImage: "trash", role: .destructive) {
                                    scheduleChangeToDelete = change
                                }
                                .accessibilityLabel("Delete schedule change starting \(change.startDay)")
                            }
                        }
                    }
                }
                Section("Default Paycheck Estimates") {
                    HippoField(budgetDefaults.ownerName + " · hourly rate ($)", text: $budgetDefaults.ownerHourlyRate, prompt: "Optional")
                    HippoField(budgetDefaults.ownerName + " · take-home %", text: $budgetDefaults.ownerTakeHomePercent)
                    HippoField(budgetDefaults.partnerName + " · hourly rate ($)", text: $budgetDefaults.partnerHourlyRate, prompt: "Optional")
                    HippoField(budgetDefaults.partnerName + " · take-home %", text: $budgetDefaults.partnerTakeHomePercent)
                    Text("New paycheck estimates start with these rates. Leave an hourly rate blank to enter it per paycheck.").font(.callout).foregroundStyle(.secondary)
                }.disabled(!budgetDefaultsLoaded)
                Section("Budget Defaults") {
                    HippoField("Default investment per pay period ($)", text: $defaultInvestment)
                    HippoField("Default savings per pay period ($)", text: $defaultSavings)
                    HippoField("Default additional debt payment per pay period ($)", text: $defaultAdditionalDebt)
                    Button("Save budget defaults", action: saveBudgetDefaults)
                        .disabled(preparedBudgetDefaults == nil)
                }.disabled(!budgetDefaultsLoaded)
            }
            .hippoForm()
            .navigationTitle("Budget Settings")
            .confirmationDialog(
                "Delete this schedule change?",
                isPresented: Binding(get: { scheduleChangeToDelete != nil }, set: { if !$0 { scheduleChangeToDelete = nil } }),
                titleVisibility: .visible,
                presenting: scheduleChangeToDelete
            ) { change in
                Button("Delete change", role: .destructive) {
                    do {
                        try cloud.deletePayScheduleChange(startDay: change.startDay)
                        reload()
                    } catch { budgetSettingsIssue = error.localizedDescription }
                }
            } message: { change in
                Text("The schedule before \(change.startDay) will continue until the next saved change. Saved budget entries will stay associated with their original start dates.")
            }
            .task {
                budgetDefaultsLoaded = false
                do {
                    budgetDefaults = try cloud.householdConfiguration()
                    defaultInvestment = String(format: "%.2f", Double(budgetDefaults.defaultInvestmentCents) / 100)
                    defaultSavings = String(format: "%.2f", Double(budgetDefaults.defaultSavingsCents ?? 0) / 100)
                    defaultAdditionalDebt = String(format: "%.2f", Double(budgetDefaults.defaultAdditionalDebtCents ?? 0) / 100)
                    budgetDefaultsLoaded = true
                } catch { budgetSettingsIssue = error.localizedDescription }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showingBudgetSettings = false }
                }
            }
            .alert("Budget Settings", isPresented: Binding(get: { budgetSettingsIssue != nil }, set: { if !$0 { budgetSettingsIssue = nil } })) {
                Button("OK") { budgetSettingsIssue = nil }
            } message: { Text(budgetSettingsIssue ?? "") }
        }
    }

    private var preparedBudgetDefaults: HouseholdConfiguration? {
        guard budgetDefaultsLoaded, let investment = MoneyEntry.amount(defaultInvestment),
              let savings = MoneyEntry.amount(defaultSavings), let additionalDebt = MoneyEntry.amount(defaultAdditionalDebt) else { return nil }
        var prepared = budgetDefaults
        prepared.defaultInvestmentCents = investment
        prepared.defaultSavingsCents = savings
        prepared.defaultAdditionalDebtCents = additionalDebt
        return prepared.isValid ? prepared : nil
    }

    private func saveBudgetDefaults() {
        guard let prepared = preparedBudgetDefaults else { return }
        do {
            var latest = try cloud.householdConfiguration()
            latest.ownerHourlyRate = prepared.ownerHourlyRate
            latest.partnerHourlyRate = prepared.partnerHourlyRate
            latest.ownerTakeHomePercent = prepared.ownerTakeHomePercent
            latest.partnerTakeHomePercent = prepared.partnerTakeHomePercent
            latest.defaultInvestmentCents = prepared.defaultInvestmentCents
            latest.defaultSavingsCents = prepared.defaultSavingsCents
            latest.defaultAdditionalDebtCents = prepared.defaultAdditionalDebtCents
            try cloud.saveHouseholdConfiguration(latest)
            reload()
            showingBudgetSettings = false
        } catch { budgetSettingsIssue = error.localizedDescription }
    }

    private var owedPeople: [String] {
        let balances = Dictionary(grouping: ledgerEntries, by: \.person).mapValues(MoneyEntry.balance)
        let pending = owedPayments.filter(\.isPlannedPayment).map(\.person)
        return Set(balances.filter { $0.value < 0 }.keys).union(pending).sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }
    }

    @ViewBuilder
    private func paymentActions(_ payment: PaymentDue) -> some View {
        if payment.paidAt != nil {
            Label("Paid", systemImage: "checkmark.circle").foregroundStyle(.secondary)
            Button("Undo paid") { setPaymentPaid(payment, paid: false) }
        } else {
            let deferred = isDeferred(paymentKey(payment))
            Button(deferred ? "Budget this bill" : "Pay later") { toggleDeferred(paymentKey(payment)) }
            if !deferred {
                Button("Mark paid") { setPaymentPaid(payment, paid: true) }
            }
        }
    }

    private func setPaymentPaid(_ payment: PaymentDue, paid: Bool) {
        var updated = payment
        updated.paidAt = paid ? Date() : nil
        updated.paidBudgetStartDay = paid ? MoneyEntry.dayString(start) : nil
        updated.explicitlyPaid = nil
        do { try cloud.savePaymentDue(updated); reload() } catch { issue = error.localizedDescription }
    }

    private var personDebtSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Money Owed to People").font(.title2.bold())
            if owedPeople.isEmpty {
                Text("Amounts you owe in Finances → Owed appear here.").foregroundStyle(.secondary)
            }
            ForEach(owedPeople, id: \.self) { person in
                let balance = max(0, -MoneyEntry.balance(ledgerEntries.filter { $0.person == person }))
                let pending = owedPayments.filter { $0.person == person && $0.isPlannedPayment }
                let available = max(0, balance - MoneyEntry.balance(pending))
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(person).font(.headline)
                        Spacer()
                        Text("\(MoneyEntry.money(balance)) owed")
                    }
                    HStack {
                        Text("\(MoneyEntry.money(available)) left to plan").foregroundStyle(.secondary)
                        Spacer()
                        Button("Plan payment") {
                            editingInstallment = PersonDebtPaymentDraft(person: person, day: MoneyEntry.dayString(start), available: available)
                        }.disabled(available == 0)
                    }
                    ForEach(pending.sorted { ($0.budgetDay ?? "") < ($1.budgetDay ?? "") }) { payment in
                        HStack {
                            Button("\(MoneyEntry.money(payment.cents)) · \(payment.budgetDay ?? payment.day)") {
                                editingInstallment = PersonDebtPaymentDraft(
                                    person: person, day: payment.budgetDay ?? payment.day,
                                    available: max(0, balance - MoneyEntry.balance(pending.filter { $0.id != payment.id })),
                                    installment: payment
                                )
                            }
                            Spacer()
                            Button("Mark paid") { setPersonPaymentPaid(payment, paid: true) }
                        }
                    }
                }
                Divider()
            }
            if owedPayments.contains(where: { $0.paidAt != nil }) {
                DisclosureGroup("Paid") {
                    ForEach(owedPayments.filter { $0.paidAt != nil }) { payment in
                        HStack {
                            Text("\(payment.person) · \(MoneyEntry.money(payment.cents))")
                            if let date = payment.paidAt { Text(date, style: .date).foregroundStyle(.secondary) }
                            Spacer()
                            Button("Undo paid") { setPersonPaymentPaid(payment, paid: false) }
                        }
                    }
                }
            }
        }.padding().hippoCard()
    }

    private func setPersonPaymentPaid(_ payment: MoneyEntry, paid: Bool) {
        var updated = payment
        updated.paidAt = paid ? Date() : nil
        updated.day = paid ? MoneyEntry.dayString(Date()) : payment.budgetDay ?? payment.day
        do { try cloud.saveBudgetedMoneyPayment(updated, replacing: payment); reload() }
        catch { issue = error.localizedDescription }
    }

    private var budgetSummary: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Pay-Period Budget").font(.title2.bold())
                Spacer()
                Button("Edit budget & paychecks") { editingBudget = budget }.disabled(budget == nil)
            }
            if let budget {
                ForEach(budget.paychecks) { paycheck in
                    HStack {
                        Text(paycheck.name + (paycheck.useActualAmount ? "" : " (estimate)"))
                        Spacer()
                        if let net = paycheck.netAmount { Text(MoneyEntry.money(BudgetPaycheck.roundedCents(net))).monospacedDigit() }
                    }
                }
                budgetLine("Paychecks / other income", cents: budget.incomeCents)
                budgetLine("Extra from previous paycheck", cents: budget.includePriorCarryover ? priorCarryoverCents : 0)
                budgetLine("Total income", cents: budget.totalIncomeCents(priorCarryoverCents: priorCarryoverCents))
                budgetLine("Bills (automatic)", cents: -billTotal)
                budgetLine("Payments to people", cents: -owedTotal)
                budgetLine("Overdraft from previous period", cents: -(budget.overdraftCents ?? 0))
                budgetLine("Additional to debt", cents: -budget.additionalDebtCents)
                budgetLine("Investments", cents: -budget.investmentCents)
                budgetLine("Savings", cents: -budget.savingsCents)
                budgetLine("Extra for next paycheck", cents: -budget.carryoverCents)
                budgetLine("Extra spending allowance", cents: budget.extraSpendingCents ?? 0)
                budgetLine("Overdraft going to next period", cents: budget.nextOverdraftCents(billsCents: committedTotal, priorCarryoverCents: priorCarryoverCents))
                Divider()
                budgetLine("Free spending", cents: budget.freeSpendingCents(billsCents: committedTotal, priorCarryoverCents: priorCarryoverCents)).font(.headline)
                if budget.incomeCents == nil { Text("Add paycheck amounts or hours to calculate income and free spending.").foregroundStyle(.secondary) }
                if !budget.notes.isEmpty { Text(budget.notes).font(.callout) }
                Text("Income − bills − payments to people − overdraft − extra debt − investments − savings − extra for next paycheck. Each pay period has its own saved inputs.").font(.callout).foregroundStyle(.secondary)
            }
        }.padding().hippoCard()
    }
    private func budgetLine(_ title: String, cents: Int?) -> some View {
        HStack { Text(title); Spacer(); Text(cents.map { MoneyEntry.money($0) } ?? "—").monospacedDigit() }
    }
    private func loadBudget() {
        budget = nil
        do {
            var loaded = try cloud.payPeriodBudget(startDay: MoneyEntry.dayString(start)) ?? cloud.newPayPeriodBudget(startDay: MoneyEntry.dayString(start))
            let saved = try cloud.savedPayPeriodBudgets()
            let amounts = PayPeriodBudget.priorAmounts(before: start, schedule: schedule, saved: saved, bills: bills, payments: oneOff, owedPayments: owedPayments)
            automaticOverdraft = amounts.overdraft
            priorCarryoverCents = amounts.carryover
            loaded.overdraftCents = loaded.overdraftCents ?? amounts.overdraft
            budget = loaded

        }
        catch { issue = error.localizedDescription }
    }
    private func reload() {
        do {
            bills = try cloud.recurringBills()
            ledgerEntries = try cloud.moneyEntries()
            owedPayments = try cloud.budgetedMoneyPayments()
            configuration = try cloud.householdConfiguration()
            periodDays = try cloud.payPeriodDays()
            scheduleChanges = try cloud.payScheduleChanges()
            if let day = try cloud.paydayAnchor() { anchor = MoneyEntry(person: "", title: "", day: day, cents: 0).date }
            let saved = try cloud.savedPayPeriodBudgets()
            var deferredPeriods: [String: Set<String>] = [:]
            for budget in saved {
                for key in budget.deferredBillKeys ?? [] {
                    deferredPeriods[key, default: []].insert(budget.startDay)
                }
            }
            oneOff = try cloud.paymentsDue().map { payment in
                payment.restoringPaidAllocation(schedule: schedule, deferredPeriods: deferredPeriods[paymentKey(payment)] ?? [])
            }
            updateOccurrences()
            loadBudget()
        } catch { issue = error.localizedDescription }
    }
}

private struct PersonDebtPaymentDraft: Identifiable {
    var id: String { installment?.id.uuidString ?? person }
    let person: String
    let day: String
    let available: Int
    var installment: MoneyEntry?
}

private struct PersonDebtPaymentEditor: View {
    @Environment(\.dismiss) private var dismiss
    let draft: PersonDebtPaymentDraft
    @State private var date = Date()
    @State private var amount = ""
    @State private var issue: String?
    @State private var confirmingRemoval = false

    private var available: Int { draft.available }
    private var valid: Bool { MoneyEntry.amount(amount).map { $0 > 0 && $0 <= available } == true }

    var body: some View {
        NavigationStack {
            Form {
                LabeledContent("Pay to", value: draft.person)
                LabeledContent("Available to plan", value: MoneyEntry.money(available))
                HippoField("Payment amount ($)", text: $amount, prompt: "0.00")
                DatePicker("Budget this payment on", selection: $date, displayedComponents: .date)
                Text("This amount comes out of free spending in the pay period that includes this date.")
                    .foregroundStyle(.secondary)
                if draft.installment != nil {
                    Button("Remove planned payment", role: .destructive) { confirmingRemoval = true }
                }
                if let issue { Text(issue).foregroundStyle(.red) }
            }.hippoForm()
            .navigationTitle(draft.installment == nil ? "Plan Payment" : "Edit Planned Payment")
            .onAppear {
                date = MoneyEntry(person: "", title: "", day: draft.day, cents: 0).date
                if let installment = draft.installment {
                    amount = String(format: "%.2f", Double(installment.cents) / 100)
                }
            }
            .confirmationDialog("Remove this planned payment?", isPresented: $confirmingRemoval, titleVisibility: .visible) {
                Button("Remove payment", role: .destructive) { save(removing: true) }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save() }.disabled(!valid) }
            }
        }
    }

    private func save(removing: Bool = false) {
        var payment = draft.installment ?? MoneyEntry(person: draft.person, title: "Payment", day: draft.day, cents: 0)
        if removing {
            payment.deletedAt = Date()
        } else {
            guard valid, let cents = MoneyEntry.amount(amount) else { return }
            payment.cents = cents
            payment.day = MoneyEntry.dayString(date)
            payment.budgetDay = payment.day
        }
        do { try CloudStore.shared.saveBudgetedMoneyPayment(payment, replacing: draft.installment); dismiss() }
        catch { issue = error.localizedDescription }
    }
}

private struct RecurringBillEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var bill: RecurringBill
    @State private var amount = ""
    @State private var issue: String?
    @State private var deleting = false
    private var valid: Bool { !bill.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (MoneyEntry.amount(amount) ?? 0) > 0 }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HippoField("Bill", text: $bill.title, prompt: "Bill name")
                    HippoField("Amount ($)", text: $amount, prompt: "12.34")
                    DatePicker("First occurrence", selection: Binding(get: { bill.date }, set: { bill.day = MoneyEntry.dayString($0) }), displayedComponents: .date)
                    Toggle("Yearly", isOn: $bill.yearly)
                    if !bill.yearly {
                        Toggle("Due on the last day of each month", isOn: Binding(get: {
                            bill.monthEnd ?? (Calendar.current.component(.day, from: bill.date) == Calendar.current.range(of: .day, in: .month, for: bill.date)!.count)
                        }, set: { bill.monthEnd = $0 }))
                        Text("Month-end bills use February 28 or 29 and return to the last day in longer months.").font(.callout).foregroundStyle(.secondary)
                    }
                    Stepper("Every \(bill.interval) \(bill.yearly ? "years" : "months")", value: $bill.interval, in: 1...120)
                    HippoTextArea(label: "Notes", text: $bill.notes)
                    Text("Assumed paid. Fixed dates skip months without that date (including February 29 in non-leap years).").font(.callout).foregroundStyle(.secondary)
                    if bill.count != nil || bill.until != nil || !bill.excluded.isEmpty { Text("Calendar end limits and excluded dates are preserved.").font(.callout) }
                }
                if bill.cents > 0 { Button("Delete recurring bill", role: .destructive) { deleting = true } }
            }.hippoForm()
            .navigationTitle("Recurring Bill")
            .onAppear { amount = bill.cents == 0 ? "" : String(format: "%.2f", Double(bill.cents) / 100) }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save() }.disabled(!valid) }
            }
            .confirmationDialog("Delete recurring bill?", isPresented: $deleting, titleVisibility: .visible) { Button("Delete", role: .destructive) { bill.deletedAt = Date(); save() } }
            .alert("Could not save", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) { Button("OK") { issue = nil } } message: { Text(issue ?? "") }
        }
    }
    private func save() {
        guard let cents = MoneyEntry.amount(amount), cents > 0 else { return }
        bill.cents = cents; bill.title = bill.title.trimmingCharacters(in: .whitespacesAndNewlines)
        do { try CloudStore.shared.saveRecurringBill(bill); dismiss() } catch { issue = error.localizedDescription }
    }
}

private struct RecurringBillImporter: View {
    @Environment(\.dismiss) private var dismiss
    @State var configuration: HouseholdConfiguration
    private let calendar = Calendar(identifier: .gregorian)
    private var validWindow: Bool { configuration.budgetStart < configuration.budgetEnd }

    @State private var choosing = false
    @State private var parsing = false
    @State private var saving = false
    @State private var operation: Task<Void, Never>?
    private var busy: Bool { parsing || saving }
    @State private var bills: [RecurringBill] = []
    @State private var warnings: [String] = []
    @State private var amounts: [UUID: String] = [:]
    @State private var selected: Set<UUID> = []
    @State private var page = 0
    @State private var warningPage = 0
    @State private var issue: String?
    private var valid: Bool { !selected.isEmpty && bills.filter { selected.contains($0.id) }.allSatisfy { (MoneyEntry.amount(amounts[$0.id] ?? "") ?? 0) > 0 } }
    var body: some View {
        NavigationStack {
            Form {
                Section("Import Date Range") {
                    DatePicker("Starts", selection: Binding(
                        get: { configuration.budgetStart },
                        set: { configuration.budgetStartDay = MoneyEntry.dayString($0) }
                    ), displayedComponents: .date)
                    DatePicker("Ends", selection: Binding(
                        get: { calendar.date(byAdding: .day, value: -1, to: configuration.budgetEnd)! },
                        set: { configuration.budgetEndDay = MoneyEntry.dayString(calendar.date(byAdding: .day, value: 1, to: $0)!) }
                    ), displayedComponents: .date)
                    if !validWindow {
                        Text("The end date must be on or after the start date.").foregroundStyle(.secondary)
                    }
                }.disabled(busy)
                Section("Export from Google Calendar on a Computer") {
                    Text("Open Calendar settings → Import & export → Export. Unzip the download and choose the .ics file for your bills calendar.")
                    Text("Only series with a bill due in the selected date range are included. Monthly and yearly series are supported. Other patterns and series with changed individual occurrences are listed for manual review. Reimporting skips existing calendar identities, including deleted bills.")
                    Button("Choose .ics file") { choosing = true }.disabled(busy || !validWindow)
                    if busy { ProgressView(saving ? "Saving bills…" : "Reading calendar…").frame(maxWidth: .infinity, alignment: .leading) }
                }
                if !bills.isEmpty {
                    Section("Review Bills and Confirm Every Amount") {
                        if bills.count > 50 {
                            HStack {
                                Button("Previous bills") { page -= 1 }.disabled(page == 0)
                                Spacer()
                                Text("\(page * 50 + 1)–\(min(bills.count, (page + 1) * 50)) of \(bills.count)")
                                Spacer()
                                Button("Next bills") { page += 1 }.disabled((page + 1) * 50 >= bills.count)
                            }
                        }
                        ForEach(Array(bills.dropFirst(page * 50).prefix(50))) { bill in
                            VStack(alignment: .leading) {
                                Toggle(bill.title, isOn: Binding(get: { selected.contains(bill.id) }, set: { if $0 { selected.insert(bill.id) } else { selected.remove(bill.id) } }))
                                Text("\(bill.yearly ? "Yearly" : "Monthly") · every \(bill.interval) · from \(bill.day)").font(.callout)
                                HippoField("Amount ($)", text: Binding(get: { amounts[bill.id] ?? "" }, set: { amounts[bill.id] = $0 }), prompt: "Required")
                            }
                        }
                    }
                }
                if !warnings.isEmpty {
                    Section("Import Summary & Items to Review") {
                        ForEach(Array(warnings.enumerated().dropFirst(warningPage * 50).prefix(50)), id: \.offset) { _, text in Text(text) }
                        if warnings.count > 50 {
                            HStack {
                                Button("Previous messages") { warningPage -= 1 }.disabled(warningPage == 0)
                                Spacer()
                                Text("Page \(warningPage + 1) of \((warnings.count + 49) / 50)")
                                Spacer()
                                Button("Next messages") { warningPage += 1 }.disabled((warningPage + 1) * 50 >= warnings.count)
                            }
                        }
                    }
                }
            }.hippoForm()
            .disabled(saving)
            .navigationTitle("Import Recurring Bills")
            .interactiveDismissDisabled(busy)
            .onChange(of: configuration.budgetStartDay) { _, _ in clearPreview() }
            .onChange(of: configuration.budgetEndDay) { _, _ in clearPreview() }
            .onDisappear { operation?.cancel() }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(parsing ? "Cancel import" : "Cancel") { operation?.cancel(); dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) { Button("Import \(selected.count) bills") { save() }.disabled(!valid || busy) }
            }
            .fileImporter(isPresented: $choosing, allowedContentTypes: [UTType(filenameExtension: "ics") ?? .data]) { result in
                switch result {
                case .success(let url): load(url)
                case .failure(let error): issue = error.localizedDescription
                }
            }
            .alert("Calendar import", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) { Button("OK") { issue = nil } } message: { Text(issue ?? "") }
        }
    }
    private func clearPreview() {
        bills = []; selected = []; amounts = [:]; warnings = []; page = 0; warningPage = 0
    }

    private func load(_ url: URL) {
        operation?.cancel()
        parsing = true
        clearPreview()
        operation = Task { @MainActor in
            defer { parsing = false }
            do {
                let preview = try await BillCalendarImport.load(url, configuration: configuration)
                try Task.checkCancellation()
                let known = Set(try CloudStore.shared.recurringBills(includeDeleted: true).compactMap(\.sourceUID))
                bills = preview.bills.filter { !known.contains($0.sourceUID ?? "") }
                warnings = preview.warnings
                if preview.inactiveCount > 0 { warnings.append("\(preview.inactiveCount) series skipped because no bills are due in the selected date range.") }
                let skipped = preview.bills.count - bills.count
                if skipped > 0 { warnings.append("\(skipped) previously imported series skipped.") }
                if preview.bills.isEmpty && warnings.isEmpty { warnings = ["No recurring monthly or yearly bills found."] }
                selected = Set(bills.map(\.id))
                amounts = Dictionary(uniqueKeysWithValues: bills.map { ($0.id, $0.cents > 0 ? String(format: "%.2f", Double($0.cents) / 100) : "") })
            } catch is CancellationError { /* Closing the sheet cancels parsing without an alert. */ }
            catch { issue = error.localizedDescription }
        }
    }
    private func save() {
        guard valid, !busy else { return }
        let importing = bills.filter { selected.contains($0.id) }.map { bill in
            var copy = bill; copy.cents = MoneyEntry.amount(amounts[bill.id] ?? "")!; return copy
        }
        saving = true
        operation = Task { @MainActor in
            defer { saving = false }
            do {
                _ = try await CloudStore.shared.importRecurringBills(importing)
                dismiss()
            } catch { issue = error.localizedDescription }
        }
    }

}

private struct PayPeriodBudgetEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var budget: PayPeriodBudget
    let billsCents: Int
    let owedCents: Int
    let priorCarryoverCents: Int
    let automaticOverdraft: Int
    let configuration: HouseholdConfiguration
    @State private var automatic = true
    @State private var extraSpending = "0.00"
    @State private var debt = "0.00"
    @State private var investments = "0.00"
    @State private var savings = "0.00"
    @State private var carryover = "0.00"
    @State private var overdraft = "0.00"
    @State private var issue: String?
    private var preview: PayPeriodBudget? {
        let resolved = budget.applyingAllocationDefaults(configuration)
        let debtCents = budget.usesDefaultAdditionalDebt == true ? resolved.additionalDebtCents : MoneyEntry.amount(debt)
        let investmentCents = budget.usesDefaultInvestment == true ? resolved.investmentCents : MoneyEntry.amount(investments)
        let savingsCents = budget.usesDefaultSavings == true ? resolved.savingsCents : MoneyEntry.amount(savings)
        guard let debtCents, let investmentCents, let savingsCents, let carryover = MoneyEntry.amount(carryover),
              let overdraft = MoneyEntry.amount(overdraft), overdraft >= 0,
              let extra = MoneyEntry.amount(extraSpending), extra >= 0,
              budget.paychecks.allSatisfy(\.isValid) else { return nil }
        var copy = budget
        copy.additionalDebtCents = debtCents; copy.investmentCents = investmentCents
        copy.savingsCents = savingsCents; copy.carryoverCents = carryover; copy.overdraftCents = automatic ? automaticOverdraft : overdraft
        copy.extraSpendingCents = extra; copy.billsSnapshotCents = billsCents
        return copy
    }
    var body: some View {
        NavigationStack {
            Form {
                Section("Paychecks and Other Income · \(budget.startDay)") {
                    Text("Enter an actual take-home amount, or estimate it from hours × hourly rate × take-home %. Add each paycheck or other income separately.").font(.callout).foregroundStyle(.secondary)
                    ForEach($budget.paychecks) { $paycheck in
                        VStack(alignment: .leading, spacing: 10) {
                            BudgetPaycheckFields(paycheck: $paycheck)
                            Button("Remove income", role: .destructive) { budget.paychecks.removeAll { $0.id == paycheck.id } }
                        }.padding(.vertical, 8)
                    }
                    Menu("Add paycheck or income", systemImage: "plus") {
                        Button(Reminder.Owner.husband.displayName + " · estimate from hours") { budget.paychecks.append(HouseholdConfiguration.cached(in: HouseHippoRuntime.defaults).estimatedPaycheck(partner: true)) }
                        Button(Reminder.Owner.me.displayName + " · estimate from hours") { budget.paychecks.append(HouseholdConfiguration.cached(in: HouseHippoRuntime.defaults).estimatedPaycheck(partner: false)) }
                        Button("Actual paycheck / other income") { budget.paychecks.append(BudgetPaycheck()) }
                    }
                }
                Section("Budget Allocations ($)") {
                    LabeledContent("Bills (automatic)", value: MoneyEntry.money(billsCents))
                    LabeledContent("Payments to people", value: MoneyEntry.money(owedCents))
                    allocationField("Additional to debt", toggle: "Use default additional debt payment",
                                    text: $debt, usesDefault: $budget.usesDefaultAdditionalDebt,
                                    defaultCents: configuration.defaultAdditionalDebtCents ?? 0)
                    allocationField("Investments", toggle: "Use default investment",
                                    text: $investments, usesDefault: $budget.usesDefaultInvestment,
                                    defaultCents: configuration.defaultInvestmentCents)
                    allocationField("Savings", toggle: "Use default savings",
                                    text: $savings, usesDefault: $budget.usesDefaultSavings,
                                    defaultCents: configuration.defaultSavingsCents ?? 0)
                    Toggle("Use automatic overdraft", isOn: $automatic)
                    LabeledContent("Automatic overdraft", value: MoneyEntry.money(automaticOverdraft))
                    if !automatic { HippoField("Overdraft from previous period", text: $overdraft, prompt: "0.00") }
                    HippoField("Extra free spending", text: $extraSpending, prompt: "0.00")
                    Text("Adds spending money even when the budget is short. This allowance is treated as borrowed money and added to next period’s overdraft, along with any existing shortfall.").font(.callout).foregroundStyle(.secondary)
                    HippoField("Extra for next paycheck", text: $carryover, prompt: "0.00")
                    Toggle("Include extra from previous paycheck in income", isOn: $budget.includePriorCarryover)
                    LabeledContent("Extra from previous paycheck", value: MoneyEntry.money(priorCarryoverCents))
                    Text("Enter a positive overdraft to cover overspending from the previous period; it is added to this period’s bills. Extra for next paycheck sets money aside and can be included in the next period’s income. Change the default allocations in Budget settings.").font(.callout).foregroundStyle(.secondary)
                    HippoTextArea(label: "Notes", text: $budget.notes)
                }
                Section("Budget Preview") {
                    if let preview {
                        LabeledContent("Overdraft going to next period", value: MoneyEntry.money(preview.nextOverdraftCents(billsCents: billsCents + owedCents, priorCarryoverCents: priorCarryoverCents)))
                        LabeledContent("Income", value: preview.totalIncomeCents(priorCarryoverCents: priorCarryoverCents).map { MoneyEntry.money($0) } ?? "Add income")
                        LabeledContent("Free spending", value: preview.freeSpendingCents(billsCents: billsCents + owedCents, priorCarryoverCents: priorCarryoverCents).map { MoneyEntry.money($0) } ?? "Add income")
                    } else { Text("Complete each income entry and use valid dollar amounts for all allocations.").foregroundStyle(.secondary) }
                    Text("Estimated income uses the take-home percentage on each paycheck. Set the starting percentages for new estimates in Budget settings. Replace estimates with actual amounts when available. Totals sum unrounded estimates before rounding to cents.").font(.callout).foregroundStyle(.secondary)
                }
            }.hippoForm()
            .navigationTitle("Pay-Period Budget")
            .onAppear {
                debt = dollars(budget.additionalDebtCents); investments = dollars(budget.investmentCents)
                savings = dollars(budget.savingsCents); carryover = dollars(budget.carryoverCents)
                overdraft = dollars(budget.overdraftCents ?? 0)
                extraSpending = dollars(budget.extraSpendingCents ?? 0)
                do { automatic = try CloudStore.shared.payPeriodBudget(startDay: budget.startDay)?.overdraftCents == nil }
                catch { issue = error.localizedDescription }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save() }.disabled(preview == nil) }
            }
            .alert("Could not save budget", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) { Button("OK") { issue = nil } } message: { Text(issue ?? "") }
        }
    }
    @ViewBuilder
    private func allocationField(_ title: String, toggle: String, text: Binding<String>,
                                 usesDefault: Binding<Bool?>, defaultCents: Int) -> some View {
        Toggle(toggle, isOn: Binding(get: { usesDefault.wrappedValue == true }, set: { usesDefault.wrappedValue = $0 }))
        if usesDefault.wrappedValue == true {
            LabeledContent(title, value: MoneyEntry.money(defaultCents))
        } else {
            HippoField(title, text: text, prompt: "0.00")
        }
    }
    private func dollars(_ cents: Int) -> String { String(format: "%.2f", Double(cents) / 100) }
    private func save() {
        guard var preview else { return }
        if automatic { preview.overdraftCents = nil }
        do { try CloudStore.shared.savePayPeriodBudget(preview); dismiss() } catch { issue = error.localizedDescription }
    }
}

private struct BudgetPaycheckFields: View {
    @Binding var paycheck: BudgetPaycheck
    var body: some View {
        HippoField("Person / income source", text: $paycheck.name, prompt: "Paycheck, refund, or other income")
        Toggle("Use actual take-home amount", isOn: $paycheck.useActualAmount)
        if paycheck.useActualAmount {
            HippoField("Take-home amount ($)", text: $paycheck.actualAmount, prompt: "Required; zero is allowed")
            HippoField("Hours (optional reference)", text: $paycheck.hours, prompt: "Hours worked")
        } else {
            HippoField("Hours", text: $paycheck.hours, prompt: "e.g. 33.25")
            HippoField("Hourly rate ($)", text: $paycheck.hourlyRate, prompt: "Hourly rate")
            HippoField("Take-home (% of gross)", text: $paycheck.takeHomePercent, prompt: "e.g. 82.402603")
            if let amount = paycheck.netAmount { Text("Estimated take-home: \(MoneyEntry.money(BudgetPaycheck.roundedCents(amount)))").font(.headline) }
        }
    }
}

private struct DebtSection: View {
    @ObservedObject private var cloud = CloudStore.shared
    @State private var debts: [Debt] = []
    @State private var editing: Debt?
    @State private var showPaidOff = false
    @State private var issue: String?
    private var active: [Debt] { debts.filter { !$0.isPaidOff } }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Debts").font(.title2.bold())
                Spacer()
                Button("Add debt", systemImage: "plus") { editing = Debt(title: "") }
            }
            Text("\(MoneyEntry.money(active.reduce(0) { $0 + $1.balance })) outstanding across \(active.count) debts")
                .foregroundStyle(.secondary)
            Toggle("Show paid-off debts", isOn: $showPaidOff)
            if debts.isEmpty { Text("Add a debt to track its balance and history.").foregroundStyle(.secondary) }
            ForEach(debts.filter { showPaidOff || !$0.isPaidOff }) { debt in
                Button { editing = debt } label: {
                    HStack {
                        Image(systemName: debt.isPaidOff ? "checkmark.circle.fill" : "creditcard")
                        VStack(alignment: .leading) {
                            Text(debt.title).font(.headline)
                            Text(debt.isPaidOff ? "Paid off" : "Balance & history").font(.caption)
                        }
                        Spacer()
                        Text(MoneyEntry.money(debt.balance)).monospacedDigit()
                    }.padding(14).hippoCard().contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
        .task { reload() }
        .onChange(of: cloud.revision) { _, _ in reload() }
        .sheet(item: $editing) { DebtEditor(debt: $0).hippoFinanceSheet(width: 580, height: 650) }
        .alert("Debts", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("OK") { issue = nil }
        } message: { Text(issue ?? "") }
    }
    private func reload() {
        do { debts = try cloud.debts() } catch { issue = error.localizedDescription }
    }
}

private struct DebtEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var debt: Debt
    @State private var amount = ""
    @State private var note = ""
    @State private var issue: String?
    @State private var confirmingPayoff = false
    private var valid: Bool {
        !debt.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && MoneyEntry.amount(amount).map { $0 >= 0 } == true
    }
    var body: some View {
        NavigationStack {
            Form {
                Section(debt.isPaidOff ? "Paid off" : "Current balance") {
                    HippoField("Debt", text: $debt.title, prompt: "e.g. Car loan")
                    HippoField("Balance ($)", text: $amount, prompt: "e.g. 2500.00")
                    HippoField("Update note", text: $note, prompt: "e.g. Monthly payment or interest")
                    Text("Save a new balance to keep a dated record. A positive balance reopens a paid-off debt.")
                        .font(.caption).foregroundStyle(.secondary)
                    if !debt.history.isEmpty && !debt.isPaidOff {
                        Button("Mark paid off", systemImage: "checkmark.circle") { confirmingPayoff = true }
                    }
                }
                Section("Balance History") {
                    ForEach(Array(debt.history.reversed())) { update in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(MoneyEntry.money(update.cents)).bold()
                                if update.paidOff { Text("Paid off").foregroundStyle(.tint) }
                                Spacer()
                                Text(update.date.formatted(date: .abbreviated, time: .shortened)).font(.caption)
                            }
                            if !update.note.isEmpty { Text(update.note).font(.callout).foregroundStyle(.secondary) }
                        }
                    }
                }
            }.hippoForm()
            .navigationTitle(debt.history.isEmpty ? "Add Debt" : "Debt Balance & History")
            .onAppear { amount = debt.history.isEmpty ? "" : String(format: "%.2f", Double(debt.balance) / 100) }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: { save(paidOff: false) }).disabled(!valid) }
            }
            .confirmationDialog("Mark this debt as paid off? Its balance will be recorded as $0.00.", isPresented: $confirmingPayoff, titleVisibility: .visible) {
                Button("Mark paid off") { save(paidOff: true) }
            }
            .alert("Could not save debt", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
                Button("OK") { issue = nil }
            } message: { Text(issue ?? "") }
        }
    }
    private func save(paidOff: Bool) {
        guard !debt.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let cents = paidOff ? 0 : MoneyEntry.amount(amount), cents >= 0 else { return }
        var changed = debt
        changed.title = changed.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if changed.history.isEmpty || cents != changed.balance || paidOff != changed.isPaidOff || !note.isEmpty {
            changed.updateBalance(cents, note: note, paidOff: paidOff || (changed.isPaidOff && cents == 0))
        }
        do { try CloudStore.shared.saveDebt(changed); dismiss() } catch { issue = error.localizedDescription }
    }
}

struct ChecklistsView: View {
    @ObservedObject private var cloud = CloudStore.shared
    @State private var lists: [HouseholdChecklist] = []
    @State private var draft: HouseholdChecklist?
    @State private var showCompleted = false
    @State private var issue: String?
    private var templates: [HouseholdChecklist] { lists.filter(\.isTemplate) }
    private var instances: [HouseholdChecklist] { lists.filter { !$0.isTemplate && (showCompleted || !$0.isComplete) } }
    var body: some View {
        HippoCanvas {
            HippoPageHeader(title: "Checklists", summary: Text("Reusable templates and independent checklists")) {
                Toggle("Show completed", isOn: $showCompleted)
            }
            if lists.isEmpty {
                HippoEmptyState(title: "Make a reusable checklist", icon: "list.bullet.clipboard", message: "Create a template for packing, cleaning, or hosting, then start a fresh copy whenever you need it.")
            }
            Text("Templates").font(.title2.bold())
            ForEach(templates) { template in
                VStack(alignment: .leading, spacing: 10) {
                    Text(template.title).font(.headline)
                    Text("\(template.items.count) items").foregroundStyle(.secondary)
                    HStack {
                        Button("Start checklist", systemImage: "play.fill") { perform { try cloud.saveChecklist(template.start()) } }
                            .buttonStyle(.borderedProminent)
                        Button("Edit") { draft = template }
                        deleteButton(template)
                    }
                }.padding(16).hippoCard()
            }
            Text("Checklists").font(.title2.bold())
            if instances.isEmpty { Text("No active checklists. Start one from a template.").foregroundStyle(.secondary) }
            ForEach(instances) { list in
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(list.title).font(.headline)
                        Spacer()
                        deleteButton(list)
                    }
                    Text("\(list.items.filter(\.completed).count) of \(list.items.count) complete · Started \(list.createdAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(list.items) { item in
                        Toggle(item.title, isOn: Binding(get: { item.completed }, set: { value in
                            perform { try cloud.setChecklistItem(item.id, completed: value, checklistID: list.id) }
                        }))
                    }
                }.padding(16).hippoCard()
            }
        }
        .hippoCanvasPage("Checklists")
        .toolbar { ToolbarItem(placement: .primaryAction) {
            Button("Add template", systemImage: "plus") { draft = HouseholdChecklist(title: "", items: []) }
        } }
        .task { reload() }
        .onChange(of: cloud.revision) { _, _ in reload() }
        .sheet(item: $draft) { ChecklistTemplateEditor(checklist: $0).frame(minWidth: 340, minHeight: 420) }
        .alert("Checklists", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("OK") { issue = nil }
        } message: { Text(issue ?? "") }
    }
    private func deleteButton(_ list: HouseholdChecklist) -> some View {
        ChecklistDeleteButton(list: list) { perform {
            guard var current = try cloud.checklists().first(where: { $0.id == list.id }) else { return }
            current.deletedAt = Date()
            try cloud.saveChecklist(current)
        } }
    }
    private func perform(_ operation: () throws -> Void) {
        do { try operation(); reload() } catch { issue = error.localizedDescription }
    }
    private func reload() {
        do { lists = try cloud.checklists() } catch { issue = error.localizedDescription }
    }
}

private struct ChecklistDeleteButton: View {
    let list: HouseholdChecklist
    let delete: () -> Void
    @State private var confirming = false
    var body: some View {
        Button("Delete", role: .destructive) { confirming = true }
            .confirmationDialog("Delete \(list.title)?", isPresented: $confirming, titleVisibility: .visible) {
                Button("Delete", role: .destructive, action: delete)
            } message: { Text(list.isTemplate ? "Checklists already started from this template will be kept." : "This checklist and its progress will be removed.") }
    }
}

private struct ChecklistTemplateEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var checklist: HouseholdChecklist
    @State private var itemsText = ""
    @State private var issue: String?
    private var titles: [String] {
        itemsText.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
    var body: some View {
        NavigationStack {
            Form {
                HippoField("Template name", text: $checklist.title, prompt: "e.g. Weekend packing", autofocus: true)
                Section("Items — one per line") {
                    TextEditor(text: $itemsText).frame(minHeight: 180)
                        .accessibilityLabel("Checklist items, one per line")
                }
                Text("Starting a checklist creates a fresh copy. Editing this template leaves existing checklists unchanged.")
                    .font(.caption).foregroundStyle(.secondary)
            }.hippoForm()
            .navigationTitle("Checklist Template")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        var saved = checklist
                        saved.title = saved.title.trimmingCharacters(in: .whitespacesAndNewlines)
                        saved.items = titles.map { ChecklistItem(title: $0) }
                        do { try CloudStore.shared.saveChecklist(saved); dismiss() }
                        catch { issue = error.localizedDescription }
                    }.disabled(checklist.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || titles.isEmpty)
                }
            }
            .onAppear { itemsText = checklist.items.map(\.title).joined(separator: "\n") }
            .alert("Could not save template", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
                Button("OK") { issue = nil }
            } message: { Text(issue ?? "") }
        }
    }
}
