import SwiftUI

struct TaskNoteSection: View {
    @Environment(\.hippoTheme) private var theme
    @Binding var reminder: Reminder
    @State private var previewing = true
    @FocusState private var editing: Bool

    private var markdown: Binding<String> {
        Binding(get: { reminder.taskNote ?? "" }, set: { reminder.taskNote = $0 })
    }

    private var editorHeight: CGFloat {
        #if os(iOS)
        300
        #else
        240
        #endif
    }

    var body: some View {
        Section("Task Note") {
            if reminder.taskNote == nil && reminder.linkedNoteID != nil {
                Text("Your task note is downloading. Reopen this task once it arrives.")
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(previewing ? "Preview" : "Markdown").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button(previewing ? "Edit" : "Preview", systemImage: previewing ? "pencil" : "eye") {
                            previewing.toggle()
                            editing = !previewing
                        }.buttonStyle(.bordered)
                    }
                    if previewing {
                        if markdown.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text("No notes yet. Choose Edit to add a Markdown note.")
                                .foregroundStyle(.secondary)
                        } else {
                            NoteMarkdownPreview(markdown: markdown.wrappedValue)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else {
                        Text("# Heading   ·   ## Subheading   ·   - Bullet").font(.caption).foregroundStyle(.secondary)
                        TextEditor(text: markdown)
                            .font(.system(.body, design: .monospaced))
                            .scrollContentBackground(.hidden)
                            .padding(8)
                            .frame(height: editorHeight)
                            .background(.background, in: RoundedRectangle(cornerRadius: 9))
                            .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(editing ? theme.controlAccent : Color.secondary.opacity(0.4), lineWidth: editing ? 2 : 1) }
                            .focused($editing)
                            .accessibilityLabel("Markdown task note")
                    }
                }
            }
        }
    }
}

