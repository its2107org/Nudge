import SwiftUI

struct HistoryView: View {
    @EnvironmentObject private var store: ReminderStore
    @State private var deleting: LogEntry?
    @State private var notSaved = false

    private func undo(_ entry: LogEntry) {
        if store.undo(entry.id) {
            Task { await AlertScheduler.rescheduleAll() }
        } else if store.unreadable || store.canUndo(entry) {
            notSaved = true
        }
        // Otherwise a newer Done or change came in meanwhile, so there's nothing to undo any more.
    }

    private var shareText: String {
        var lines = ["Nudge history"]
        for entry in store.log {
            var line = "\(entry.doneDate.formatted(date: .abbreviated, time: .shortened)): \(entry.title)"
            if let dose = entry.doseNote { line += ", \(dose)" }
            if let site = entry.site { line += ", \(site)\(entry.siteSuggestedOnly == true ? " (suggested)" : "")" }
            line += " (due \(entry.dueDate.formatted(date: .abbreviated, time: .shortened)))"
            if let skipped = entry.skippedDue { line += "; missed dose \(skipped.formatted(date: .abbreviated, time: .shortened)) skipped" }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }

    var body: some View {
        NavigationStack {
            List {
                if store.log.isEmpty {
                    Text("Nothing yet. Each time you tap Done, it's recorded here with the date and time.")
                        .foregroundStyle(.secondary)
                }
                ForEach(store.log) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(entry.title).font(.headline)
                            Spacer()
                            Text(entry.doneDate.formatted(date: .abbreviated, time: .shortened))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        HStack(spacing: 12) {
                            if let dose = entry.doseNote { Label(dose, systemImage: "cross.vial") }
                            if let site = entry.site {
                                Label(entry.siteSuggestedOnly == true ? "\(site) (suggested)" : site, systemImage: "figure.stand")
                            }
                        }
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        if entry.doneDate.timeIntervalSince(entry.dueDate) > 3600 {
                            Text("Done \(ReminderSchedule.describe(hours: entry.doneDate.timeIntervalSince(entry.dueDate) / 3600)) late")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                        if let skipped = entry.skippedDue {
                            Text("Missed dose (\(skipped.formatted(date: .abbreviated, time: .shortened))) skipped: this one counted as the next")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .swipeActions {
                        Button("Delete", role: .destructive) { deleting = entry }
                        if store.canUndo(entry) {
                            Button("Undo") {
                                undo(entry)
                            }
                            .tint(.blue)
                        }
                    }
                }
            }
            .navigationTitle("History")
            .confirmationDialog("Delete this entry?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible, presenting: deleting) { entry in
                if store.canUndo(entry) {
                    Button("Undo this Done (puts the reminder back)") { undo(entry) }
                }
                Button("Delete from history only", role: .destructive) {
                    if !store.deleteLog(entry.id) { notSaved = true }
                }
            } message: { entry in
                Text(store.canUndo(entry)
                     ? "Undo puts \(entry.title) back as it was before you tapped Done. Deleting only removes the record; the reminder stays moved on."
                     : "This only removes the record. It doesn't change when \(entry.title) is next due.")
            }
            .alert("Not saved", isPresented: $notSaved) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Nudge couldn't do that just now, so nothing has changed. Try again in a moment.")
            }
            .toolbar {
                if !store.log.isEmpty {
                    ShareLink(item: shareText) { Image(systemName: "square.and.arrow.up") }
                        .accessibilityLabel("Share history")
                }
            }
        }
    }
}
