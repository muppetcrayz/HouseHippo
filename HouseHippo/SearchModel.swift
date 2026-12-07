import Foundation

/// Household-wide search over every kind of record HouseHippo stores.
/// Building and matching are pure, so the rules can be tested without a store.
enum HouseholdSearch {
    enum Kind: String, CaseIterable, Identifiable {
        case task, notification, note, waiting, checklist, inbox, grocery, meal, lastTime, borrowing, money, debt, bill, recurringBill, inventory
        var id: String { rawValue }
        var title: String {
            switch self {
            case .task: return "Tasks"
            case .notification: return "Notifications"
            case .note: return "Notes"
            case .waiting: return "Waiting For"
            case .checklist: return "Checklists"
            case .inbox: return "Inbox"
            case .grocery: return "Groceries"
            case .meal: return "Dinners"
            case .lastTime: return "Last Time"
            case .borrowing: return "Borrowing & Lending"
            case .money: return "Money owed"
            case .debt: return "Debts"
            case .bill: return "One-off bills"
            case .recurringBill: return "Recurring bills"
            case .inventory: return "Inventory"
            }
        }
        var icon: String {
            switch self {
            case .task: return "checklist"
            case .notification: return "bell"
            case .note: return "note.text"
            case .waiting: return "clock"
            case .checklist: return "list.bullet.clipboard"
            case .inbox: return "tray"
            case .grocery: return "cart"
            case .meal: return "fork.knife"
            case .lastTime: return "calendar.badge.clock"
            case .borrowing: return "arrow.left.arrow.right"
            case .money: return "dollarsign.circle"
            case .debt: return "creditcard"
            case .bill: return "doc.text"
            case .recurringBill: return "repeat"
            case .inventory: return "archivebox"
            }
        }
    }

    /// Where a result opens.
    enum Target: Hashable {
        case task(UUID), note(UUID), waiting(UUID), inbox(UUID), grocery(UUID), inventory(UUID), meal(Date)
        case checklists, lastTime, borrowing, finances, budget
    }

    struct Item: Identifiable {
        let id: String
        let kind: Kind
        let title: String
        /// Context shown under the title, such as the person, list or collection. Also searched.
        let subtitle: String
        /// Longer searchable text: note bodies, Waiting For updates, inventory fields.
        let details: [String]
        let target: Target
        /// Set for finished records (Done, Resolved, Paid…). They stay searchable but rank lower.
        let status: String?
        fileprivate let foldedTitle: String
        fileprivate let foldedContext: [String]

        init(id: String, kind: Kind, title: String, subtitle: String = "", details: [String] = [], target: Target, status: String? = nil) {
            self.id = id
            self.kind = kind
            self.title = title
            self.subtitle = subtitle
            self.details = details.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            self.target = target
            self.status = status
            foldedTitle = HouseholdSearch.fold(title)
            foldedContext = ([subtitle] + self.details).map(HouseholdSearch.fold)
        }
    }

    struct Result: Identifiable {
        let item: Item
        let score: Int
        /// The line of detail text that matched, when the title alone did not.
        let snippet: String?
        var id: String { item.id }
    }

    /// Everything the search reads, gathered from the household store.
    struct Source {
        var tasks: [Reminder] = []
        var notes: [HouseNote] = []
        var waitingRecords: [WaitingRecord] = []
        var waitingUpdates: [WaitingUpdate] = []
        var checklists: [HouseholdChecklist] = []
        var inbox: [InboxCapture] = []
        var groceries: [GroceryItem] = []
        var dinners: [(date: Date, text: String)] = []
        var lastTime: [LastTimeEntry] = []
        var borrowed: [BorrowedItem] = []
        var money: [MoneyEntry] = []
        var debts: [Debt] = []
        var bills: [PaymentDue] = []
        var recurringBills: [RecurringBill] = []
        var inventoryCollections: [InventoryCollection] = []
        var inventoryRecords: [InventoryRecord] = []
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    static func tokens(in query: String) -> [String] {
        fold(query).split(whereSeparator: \.isWhitespace).map(String.init)
    }

    // MARK: - Building