struct NotesHome: View {
    @ObservedObject private var cloud = CloudStore.shared
    @State private var notes: [HouseNote] = []
    @State private var editing: HouseNote?
    @State private var search = ""
    @State private var issue: String?
    @State private var reading = false
    @State private var imports: [AppleNoteImportRecord] = []
    @State private var selected: Set<String> = []
    @State private var preview = false
    @State private var resetting = false
    @State private var randomList: HouseNote?
    @State private var deleting: HouseNote?
    var body: some View {
        HippoCanvas {
            HippoPageHeader(title: "Notes", summary: Text("Your household notebook"))
            if notes.isEmpty {
                HippoEmptyState(title: "Keep your notes here", icon: "note.text", message: "Create a note, or import from Apple Notes on your Mac. Updates stay in HouseHippo and sync with your household.").hippoCard()
            }
            HippoGrid {
                ForEach(notes.filter { search.isEmpty || ($0.title + " " + $0.body).localizedCaseInsensitiveContains(search) }) { note in
                    VStack(alignment: .leading, spacing: 8) {
                        Button { editing = note } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(note.displayTitle).font(.headline)
                                NoteMarkdownPreview(markdown: note.markdownText, maximumLines: 4)
                                    .font(.callout).foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(16).hippoCard()
                        }.buttonStyle(.plain)
                        .contextMenu {
                            Button("Delete", systemImage: "trash", role: .destructive) { deleting = note }
                        }
                        if note.randomItems != nil {
                            Button("Random pick", systemImage: "dice") { randomList = note }
                                .buttonStyle(.bordered)
                                .accessibilityLabel("Pick a random item from " + note.displayTitle)
                        }
                    }
                }
            }
            if reading { ProgressView("Reading Apple Notes…") }
        }
        .hippoCanvasPage("Notes")
        .searchable(text: $search)
        .toolbar {
            Button("Clear notebook…", systemImage: "trash") { resetting = true }.disabled(reading)
            Button("New note", systemImage: "plus") { editing = HouseNote(title: "", body: "") }
            #if os(macOS)
            Button("Import Apple Notes", systemImage: "square.and.arrow.down") {
                reading = true
                Task {
                    do {
                        imports = try await Task.detached { try AppleNotesReader.read() }.value
                        for index in imports.indices {
                            let paragraphs = AppleNotesReader.parse(imports[index].html)
                            imports[index].paragraphs = paragraphs
                            imports[index].body = paragraphs.map(\.text).joined(separator: "\n")
                        }
                        selected = []
                        preview = true
                    } catch { issue = error.localizedDescription }
                    reading = false
                }
            }.disabled(reading)
            #endif
        }
        .task { reload() }
        .onChange(of: cloud.revision) { _, _ in reload() }
        .confirmationDialog("Delete this note from HouseHippo?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                guard let note = deleting else { return }
                do { try cloud.deleteNote(id: note.id); reload() } catch { issue = error.localizedDescription }
                deleting = nil
            }
        } message: {
            Text(deleting?.displayTitle ?? "")
        }
        .confirmationDialog("Clear the HouseHippo notebook?", isPresented: $resetting, titleVisibility: .visible) {
            Button("Clear notebook & allow fresh import", role: .destructive) {
                do { try cloud.resetNotebook(); imports = []; selected = [] } catch { issue = error.localizedDescription }
            }
        } message: {
            Text("This removes every notebook note, including old imports and HouseHippo edits, for the whole household. Task notes and Apple Notes are kept. You can then choose notes to import again.")
        }
        .sheet(item: $editing) { NoteEditor(note: $0) }
        .sheet(item: $randomList) { RandomNotePickSheet(title: $0.displayTitle, items: $0.randomItems ?? []) }
        .sheet(isPresented: $preview) {
            NavigationStack {
                VStack(alignment: .leading) {
                    Text("Choose notes to copy into the shared household. Apple Notes stays unchanged. Reimporting skips existing copies, including deleted notes. Attachments are not copied; locked or unreadable notes are skipped.").padding()
                    List(imports) { record in
                        Toggle(isOn: Binding(get: { selected.contains(record.id) }, set: { if $0 { selected.insert(record.id) } else { selected.remove(record.id) } })) {
                            VStack(alignment: .leading) {
                                Text(record.title)
                                Text(record.folder + (record.locked ? " · Locked" : record.readError == nil ? "" : " · Unavailable") + (record.attachments > 0 ? " · Attachments omitted" : "")).font(.caption).foregroundStyle(.secondary)
                                if let error = record.readError {
                                    Text(error).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                                }
                            }
                        }.disabled(!record.canImport)
                    }
                }.navigationTitle("Import Apple Notes")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { preview = false } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Import selected") {
                            do {
                                let result = try cloud.importAppleNotes(imports.filter { selected.contains($0.id) })
                                preview = false
                                issue = "Imported \(result.imported) notes. Skipped \(result.alreadyImported) existing copies and \(result.unreadable) unavailable notes."
                            } catch { issue = error.localizedDescription }
                        }.disabled(selected.isEmpty)
                    }
                }
            }.frame(minWidth: 360, minHeight: 450)
        }
        .alert("Notes", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) { Button("OK") { issue = nil } } message: { Text(issue ?? "") }
    }
    private func reload() {
        do { notes = try cloud.notes() } catch { issue = error.localizedDescription }
    }
}

struct NoteEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var note: HouseNote
    @State private var markdown: String
    @State private var previewing = true
    @State private var issue: String?
    @State private var deleting = false
    @State private var picking = false

    init(note: HouseNote) {
        _note = State(initialValue: note)
        _markdown = State(initialValue: note.markdownText)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                HippoField("Title", text: $note.title)
                Picker("View", selection: $previewing) {
                    Text("Edit").tag(false)
                    Text("Preview").tag(true)
                }.pickerStyle(.segmented)
                if HouseNote.randomItems(in: markdown) != nil {
                    Button("Random pick", systemImage: "dice") { picking = true }.buttonStyle(.bordered)
                }
                if previewing {
                    ScrollView { NoteMarkdownPreview(markdown: markdown).textSelection(.enabled).padding(12).frame(maxWidth: .infinity, alignment: .leading) }
                } else {
                    Text("# Heading   ·   ## Subheading   ·   - Bullet").font(.caption).foregroundStyle(.secondary)
                    TextEditor(text: $markdown)
                        .font(.system(.body, design: .monospaced))
                        .padding(8)
                        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.secondary.opacity(0.3)) }
                        .accessibilityLabel("Markdown note")
                }
            }.padding().navigationTitle("Note")
            .hippoKeyboardDismissal()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .primaryAction) { Button("Delete", systemImage: "trash", role: .destructive) { deleting = true } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        note.body = markdown
                        note.paragraphs = nil
                        do { try CloudStore.shared.saveNote(note); dismiss() } catch { issue = error.localizedDescription }
                    }
                }
            }
        }.frame(minWidth: 340, idealWidth: 720, minHeight: 500, idealHeight: 650)
        .sheet(isPresented: $picking) {
            RandomNotePickSheet(title: note.displayTitle, items: HouseNote.randomItems(in: markdown) ?? [])
        }
        .confirmationDialog("Delete this note from HouseHippo?", isPresented: $deleting) {
            Button("Delete", role: .destructive) { do { try CloudStore.shared.deleteNote(id: note.id); dismiss() } catch { issue = error.localizedDescription } }
        }
        .alert("Note", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) { Button("OK") { issue = nil } } message: { Text(issue ?? "") }
    }
}

