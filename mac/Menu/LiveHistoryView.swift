import AppKit
import SwiftUI

@MainActor struct LiveHistoryView: View {
    @ObservedObject private var history = LiveHistory.shared
    @ObservedObject private var live = LiveSession.shared
    @State private var query = ""
    @State private var selection: UUID?
    @State private var removal: Removal?

    private enum Removal: Identifiable {
        case session(UUID), all
        var id: String {
            switch self {
            case .session(let id): return id.uuidString
            case .all: return "all"
            }
        }
    }

    private var editable: Bool {
        live.phase == .idle && !history.sessions.contains { $0.ended == nil }
    }

    private var matches: [LiveHistory.Record] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return history.sessions }
        return history.sessions.filter { record in
            record.mode.localizedStandardContains(term) ||
            record.outcome.localizedStandardContains(term) ||
            record.started.formatted(date: .abbreviated, time: .shortened).localizedStandardContains(term) ||
            record.events.contains { $0.text.localizedStandardContains(term) || $0.kind.title.localizedStandardContains(term) }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if history.sessions.isEmpty {
                placeholder(history.enabled ? "No sessions yet" : "History is off",
                            description: history.enabled
                                ? "Your next Live session will appear here."
                                : "Turn on Save future sessions to keep transcripts and activity on this Mac.")
            } else {
                records(matches)
            }
        }
        .oceanGlass(26)
        .onChange(of: editable) { _, allowed in
            if !allowed { removal = nil }
        }
        .alert(item: $removal) { item in
            switch item {
            case .session(let id):
                return Alert(title: Text("Delete this session?"),
                             message: Text("The transcript and activity for this session will be permanently removed from this Mac."),
                             primaryButton: .destructive(Text("Delete")) {
                                 if editable { history.delete(id) }
                             }, secondaryButton: .cancel())
            case .all:
                return Alert(title: Text("Clear all history?"),
                             message: Text("This permanently removes every saved session from this Mac, including sessions hidden by your search."),
                             primaryButton: .destructive(Text("Clear all")) {
                                 guard editable else { return }
                                 history.clear()
                                 selection = nil
                                 query = ""
                             }, secondaryButton: .cancel())
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("History").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Toggle("Save future sessions", isOn: Binding(
                    get: { history.enabled },
                    set: { if editable { history.enabled = $0 } }
                ))
                .toggleStyle(.switch).controlSize(.small).disabled(!editable)
            }
            Text(history.enabled
                 ? "Transcripts and activity are stored locally on this Mac."
                 : "Saving is off. Existing sessions stay on this Mac until you delete them.")
                .font(.callout).foregroundStyle(.secondary)
            if !editable {
                Label("End Live to change or delete history.", systemImage: "lock")
                    .font(.callout).foregroundStyle(Color.diveLink)
            }
            if !history.errorMessage.isEmpty {
                Label { Text(verbatim: history.errorMessage).textSelection(.enabled) }
                    icon: { Image(systemName: "exclamationmark.triangle") }
                    .font(.callout).foregroundStyle(.orange)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 16)
    }

    private func records(_ records: [LiveHistory.Record]) -> some View {
        let current = records.first { $0.id == selection } ?? records.first
        return HStack(spacing: 0) {
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search sessions", text: $query)
                        .textFieldStyle(.plain)
                        .onExitCommand { query = "" }
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).accessibilityLabel("Clear search")
                    }
                }
                .padding(8).background(Color.diveSea.opacity(0.1), in: RoundedRectangle(cornerRadius: 9))
                .padding(12)
                List(selection: Binding<UUID?>(get: { current?.id }, set: { selection = $0 })) {
                    ForEach(records) { record in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(record.started, format: .dateTime.month(.abbreviated).day().hour().minute())
                                .font(.caption).foregroundStyle(.secondary)
                            Text(verbatim: record.events.first(where: { $0.kind == .user })?.text ?? record.mode)
                                .font(.headline).lineLimit(2)
                            HStack {
                                Text(verbatim: record.mode).lineLimit(1)
                                Spacer(minLength: 3)
                                if let end = record.ended {
                                    Text(duration(record.started, end)).monospacedDigit()
                                } else {
                                    Text("Live").foregroundStyle(Color.diveLink)
                                }
                            }.font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 7).tag(record.id)
                    }
                }
                .listStyle(.plain).scrollContentBackground(.hidden)
                Divider()
                Button("Clear all history…", role: .destructive) { removal = .all }
                    .disabled(!editable).padding(14)
            }
            .frame(width: 194)
            .background(Color.diveSea.opacity(0.07))
            Divider()
            if let current {
                SessionDetail(record: current, editable: editable,
                              diagnostics: { history.diagnostics(for: current) },
                              delete: { removal = .session(current.id) })
                    .id(current.id)
            } else {
                placeholder("No matching sessions", description: "Try a date, an app name or a phrase from a conversation.")
            }
        }
        .padding(.bottom, 8)
    }

    private func placeholder(_ title: String, description: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "clock.arrow.circlepath").font(.largeTitle).foregroundStyle(Color.diveLink)
            Text(title).font(.title3.bold())
            Text(description).foregroundStyle(.secondary).frame(maxWidth: 290)
        }
        .multilineTextAlignment(.center)
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private func duration(_ start: Date, _ end: Date) -> String {
    let seconds = max(0, Int(end.timeIntervalSince(start)))
    return String(format: "%d:%02d", seconds / 60, seconds % 60)
}