    static func items(from source: Source, now: Date = Date(), calendar: Calendar = .current) -> [Item] {
        var items: [Item] = []
        let shortDate = Date.FormatStyle.dateTime.weekday(.abbreviated).month(.abbreviated).day().year()

        for task in source.tasks where task.deletedAt == nil {
            let kind: Kind = task.isNotification ? .notification : .task
            var context = [task.owner.displayName]
            if !task.isNotification, !task.list.isEmpty { context.append(task.list) }
            if !task.isUnscheduled { context.append(task.date.formatted(shortDate)) }
            items.append(Item(id: "task." + task.id.uuidString, kind: kind, title: task.title,
                              subtitle: context.joined(separator: " · "),
                              details: [task.taskNote ?? "", task.message],
                              target: .task(task.id), status: task.completed ? "Done" : nil))
        }

        for note in source.notes where note.deletedAt == nil && note.archived != true {
            items.append(Item(id: "note." + note.id.uuidString, kind: .note, title: note.displayTitle,
                              subtitle: "Note", details: [note.markdownText], target: .note(note.id)))
        }

        let updatesByRecord = Dictionary(grouping: source.waitingUpdates.filter { $0.deletedAt == nil }, by: \.recordID)
        for record in source.waitingRecords where record.deletedAt == nil {
            let updates = (updatesByRecord[record.id] ?? []).sorted { $0.date > $1.date }
            var context = updates.isEmpty ? "No updates" : (updates.count == 1 ? "1 update" : "\(updates.count) updates")
            if record.resolvedAt == nil, let followUp = record.followUpDate { context += " · Follow up " + followUp.formatted(shortDate) }
            items.append(Item(id: "waiting." + record.id.uuidString, kind: .waiting, title: record.title,
                              subtitle: context, details: updates.map(\.text),
                              target: .waiting(record.id), status: record.resolvedAt == nil ? nil : "Resolved"))
        }

        for checklist in source.checklists where checklist.deletedAt == nil {
            let done = checklist.items.filter(\.completed).count
            let context = checklist.isTemplate
                ? "Template · " + (checklist.items.count == 1 ? "1 item" : "\(checklist.items.count) items")
                : "\(done) of \(checklist.items.count) checked"
            items.append(Item(id: "checklist." + checklist.id.uuidString, kind: .checklist, title: checklist.title,
                              subtitle: context, details: checklist.items.map(\.title),
                              target: .checklists, status: !checklist.isTemplate && checklist.isComplete ? "Done" : nil))
        }

        for capture in source.inbox where capture.isPending {
            items.append(Item(id: "inbox." + capture.id.uuidString, kind: .inbox, title: capture.title,
                              subtitle: "Captured " + capture.createdAt.formatted(shortDate),
                              details: [capture.text], target: .inbox(capture.id)))
        }

        for grocery in source.groceries where grocery.deletedAt == nil {
            items.append(Item(id: "grocery." + grocery.id.uuidString, kind: .grocery, title: grocery.name,
                              subtitle: grocery.category.rawValue, target: .grocery(grocery.id),
                              status: grocery.checked ? "Checked off" : nil))
        }

        let today = calendar.startOfDay(for: now)
        for dinner in source.dinners {
            let text = dinner.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let day = calendar.startOfDay(for: dinner.date)
            let title = text.components(separatedBy: .newlines).first ?? text
            let parts = calendar.dateComponents([.year, .month, .day], from: day)
            let dayID = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
            items.append(Item(id: "meal." + dayID, kind: .meal, title: title,
                              subtitle: dinner.date.formatted(shortDate), details: [text],
                              target: .meal(day), status: day < today ? "Past" : nil))
        }

        for entry in source.lastTime where entry.deletedAt == nil {
            items.append(Item(id: "lasttime." + entry.id.uuidString, kind: .lastTime, title: entry.title,
                              subtitle: entry.assignedTo.displayName + " · " + entry.elapsed(since: now),
                              target: .lastTime))
        }

        for item in source.borrowed where item.deletedAt == nil {
            items.append(Item(id: "borrowing." + item.id.uuidString, kind: .borrowing, title: item.item,
                              subtitle: item.person + " · " + item.direction.label,
                              target: .borrowing, status: item.returnedAt == nil ? nil : "Returned"))
        }

        for entry in source.money where entry.deletedAt == nil {
            items.append(Item(id: "money." + entry.id.uuidString, kind: .money, title: entry.title,
                              subtitle: [entry.person, MoneyEntry.money(entry.cents, signed: true), entry.date.formatted(shortDate)].joined(separator: " · "),
                              target: .finances))
        }

        for debt in source.debts {
            items.append(Item(id: "debt." + debt.id.uuidString, kind: .debt, title: debt.title,
                              subtitle: debt.isPaidOff ? "Paid off" : "Balance " + MoneyEntry.money(debt.balance),
                              details: debt.history.map(\.note), target: .finances,
                              status: debt.isPaidOff ? "Paid off" : nil))
        }

        for bill in source.bills where bill.deletedAt == nil {
            items.append(Item(id: "bill." + bill.id.uuidString, kind: .bill, title: bill.title,
                              subtitle: MoneyEntry.money(bill.cents) + " · Due " + bill.date.formatted(shortDate),
                              details: [bill.notes], target: .finances, status: bill.paidAt == nil ? nil : "Paid"))
        }

        for bill in source.recurringBills where bill.deletedAt == nil {
            let cadence = bill.yearly
                ? (bill.interval == 1 ? "Yearly" : "Every \(bill.interval) years")
                : (bill.interval == 1 ? "Monthly" : "Every \(bill.interval) months")
            items.append(Item(id: "recurring." + bill.id.uuidString, kind: .recurringBill, title: bill.title,
                              subtitle: MoneyEntry.money(bill.cents) + " · " + cadence,
                              details: [bill.notes], target: .budget,
                              status: bill.isActiveInBudgetYear ? nil : "Inactive"))
        }

        let collections = Dictionary(uniqueKeysWithValues: source.inventoryCollections.filter { $0.deletedAt == nil }.map { ($0.id, $0) })
        for collection in collections.values {
            items.append(Item(id: "inventory.collection." + collection.id.uuidString, kind: .inventory, title: collection.name,
                              subtitle: "Collection · " + collection.fields.joined(separator: ", "),
                              target: .inventory(collection.id)))
        }
        for record in source.inventoryRecords where record.deletedAt == nil {
            guard let collection = collections[record.collectionID] else { continue }
            let labeled = zip(collection.fields, record.values).compactMap { field, value -> String? in
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : field + ": " + trimmed
            }
            items.append(Item(id: "inventory.record." + record.id.uuidString, kind: .inventory,
                              title: collection.title(for: record) ?? record.displayTitle,
                              subtitle: collection.name, details: labeled, target: .inventory(collection.id)))
        }
        return items
    }