private struct RandomNotePickSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    @State private var round: NotePickRound

    init(title: String, items: [String]) {
        self.title = title
        _round = State(initialValue: NotePickRound(items: items))
    }

    var body: some View {
        VStack(spacing: 20) {
            Label("Random Pick", systemImage: "dice").font(.headline).foregroundStyle(.tint)
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            ScrollView {
                Text(round.selection ?? "No more options").font(.system(.title, design: .rounded).bold())
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("random-note-selection")
                    .frame(maxWidth: .infinity)
            }
            if round.selection == nil {
                Text("You’ve picked every item in this list.").foregroundStyle(.secondary)
                Button("Start over", systemImage: "arrow.counterclockwise") { round.startOver() }
                    .buttonStyle(.borderedProminent).controlSize(.large)
            } else {
                Button("Pick again", systemImage: "dice") { round.pickAgain() }
                    .frame(maxWidth: .infinity)
                    .buttonStyle(.borderedProminent).controlSize(.large)
            }
            Button("Done") { dismiss() }.buttonStyle(.borderless).keyboardShortcut(.cancelAction)
        }
        .padding(28)
        .frame(minWidth: 320, maxWidth: 420)
        .presentationDetents([.medium])
    }
}

private struct NoteMarkdownPreview: View {
    let markdown: String
    var maximumLines: Int? = nil
    private var lines: [String] { markdown.components(separatedBy: "\n") }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(lines.prefix(maximumLines ?? lines.count).enumerated()), id: \.offset) { _, line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                let hashes = trimmed.prefix(while: { $0 == "#" }).count
                if (1...6).contains(hashes), trimmed.dropFirst(hashes).hasPrefix(" ") {
                    Text(String(trimmed.dropFirst(hashes + 1)))
                        .font(hashes == 1 ? .title.bold() : hashes == 2 ? .title2.bold() : .headline)
                        .padding(.top, 8)
                } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•")
                        inline(String(trimmed.dropFirst(2)))
                    }.padding(.leading, CGFloat(line.prefix(while: { $0 == " " || $0 == "\t" }).reduce(0) { $0 + ($1 == "\t" ? 2 : 1) }) * 8)
                } else if line.isEmpty {
                    Text(" ")
                } else {
                    inline(line)
                }
            }
            if let maximumLines, lines.count > maximumLines {
                Text("…").accessibilityLabel("Open note to read more")
            }
        }.lineLimit(maximumLines == nil ? nil : 1)
    }
    private func inline(_ text: String) -> Text {
        Text((try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text))
    }
}

#if os(macOS)
import AppKit

