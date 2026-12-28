#if os(iOS)
    import SwiftUI
    import UniformTypeIdentifiers

    struct ImportPlansView: View {
        let model: TrainingModel
        @State private var browsing = false
        @State private var file: URL?
        @State private var preview: RoutineImport?
        @State private var failure: String?
        @State private var reading = false
        @Environment(\.dismiss) private var dismiss

        private var allowed: [UTType] {
            var types: [UTType] = [.commaSeparatedText]
            if model.workbook != nil, let xlsx = UTType(filenameExtension: "xlsx") { types.append(xlsx) }
            return types
        }

        var body: some View {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    TrainingSection {
                        Button(allowed.count > 1 ? "Choose CSV or Excel" : "Choose CSV") {
                            browsing = true
                        }
                        .buttonStyle(ActionStyle(quiet: preview != nil))
                        if preview == nil && !reading {
                            Text("Use one row per exercise. You’ll review the routines before adding them.")
                                .font(.subheadline).foregroundStyle(Ink.secondary)
                            Divider()
                            Kicker("Column names")
                            LabeledContent("Required", value: "Exercise")
                            LabeledContent("Group rows by", value: "Routine")
                            LabeledContent("Optional", value: "Sets, Reps, Rest, Weight kg, RPE, Equipment, Muscle, Notes")
                            Divider()
                            ShareLink(item: RoutineTemplate(), preview: SharePreview("Routine template.csv")) {
                                Label("Share template", systemImage: "square.and.arrow.up")
                                    .font(.subheadline).frame(minHeight: 44)
                            }
                        }
                    }
                    if reading { ProgressView("Reading file…").frame(maxWidth: .infinity) }
                    if let failure { Text(failure).foregroundStyle(Ink.pulse) }
                    if let preview {
                        TrainingSection {
                            Kicker("Review before adding")
                            Text("\(preview.plans.count) routines · \(preview.movements.count) new exercises")
                                .font(.body.weight(.medium))
                            Text("Your existing plans and workout history stay unchanged.").font(.subheadline)
                                .foregroundStyle(Ink.secondary)
                            ForEach(preview.warnings, id: \.self) {
                                Text($0).font(.footnote).foregroundStyle(Ink.zones[3])
                            }
                            if !preview.movements.isEmpty {
                                DisclosureGroup("New exercises") {
                                    ForEach(preview.movements) { move in
                                        Text(move.name + "  ·  " + move.equipment + "  ·  " + move.muscle).font(
                                            .subheadline)
                                    }
                                }
                            }
                        }
                        ForEach(preview.plans) { routine in
                            TrainingSection {
                                Text(routine.name).font(.body.weight(.medium))
                                Kicker(routine.mode + " · " + routine.summary)
                                if !routine.note.isEmpty {
                                    Text(routine.note).font(.subheadline).foregroundStyle(Ink.secondary)
                                }
                                ForEach(routine.items) { item in
                                    Divider()
                                    PrescriptionRow(item: item, units: model.units)
                                    if !item.targetEffort.isEmpty { Text(item.targetEffort).font(.footnote) }
                                    if !item.note.isEmpty {
                                        Text(item.note).foregroundStyle(Ink.secondary).font(.footnote)
                                    }
                                }
                            }
                        }
                    }
                }.padding(16)
            }
            .trainingCanvas().navigationTitle("Import routines")
            .safeAreaInset(edge: .bottom) {
                if let preview {
                    Button("Add reviewed routines") {
                        Task { if await model.accept(preview) { dismiss() } }
                    }.buttonStyle(ActionStyle()).padding(.horizontal, 16).padding(.vertical, 8).background(Ink.canvas)
                }
            }
            .disabled(reading || model.isActive || model.busy || !model.isReady)
            .onChange(of: model.configurationID) { _, _ in
                preview = nil
                dismiss()
            }
            .fileImporter(isPresented: $browsing, allowedContentTypes: allowed) { result in
                do { file = try result.get() } catch { failure = error.localizedDescription }
            }
            .task(id: file) {
                guard let file else { return }
                reading = true
                preview = nil
                failure = nil
                defer {
                    reading = false
                    self.file = nil
                }
                let id = model.configurationID
                do {
                    let batch = try await RoutineImport.read(
                        file, sourceID: id, index: model.index, workbook: model.workbook)
                    guard model.configurationID == id, !Task.isCancelled else { return }
                    preview = batch
                } catch { if !Task.isCancelled { failure = error.localizedDescription } }
            }
        }
    }

    private struct RoutineTemplate: Transferable {
        static var transferRepresentation: some TransferRepresentation {
            DataRepresentation(exportedContentType: .commaSeparatedText) { _ in
                Data("Routine,Exercise,Sets,Reps,Rest,Weight kg,RPE,Equipment,Muscle,Notes\r\n".utf8)
            }.suggestedFileName("NOOP-routines.csv")
        }
    }
#endif
