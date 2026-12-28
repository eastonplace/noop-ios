#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers
import NOOPPipeline
import NOOPStorage
import NOOPLogic

private struct DataList<Rows: View>: View {
    @ViewBuilder var rows: Rows

    var body: some View {
        List {
            rows.listRowBackground(Color.black)
                .listRowSeparatorTint(.white.opacity(0.145))
                .listSectionSeparator(.hidden)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.black.ignoresSafeArea())
        .toolbarBackground(.black, for: .navigationBar)
        .navigationBarTitleDisplayMode(.inline)
        .environment(\.defaultMinListRowHeight, 49)
        .toggleStyle(SwitchToggleStyle(tint: Color(white: 0.55)))
        .tint(.white)
    }
}

private extension View {
    func dataNote(_ color: Color = Color(white: 0.71)) -> some View {
        font(.footnote).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
    }
}

private struct ImportButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.body.weight(.medium))
            .padding(.horizontal, 16).padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 52)
            .foregroundStyle(.black)
            .background(.white, in: Capsule())
            .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.7 : 1)
    }
}

@MainActor
public struct DataManagementView: View {
    let session: SourceSession
    let isTraining: @MainActor () -> Bool
    let canReturnToOriginal: @MainActor () -> Bool
    let onChange: @MainActor () -> Void
    @State private var action = FileAction.read
    @State private var picking = false
    @State private var preview: ImportPreview?
    @State private var selected = Set<ImportCategory>()
    @State private var choices = [LibraryChoice]()
    @State private var imports = [ImportBatch]()
    @State private var archives = [Source]()
    @State private var backup: FolderBackup?
    @State private var exportID: String?
    @State private var confirmation: Confirmation?
    @State private var message: String?
    @State private var failure: String?
    @State private var operation: Task<Void, Never>?
    @State private var start = Calendar.current.date(byAdding: .month, value: -1, to: Date()) ?? Date()
    @State private var end = Date()

    public init(session: SourceSession, isTraining: @escaping @MainActor () -> Bool = { false },
                canReturnToOriginal: @escaping @MainActor () -> Bool = { false },
                onChange: @escaping @MainActor () -> Void = {}) {
        self.session = session
        self.isTraining = isTraining
        self.canReturnToOriginal = canReturnToOriginal
        self.onChange = onChange
    }

    private enum FileAction {
        case read, export, backup, restore, daily, legacy
        var types: [UTType] {
            if self == .legacy { return [.data] }
            if self != .read { return [.folder] }
            return [.commaSeparatedText, .zip, .xml, .json] + ["fit","tcx","gpx"].compactMap { UTType(filenameExtension: $0) }
        }
    }

    private enum Confirmation: Identifiable {
        case restore(URL), select(String), daily(URL), undo(ImportBatch), legacy(URL)
        var id: String { "library" }
    }