private enum AppleNotesReader {
    static func read() throws -> [AppleNoteImportRecord] {
        let source = """
        tell application "Notes"
            set output to {}
            repeat with n in every note
                set noteID to "unreadable-" & (count of output)
                set noteTitle to "Unavailable note"
                set folderName to ""
                set attachmentCount to 0
                try
                    set noteID to get id of n
                    set noteTitle to get name of n
                    -- Resolve the folder object before asking for its name. Chained
                    -- specifiers fail for Notes' note-list references with error -1728.
                    try
                        set noteFolder to get container of n
                        set folderName to get name of noteFolder
                    end try
                    try
                        set attachmentCount to count of attachments of n
                    end try
                    if password protected of n then
                        set end of output to {noteID, noteTitle, "", folderName, attachmentCount, true, ""}
                    else
                        set noteHTML to get body of n
                        set end of output to {noteID, noteTitle, noteHTML, folderName, attachmentCount, false, ""}
                    end if
                on error errorMessage number errorNumber
                    set end of output to {noteID, noteTitle, "", folderName, attachmentCount, false, errorMessage & " (" & errorNumber & ")"}
                end try
            end repeat
            return output
        end tell
        """
        var error: NSDictionary?
        guard let script = NSAppleScript(source: source) else { throw failure("Could not prepare Apple Notes import.") }
        let result = script.executeAndReturnError(&error)
        if let error { throw failure(error[NSAppleScript.errorMessage] as? String ?? "Allow HouseHippo access to Notes in System Settings → Privacy & Security → Automation.") }
        return (1...max(1, result.numberOfItems)).compactMap { index in
            guard let row = result.atIndex(index), row.numberOfItems == 7 else { return nil }
            let html = row.atIndex(3)?.stringValue ?? ""
            return AppleNoteImportRecord(id: row.atIndex(1)?.stringValue ?? "", title: row.atIndex(2)?.stringValue ?? "", body: "", html: html, folder: row.atIndex(4)?.stringValue ?? "", attachments: Int(row.atIndex(5)?.int32Value ?? 0), locked: row.atIndex(6)?.booleanValue ?? false, readError: (row.atIndex(7)?.stringValue ?? "").isEmpty ? nil : row.atIndex(7)?.stringValue)
        }
    }
    static func failure(_ message: String) -> NSError { NSError(domain: "HouseHippo.Notes", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    private final class EntityReader: NSObject, XMLParserDelegate {
        var text = ""
        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
    }
    private static func decodeEntities(_ text: String) -> String {
        let reader = EntityReader()
        let parser = XMLParser(data: Data(("<text>" + text.replacingOccurrences(of: "&nbsp;", with: "&#160;") + "</text>").utf8))
        parser.delegate = reader
        return parser.parse() ? reader.text : text
    }
    static func parse(_ html: String) -> [NoteParagraph] {
        // Notes exports block HTML. Walk tags in order so nested lists retain their indentation.
        let regex = try! NSRegularExpression(pattern: "<[^>]+>|[^<]+")
        let ns = html as NSString
        var result: [NoteParagraph] = []
        var text = "", style = "body", depth = 0
        func flush() {
            guard !text.isEmpty else { return }
            let decoded = decodeEntities(text)
            result.append(NoteParagraph(text: decoded, style: style, depth: max(0, depth - 1)))
            text = ""
        }
        for match in regex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let token = ns.substring(with: match.range)
            let tag = token.lowercased()
            if !token.hasPrefix("<") { text += token; continue }
            if tag.hasPrefix("<ul") || tag.hasPrefix("<ol") { flush(); depth += 1 }
            else if tag.hasPrefix("</ul") || tag.hasPrefix("</ol") { flush(); depth = max(0, depth - 1) }
            else if tag.range(of: "^<(div|p|li|h[1-6])(?:\\s|>)", options: .regularExpression) != nil {
                flush()
                style = tag.hasPrefix("<li") ? "bullet" : tag.hasPrefix("<h1") ? "h1" : tag.hasPrefix("<h") ? "h2" : "body"
            } else if tag.range(of: "^</(div|p|li|h[1-6])>", options: .regularExpression) != nil || tag.hasPrefix("<br") { flush() }
        }
        flush()
        return result
    }
}
#endif

struct QuickCaptureCard: View {
    @State private var text = ""
    @State private var saved = false
    @State private var issue: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Quick capture", systemImage: "tray.and.arrow.down").font(.headline)
            HippoField("What's on your mind?", text: $text, prompt: "A task, idea, grocery item…", multiline: true)
            HStack {
                Button("Save to inbox", systemImage: "plus") {
                    let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !value.isEmpty else { return }
                    do { try CloudStore.shared.saveInboxCapture(InboxCapture(text: value)); text = ""; saved = true }
                    catch { issue = error.localizedDescription }
                }.buttonStyle(.borderedProminent)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if saved { Label("Saved to inbox", systemImage: "checkmark.circle").font(.caption).foregroundStyle(.secondary) }
            }
        }.padding(16).hippoCard()
        .onChange(of: text) { _, value in if !value.isEmpty { saved = false } }
        .alert("Could not capture item", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("OK") { issue = nil }
        } message: { Text(issue ?? "") }
    }
}