@MainActor private struct SessionDetail: View {
    let record: LiveHistory.Record
    let editable: Bool
    let diagnostics: () -> String
    let delete: () -> Void
    private enum Filter: Hashable { case all, transcript, activity, diagnostics }
    @State private var filter: Filter = .all
    @State private var copyStatus = ""
    @State private var copyRevision = 0

    private var events: [LiveHistory.Entry] {
        record.events.filter { entry in
            let speech = entry.kind == .user || entry.kind == .assistant
            switch filter {
            case .all: return true
            case .transcript: return speech
            case .activity: return !speech && entry.kind != .diagnostic
            case .diagnostics: return entry.kind == .diagnostic
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(verbatim: record.mode).font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(role: .destructive, action: delete) { Image(systemName: "trash") }
                    .buttonStyle(.borderless).disabled(!editable)
                    .help("Delete session").accessibilityLabel("Delete session")
            }
            HStack {
                Text(record.started, format: .dateTime.year().month(.abbreviated).day().hour().minute())
                Spacer()
                if let end = record.ended {
                    Text(duration(record.started, end)).monospacedDigit()
                } else {
                    Text(record.started, style: .timer).monospacedDigit()
                }
            }
            .font(.callout).foregroundStyle(.secondary)
            ViewThatFits(in: .horizontal) {
                filters.pickerStyle(.segmented).controlSize(.small).fixedSize()
                filters.pickerStyle(.menu)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 15) {
                    Text(verbatim: record.outcome)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(record.ended == nil ? Color.diveLink : Color.secondary)
                    if events.isEmpty {
                        Text("No entries in this view.").foregroundStyle(.secondary)
                    }
                    ForEach(events) { entry in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Label(entry.kind.title, systemImage: entry.kind.icon)
                                    .font(.callout.weight(.semibold))
                                    .foregroundStyle(entry.kind.tint)
                                Spacer()
                                Text(entry.time, format: .dateTime.hour().minute().second())
                                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                            Text(verbatim: entry.text)
                                .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                .padding(.vertical, 6)
            }
            .id(filter)
            Divider()
            Button {
                let report = diagnostics()
                guard !report.isEmpty else { return }
                let board = NSPasteboard.general
                board.clearContents()
                copyStatus = board.setString(report, forType: .string) ? "Diagnostics copied" : "Copy failed"
                copyRevision += 1
            } label: {
                Label(copyStatus.isEmpty ? "Copy diagnostics" : copyStatus, systemImage: "doc.on.doc")
            }
            .help("Copy the scrubbed diagnostic report for this session")
            .task(id: copyRevision) {
                guard !copyStatus.isEmpty else { return }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                copyStatus = ""
            }
        }
        .padding(16)
    }

    private var filters: some View {
        Picker("Show events", selection: $filter) {
            Text("All").tag(Filter.all)
            Text("Transcript").tag(Filter.transcript)
            Text("Activity").tag(Filter.activity)
            Text("Diagnostics").tag(Filter.diagnostics)
        }.labelsHidden()
    }
}

private extension LiveHistory.Kind {
    var title: String {
        switch self {
        case .user: return "You"
        case .assistant: return "Scubadive"
        case .app: return "App"
        case .action: return "Action"
        case .approval: return "Approval"
        case .result: return "Result"
        case .error: return "Error"
        case .session: return "Session"
        case .diagnostic: return "Diagnostic"
        }
    }

    var icon: String {
        switch self {
        case .user: return "person"
        case .assistant: return "waveform"
        case .app: return "macwindow"
        case .action: return "cursorarrow"
        case .approval: return "hand.raised"
        case .result: return "checklist"
        case .error: return "exclamationmark.triangle"
        case .session: return "clock"
        case .diagnostic: return "stethoscope"
        }
    }

    var tint: Color {
        switch self {
        case .user: return .diveInk
        case .assistant: return .diveInk.opacity(0.82)
        case .result: return .diveLink
        case .error, .approval: return .orange
        default: return .diveInk
        }
    }
}