    public var body: some View {
        DataList {
            if operation != nil {
                Section {
                    HStack {
                        ProgressView().controlSize(.small).accessibilityHidden(true)
                        Text("Working…")
                        Spacer()
                        Button("Cancel") { operation?.cancel() }
                    }
                }
            }
            if let message { Section { Text(message).font(.subheadline) } }
            Group {
                if session.store.isIsolated {
                    Section {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Separate library").font(.body.weight(.medium)).accessibilityAddTraits(.isHeader)
                            Text("Only new records are available. Previous history and its pending cleanup stay separate. Apple Health, file imports and restore are unavailable here.")
                                .dataNote()
                        }
                    }
                } else {
                    Section {
                        Button("Choose a file") { pick(.read) }
                        if let preview { previewSection(preview) }
                    } header: { Text("Import to \(session.source.displayName)").font(.subheadline.weight(.medium)).textCase(nil) } footer: {
                        Text("Choose WHOOP ZIP or CSV, Hevy CSV, Liftosaur JSON, GPX, FIT, TCX or Apple Health export.xml. Only missing records are added.")
                            .dataNote()
                    }
                }
                if !imports.isEmpty { importHistory }
                if !archives.isEmpty { archivedProfiles }
                Section {
                    if !archives.isEmpty {
                        NOOPChoice("Profile", selection: $exportID, options: [nil] + archives.map { Optional($0.id) }) { id in
                            guard let id else { return session.source.displayName }
                            guard let profile = archives.first(where: { $0.id == id }) else { return "Unavailable" }
                            return profile.displayName + " · Archived"
                        }
                    }
                    DatePicker("From", selection: $start, in: ...end, displayedComponents: .date)
                    DatePicker("Through", selection: $end, in: start...max(start, Date()), displayedComponents: .date)
                    Button("Save CSVs to Files") { pick(.export) }
                } header: { Text("Export WHOOP history").font(.subheadline.weight(.medium)).textCase(nil) } footer: {
                    Text("Export up to 366 days of scores, sleep, workouts, Journal and import sources. Journal entries use wake dates and describe the day before. Raw sensors and routes require a full backup.")
                        .dataNote()
                }
                dailyBackups
                Section {
                    Button("Save a full backup") { pick(.backup) }
                    if !session.store.isIsolated {
                        Button("Restore a backup folder") { pick(.restore) }
                        Button("Restore 2.0.4 file (.noopbak)") { pick(.legacy) }
                    }
                } header: { Text("All sources").font(.subheadline.weight(.medium)).textCase(nil) } footer: {
                    Text("A backup includes every source in this library and can take several GB. Backups and CSVs are unencrypted. Use a private folder.")
                        .dataNote(.white)
                }
                if choices.count > 1 {
                    Section {
                        ForEach(choices) { choice in
                            Button {
                                if !choice.next { confirmation = .select(choice.id) }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(choice.restoredAt?.formatted(date: .abbreviated, time: .standard) ?? "Original library")
                                        if choice.open { Text("Open now").dataNote() }
                                    }
                                    Spacer()
                                    if choice.next { Image(systemName: "checkmark").accessibilityLabel("Selected") }
                                }
                            }
                        }
                    } header: { Text("Library on next launch").font(.subheadline.weight(.medium)).textCase(nil) } footer: {
                        Text(recoverable ? "Train couldn’t open this copy. Select Original library to return to it offline on the next launch."
                             : "Each library keeps its own history. Switching preserves the current copy.")
                            .dataNote(.white)
                    }
                }
            }
            .disabled(operation != nil)
        }
        .navigationTitle("Your data")
        .task(id: session.token) {
            imports = []
            archives = []
            choices = []
            backup = nil
            if preview?.source != session.token { preview = nil }
            exportID = nil
            await reload()
        }
        .onDisappear { operation?.cancel() }
        .fileImporter(isPresented: $picking, allowedContentTypes: action.types) { result in
            switch result {
            case .success(let file): handle(file)
            case .failure(let issue): if (issue as? CocoaError)?.code != .userCancelled { failure = "Couldn’t open the file." }
            }
        }
        .alert(item: $confirmation, content: prompt)
        .alert("Couldn’t finish", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(failure ?? "") }
    }

    private func reload() async {
        do {
            choices = try await session.store.libraries()
            imports = try await session.store.reversibleImports(source: session.id)
            archives = try await session.store.sources().filter {
                $0.archived && $0.brand.uppercased() == "WHOOP" && ["liveBLE","historyBLE"].contains($0.kind)
            }
            backup = try await session.store.folderBackup()
        } catch { failure = "Unlock this iPhone and reopen Your data to check your libraries and backup settings." }
    }

    private var importHistory: some View {
        Section {
            DisclosureGroup("Imported files") {
                ForEach(imports) { batch in
                    Button { confirmation = .undo(batch) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(batch.receipt.origin) · \(batch.receipt.inserted) records")
                            Text("\(batch.receipt.date, format: Date.FormatStyle(date: .abbreviated, time: .shortened)) · Undo…")
                                .dataNote()
                        }
                    }
                }
            }
        } footer: { Text("Undo keeps edits and original records. It only changes this library.").dataNote() }
    }

    private var archivedProfiles: some View {
        Section {
            ForEach(archives) { profile in
                NavigationLink(profile.displayName) {
                    ArchivedProfile(store: session.store, profile: profile).plainBackButton()
                }
            }
        } header: { Text("Archived profiles").font(.subheadline.weight(.medium)).textCase(nil) } footer: {
            Text("Read-only history. Select a profile under Export WHOOP history to save its CSVs without reconnecting.")
                .dataNote()
        }
    }

    private var dailyBackups: some View {
        Section {
            if let backup {
                LabeledContent("Folder", value: backup.name)
                if let date = backup.lastSaved {
                    LabeledContent("Last saved") { Text(date, format: Date.FormatStyle(date: .abbreviated, time: .shortened)) }
                }
                if backup.saving { ProgressView("Saving backup…") }
                else if backup.failed {
                    Text("Backup incomplete. Check folder access and available space, then choose the folder again.")
                        .dataNote(.orange)
                } else if backup.lastSaved == nil { Text("Waiting for maintenance after reconnecting.").dataNote() }
                Button("Change folder") { pick(.daily) }
                Button("Turn off daily backups") {
                    run {
                        try await session.store.setBackupFolder(nil, for: session.token)
                        await reload()
                        message = "Daily backups off. Saved copies are unchanged."
                    }
                }
            } else { Button("Choose a local folder…") { pick(.daily) } }
        } header: { Text("Daily backups").font(.subheadline.weight(.medium)).textCase(nil) } footer: {
            Text("Optional. Saves all sources when data changes, up to once a day while NOOP can run. Each copy can take several GB. Choose a private folder in On My iPhone. Manage older copies in Files.")
                .dataNote()
        }
    }

    private func prompt(_ action: Confirmation) -> Alert {
        switch action {
        case .legacy:
            return Alert(title: Text("Restore NOOP 2.0.4 history?"),
                         message: Text("On restart, open this .noopbak in a separate library. Your current library stays intact. Settings and permissions stay behind. Reconnect manually. Large files can need 9 GB of free space."),
                         primaryButton: .default(Text("Restore on restart")) { change(action) }, secondaryButton: .cancel())
        case .daily(let url):
            return Alert(title: Text("Turn on daily backups?"),
                         message: Text("Save all health history to \(url.lastPathComponent), starting now. Files are unencrypted and may be visible to other apps with access. Choose a folder that doesn’t sync."),
                         primaryButton: .default(Text("Turn on")) { change(action) }, secondaryButton: .cancel())
        case .undo(let batch):
            return Alert(title: Text("Undo \(batch.receipt.origin) import?"),
                         message: Text("Remove up to \(batch.receipt.inserted) unchanged records from this import on \(batch.receipt.date.formatted()). Your edits, previous scores, original file and Apple Health stay unchanged."),
                         primaryButton: .destructive(Text("Undo import")) { change(action) }, secondaryButton: .cancel())
        default:
            return Alert(title: Text("Switch libraries on restart?"),
                         message: Text("Your current library stays intact. A restored copy starts with sharing off and no active workout. Reconnect your WHOOP manually after restarting."),
                         primaryButton: .default(Text("Switch on restart")) { change(action) }, secondaryButton: .cancel())
        }
    }

    @ViewBuilder private func previewSection(_ plan: ImportPreview) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(plan.origin).font(.body.weight(.medium))
            if let span = plan.dateSpan {
                Text(span.lowerBound == span.upperBound ? span.lowerBound : "\(span.lowerBound) – \(span.upperBound)")
                    .monospacedDigit().dataNote()
            }
        }
        ForEach(ImportCategory.allCases.filter(plan.available.contains), id: \.self) { category in
            Toggle("\(category.rawValue) · \(plan.count(category))", isOn: Binding(get: {
                selected.contains(category)
            }, set: { value in
                if value { selected.insert(category) } else { selected.remove(category) }
            }))
        }
        if plan.skipped > 0 { Text("Skipped \(plan.skipped) unsupported or incomplete entries.").dataNote(.orange) }
        if plan.count(.health) > 0 {
            Text("For each day, use the highest step and energy totals from individual sources and the latest weight. No write to Apple Health.").dataNote(.white)
        }
        if ["Hevy","Liftosaur"].contains(plan.origin) {
            Text("Completed working sets only. Times without a zone use this iPhone’s time zone. No strain or calories are estimated.").dataNote()
        }
        Button("Import selected records") {
            guard !isTraining() else { failure = "Finish your workout before importing."; return }
            run {
                let receipt = try await plan.apply(selected, in: session)
                preview = nil
                message = receipt.replay ? "Already imported." : "Added \(receipt.inserted) records. Kept \(receipt.skipped) existing records."
                await reload()
                onChange()
            }
        }.buttonStyle(ImportButtonStyle()).disabled(selected.isEmpty)
        Button("Discard preview", role: .cancel) { preview = nil }
    }

    private func pick(_ value: FileAction) {
        action = value
        picking = true
    }

    private func handle(_ url: URL) {
        let current = action
        if current == .daily { confirmation = .daily(url); return }
        if current == .legacy { confirmation = .legacy(url); return }
        if current == .restore { confirmation = .restore(url); return }
        run {
            if current == .read {
                preview = nil
                let plan = try await DataImport.preview(url, for: session)
                selected = plan.available
                preview = plan
            } else {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let title = current == .backup ? "NOOP Backup" : "NOOP CSV"
                let folder = url.appending(path: title + " " + String(UUID().uuidString.prefix(8)))
                try await session.check()
                if current == .backup { try await session.store.backup(to: folder) }
                else {
                    let archived = archives.first { $0.id == exportID }
                    guard exportID == nil || archived != nil else { throw StorageError.staleSource }
                    try await DataExport.csv(session, from: start, through: end, to: folder, archivedSource: archived)
                }
                message = "Saved \(folder.lastPathComponent) in Files."
            }
        }
    }

    private var recoverable: Bool {
        session.store.restoredLibraryID != nil && canReturnToOriginal()
    }

    private func change(_ value: Confirmation) {
        if isTraining() {
            guard case .select("original") = value, recoverable else {
                failure = recoverable ? "Return to the original library before importing." : "Finish your workout first."
                return
            }
        }
        run {
            switch value {
            case .daily(let url):
                do {
                    try await session.store.setBackupFolder(url, for: session.token)
                    _ = try await session.store.backUpIfDue(for: session.token)
                } catch {
                    await reload()
                    failure = "Check folder access and space. Choose a private folder in On My iPhone."
                    return
                }
                await reload()
                return
            case .undo(let batch):
                let removed = try await session.store.undoImport(batch, for: session.token)
                message = "Removed \(removed) unchanged records. Kept edits and earlier history."
                preview = nil
                await reload()
                onChange()
                return
            case .legacy(let url):
                try await LegacyBackup.restore(url, in: session)
            case .restore(let url):
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                try await session.store.restoreOnRestart(from: url, for: session.token, validate: RestoreCheck.training)
            case .select(let id):
                do { try await session.store.selectOnRestart(id, for: session.token) }
                catch is CancellationError { throw CancellationError() }
                catch let issue as LegacyUpgradeIssue { throw issue }
                catch {
                    failure = "NOOP couldn’t verify that library. Your current selection is unchanged."
                    return
                }
            }
            choices = try await session.store.libraries()
            message = "Selected for next launch. Until then, edits stay in your current library."
        }
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        guard operation == nil else { return }
        message = nil
        operation = Task {
            defer { operation = nil }
            do { try await work() }
            catch is CancellationError { message = "Cancelled." }
            catch let issue as LegacyUpgradeIssue { failure = issue.title + "\n" + issue.guidance }
            catch ImportIssue.trainingArchive { failure = ImportIssue.trainingArchive.errorDescription }
            catch where action == .legacy {
                failure = "Choose a complete iOS NOOP 2.0.4 .noopbak with an active WHOOP. Use a ZIP32 file up to 1 GiB compressed and under 4 GiB expanded. Check free space and try again. Your current library is unchanged."
            }
            catch let issue as ImportIssue { failure = issue.errorDescription }
            catch { failure = "Check the selected file, available space and active WHOOP. Choose a new folder for a backup." }
        }
    }
}