struct InboxView: View {
    @ObservedObject private var cloud = CloudStore.shared
    @State private var captures: [InboxCapture] = []
    @State private var editing: InboxCapture?
    @State private var deleting: InboxCapture?
    @State private var search = ""
    @State private var issue: String?
    private var visible: [InboxCapture] { captures.filter { search.isEmpty || $0.text.localizedCaseInsensitiveContains(search) } }
    var body: some View {
        HippoCanvas {
            HippoPageHeader(title: "Inbox", summary: Text("\(captures.count) to sort · shared household inbox")) { EmptyView() }
            QuickCaptureCard()
            if captures.isEmpty { HippoEmptyState(title: "Nothing to sort", icon: "tray", message: "Capture a thought now and decide where it belongs later.") }
            else if visible.isEmpty { Text("No matching captures.").foregroundStyle(.secondary) }
            ForEach(visible) { capture in
                VStack(alignment: .leading, spacing: 10) {
                    Text(capture.text).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                    Text(capture.createdAt.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button("Sort or edit", systemImage: "arrow.right.circle") { editing = capture }
                        Spacer()
                        Button("Delete", role: .destructive) { deleting = capture }
                    }
                }.padding(16).hippoCard()
            }
        }.hippoCanvasPage("Inbox")
        .searchable(text: $search, prompt: "Search captures")
        .task { reload() }
        .onChange(of: cloud.revision) { _, _ in reload() }
        .sheet(item: $editing) { InboxCaptureEditor(capture: $0).frame(minWidth: 340, minHeight: 450) }
        .confirmationDialog("Delete this capture?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                guard var current = captures.first(where: { $0.id == deleting?.id }) else { return }
                current.deletedAt = Date()
                do { try cloud.saveInboxCapture(current); reload() } catch { issue = error.localizedDescription }
                deleting = nil
            }
        }
        .alert("Inbox", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("OK") { issue = nil }
        } message: { Text(issue ?? "") }
    }
    private func reload() {
        do { captures = try cloud.inboxCaptures() } catch { issue = error.localizedDescription }
    }
}

struct InboxCaptureEditor: View {
    @Environment(\.dismiss) private var dismiss
    let capture: InboxCapture
    @State private var text: String
    @State private var destination = InboxCapture.Destination.task
    @State private var owner = Reminder.devicePerson
    @State private var issue: String?
    init(capture: InboxCapture) {
        self.capture = capture
        _text = State(initialValue: capture.text)
    }
    var body: some View {
        NavigationStack {
            Form {
                HippoTextArea(label: "Capture", text: $text, height: 180)
                Picker("Move to", selection: $destination) {
                    ForEach(InboxCapture.Destination.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                if destination == .task {
                    Picker("For", selection: $owner) {
                        ForEach(Reminder.Owner.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }
                    Text("Creates a flexible task without a due date. The first line is its title; longer text is kept in task notes.").font(.caption).foregroundStyle(.secondary)
                }
                if destination == .grocery { Text("Creates one grocery item containing this text. Categories are suggested automatically.").font(.caption).foregroundStyle(.secondary) }
                if destination == .waiting { Text("Uses the first line as the record title and keeps longer text as its first update.").font(.caption).foregroundStyle(.secondary) }
                Button("Move to \(destination.rawValue)") {
                    do {
                        try CloudStore.shared.convertInboxCapture(capture, text: text, to: destination, owner: owner)
                        dismiss()
                    } catch { issue = error.localizedDescription }
                }.disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }.hippoForm().navigationTitle("Sort Capture")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save in inbox") {
                        var updated = capture
                        updated.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        do { try CloudStore.shared.saveInboxCapture(updated); dismiss() }
                        catch { issue = error.localizedDescription }
                    }.disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .alert("Could not save capture", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
                Button("OK") { issue = nil }
            } message: { Text(issue ?? "") }
        }
    }
}