    // MARK: - Matching

    /// Every word of the query must appear somewhere in a record. Title matches rank first,
    /// whole-title and word-start matches above partial ones, and finished records below active ones.
    static func search(_ query: String, in items: [Item]) -> [Result] {
        let words = tokens(in: query)
        guard !words.isEmpty else { return [] }
        let results: [Result] = items.compactMap { item in
            var titleWords = 0, wordStarts = 0
            var missingFromTitle: [String] = []
            for word in words {
                if let range = item.foldedTitle.range(of: word) {
                    titleWords += 1
                    if isWordStart(range.lowerBound, in: item.foldedTitle) { wordStarts += 1 }
                } else if item.foldedContext.contains(where: { $0.contains(word) }) {
                    missingFromTitle.append(word)
                } else {
                    return nil
                }
            }
            let phrase = words.joined(separator: " ")
            var score: Int
            if item.foldedTitle.trimmingCharacters(in: .whitespacesAndNewlines) == phrase { score = 100 }
            else if item.foldedTitle.hasPrefix(phrase) { score = 85 }
            else if missingFromTitle.isEmpty { score = 60 + (wordStarts == words.count ? 10 : 0) }
            else { score = 20 + titleWords * 10 + wordStarts * 2 }
            if item.status != nil { score -= 40 }
            let snippet = missingFromTitle.first.flatMap { snippetLine(for: $0, in: item.details) }
            return Result(item: item, score: score, snippet: snippet)
        }
        return results.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            let order = $0.item.title.localizedStandardCompare($1.item.title)
            return order == .orderedSame ? $0.item.id < $1.item.id : order == .orderedAscending
        }
    }

    /// Groups ranked results by kind; sections follow their best result.
    static func sections(_ results: [Result]) -> [(kind: Kind, results: [Result])] {
        var order: [Kind] = []
        var grouped: [Kind: [Result]] = [:]
        for result in results {
            if grouped[result.item.kind] == nil { order.append(result.item.kind) }
            grouped[result.item.kind, default: []].append(result)
        }
        return order.map { ($0, grouped[$0]!) }
    }

    private static func isWordStart(_ index: String.Index, in text: String) -> Bool {
        guard index > text.startIndex else { return true }
        let previous = text[text.index(before: index)]
        return !previous.isLetter && !previous.isNumber
    }

    /// The first detail line containing `word`, shortened around the match.
    static func snippetLine(for word: String, in details: [String], limit: Int = 120) -> String? {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        for detail in details {
            for rawLine in detail.components(separatedBy: .newlines) {
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                guard let match = line.range(of: word, options: options) else { continue }
                guard line.count > limit else { return line }
                let lead = min(40, line.distance(from: line.startIndex, to: match.lowerBound))
                let start = line.index(match.lowerBound, offsetBy: -lead)
                let end = line.index(start, offsetBy: limit, limitedBy: line.endIndex) ?? line.endIndex
                return (start > line.startIndex ? "…" : "") + line[start..<end].trimmingCharacters(in: .whitespaces) + (end < line.endIndex ? "…" : "")
            }
        }
        return nil
    }
}