private struct ArchivedProfile: View {
    let store: HealthStore
    let profile: Source
    @State private var end = Date()
    @State private var days = [DaySummary]()
    @State private var failed = false

    private func scores(_ day: DaySummary) -> String {
        var values = [String]()
        if let recovery = day.recovery { values.append(String(format: "Recovery %.0f%%", recovery)) }
        if let strain = day.strain { values.append(String(format: "Strain %.1f", strain * 0.21)) }
        if let sleep = day.sleepScore { values.append(String(format: "Sleep %.0f%%", sleep)) }
        return values.isEmpty ? "No scores" : values.joined(separator: " · ")
    }

    var body: some View {
        DataList {
            DatePicker("Through", selection: $end, in: ...Date(), displayedComponents: .date)
            Section {
                if failed { Text("Couldn’t read this profile.").foregroundStyle(.orange) }
                else if days.isEmpty { Text("No daily scores in this period.").dataNote() }
                ForEach(days, id: \.day) { day in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(day.day)
                        Text(scores(day)).dataNote()
                    }
                    .monospacedDigit().accessibilityElement(children: .combine)
                }
            } header: { Text("Last 30 days through selected date").font(.subheadline.weight(.medium)).textCase(nil) }
        }
        .navigationTitle(profile.displayName)
        .task {
            if let latest = try? await store.latestDay(source: profile.id),
               let date = DayClock().start(latest.day) { end = min(date, Date()) }
        }
        .task(id: end) {
            let clock = DayClock()
            do {
                let list = try await store.days(from: clock.key(clock.shifted(end, by: -29)),
                                                through: clock.key(end), source: profile.id)
                try Task.checkCancellation()
                days = list.sorted { $0.day > $1.day }
                failed = false
            } catch { if !Task.isCancelled { failed = true; days = [] } }
        }
    }
}
#endif
