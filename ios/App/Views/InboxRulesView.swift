import MatKit
import SwiftUI

/// The import rules of a library (MatPhoto `docs/INBOX-RULES.md`, step 3): read from MatPhoto, edited here, saved with "Save" (an Editor of the library).
/// MatPhoto's order: the first rule that fits wins – reordered by dragging, removed by swiping. Nobody leaves the page with changes not saved unasked.
struct InboxRulesView: View {
    let api: PhotoAPI
    let library: String
    let libraryName: String

    @State private var edit: InboxRulesEdit
    @State private var editMode = EditMode.inactive
    @State private var leaving = false
    @Environment(\.dismiss) private var dismiss

    init(api: PhotoAPI, library: String, libraryName: String) {
        self.api = api
        self.library = library
        self.libraryName = libraryName
        _edit = State(initialValue: InboxRulesEdit(api: api, library: library))
    }

    var body: some View {
        Form {
            if edit.outdated {
                Label("Import rules need an update of the server.", systemImage: "exclamationmark.triangle")
            } else if let text = edit.loadFailure {
                Section {
                    FailedRows(text: text) { await edit.load() }
                }
            } else if !edit.loaded {
                ProgressView()
            } else {
                if let model = edit.imageModel {
                    Section {
                        if model.available {
                            ServerToggle(title: Text("Use the image model"), isOn: model.enabled) { await edit.switchImageModel($0) }
                                .disabled(!edit.canChange)
                                .accessibilityIdentifier("imageModel")
                            if model.enabled && model.total > 0 {
                                LabeledContent("Analysed", value: String(localized: "\(model.done) of \(model.total)"))
                            }
                        } else {
                            Text("The image model is not installed on this server.")
                                .foregroundStyle(.secondary)
                        }
                    } footer: {
                        Text("Required for “Like photos you rejected” and “Content”. Runs on the server.")
                    }
                }

                Section {
                    ForEach($edit.rules) { $rule in
                        NavigationLink {
                            InboxRuleEditor(rule: $rule, editable: edit.canChange)
                                .keepsChanges(edit.changed)
                                .matPushedPage()
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(rule.summary)
                                    .foregroundStyle(rule.enabled ? .primary : .secondary)
                                Text(InboxRule.actionName(rule.then))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityIdentifier("inboxRule")
                    }
                    .onMove(perform: edit.canChange ? { from, to in edit.rules.move(fromOffsets: from, toOffset: to) } : nil)
                    .onDelete(perform: edit.canChange ? { offsets in edit.rules.remove(atOffsets: offsets) } : nil)
                    if edit.rules.isEmpty {
                        Text("No rules: the import suggests nothing.")
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    HStack {
                        Text(libraryName)
                        Spacer()
                        // (in the bar it left no room for the title)
                        if edit.canChange && !edit.rules.isEmpty {
                            EditButton()
                                .font(.body)
                                .textCase(nil)
                                .frame(minWidth: 44, minHeight: 44)
                        }
                    }
                } footer: {
                    Text(edit.custom ? String(localized: "The first matching rule applies. Suggestions appear under “Clean up”; Reject and Discard apply at once, also when sorting automatically.")
                         : String(localized: "Default: screenshots are suggested."))
                }

                if edit.canChange {
                    Section {
                        Button {
                            edit.rules.append(InboxRule(kinds: ["screenshots"]))
                        } label: {
                            Label("Add a rule", systemImage: "plus")
                        }
                        .accessibilityIdentifier("addInboxRule")
                        if edit.custom || edit.changed {
                            Button("Back to the default") { edit.backToDefault() }
                        }
                    }
                } else {
                    Section {
                        Text("Only an editor of this library can change its rules.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .matReadableWidth()
        .environment(\.editMode, $editMode)
        .disabled(edit.saving)
        .navigationTitle("Import rules")
        .navigationBarTitleDisplayMode(.inline)
        .solidBar()
        // (without the system's button a swipe does not leave the page either, nor does pulling down the sheet of an import)
        .navigationBarBackButtonHidden(edit.changed)
        .keepsChanges(edit.changed)
        .toolbar {
            if edit.changed {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Back", systemImage: "chevron.backward") { leaving = true }
                        .labelStyle(.iconOnly)
                        .disabled(edit.saving)
                        .accessibilityIdentifier("leaveInboxRules")
                }
            }

            if edit.canChange {
                ToolbarItem(placement: .confirmationAction) {
                    if edit.saving {
                        ProgressView()
                    } else {
                        Button("Save") { Task { await edit.save() } }
                            .disabled(!edit.changed)
                            .accessibilityIdentifier("saveInboxRules")
                    }
                }
            }
        }
        .alert("Save the changes?", isPresented: $leaving) {
            Button("Save") {
                Task {
                    if await edit.save() { dismiss() }
                }
            }
            Button("Discard", role: .destructive) { dismiss() }
                .accessibilityIdentifier("discardInboxRules")
            Button("Cancel", role: .cancel) {}
        }
        .alert("That did not work", isPresented: Binding(get: { edit.failure != nil }, set: { if !$0 { edit.failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(edit.failure ?? "")
        }
        .task(id: library) {
            if edit.library != library {
                edit = InboxRulesEdit(api: api, library: library)
            }

            await edit.load()
        }
    }
}

/// One rule: name, when (kind, source, camera, aspect ratio, taken from/until), then, on.
struct InboxRuleEditor: View {
    @Binding var rule: InboxRule
    let editable: Bool

    var body: some View {
        Form {
            Section {
                TextField("Name (e.g. Receipts)", text: $rule.name)
                    .accessibilityIdentifier("inboxRuleName")
                Toggle("Rule on", isOn: $rule.enabled)
            }

            Section("When: kind") {
                ForEach(InboxRule.kinds, id: \.self) { kind in
                    Toggle(InboxRule.kindName(kind), isOn: member(kind, of: \.when.kinds))
                }
            }

            Section {
                TextField("Source: words of the folder", text: words(\.when.sources))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("Camera: words of the model", text: words(\.when.cameras))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text("When: source and camera")
            } footer: {
                Text("Comma-separated, e.g. “WhatsApp, Download”.")
            }

            Section("When: aspect ratio") {
                ForEach(InboxRule.aspects, id: \.self) { aspect in
                    Toggle(InboxRule.aspectName(aspect), isOn: member(aspect, of: \.when.aspects))
                }
            }

            Section("When: taken") {
                day("From", \.when.from)
                day("Until", \.when.to)
            }

            Section {
                Picker("Like photos you rejected", selection: Binding(get: { rule.when.similar ?? "" }, set: { rule.when.similar = $0.isEmpty ? nil : $0 })) {
                    Text("No").tag("")
                    ForEach(InboxRule.similarKinds, id: \.self) { kind in
                        Text(InboxRule.similarName(kind)).tag(kind)
                    }
                }
                TextField("Content: what the picture shows", text: words(\.when.contents))
                    .autocorrectionDisabled()
            } header: {
                Text("When: the image model")
            } footer: {
                Text("Content comma-separated, e.g. “meter, receipt”. Only with the image model on.")
            }

            Section("Then") {
                Picker("Then", selection: $rule.then) {
                    ForEach(InboxRule.actions, id: \.self) { action in
                        Text(InboxRule.actionName(action)).tag(action)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }

            if rule.when.isEmpty {
                Section {
                    Label("A rule needs at least one condition.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(MatTheme.warningText)
                }
            }
        }
        .matReadableWidth()
        .disabled(!editable)
        .navigationTitle(rule.summary)
        .navigationBarTitleDisplayMode(.inline)
        .solidBar()
    }

    private func member(_ value: String, of path: WritableKeyPath<InboxRule, [String]>) -> Binding<Bool> {
        Binding(get: { rule[keyPath: path].contains(value) }, set: { on in
            var list = rule[keyPath: path].filter { $0 != value }
            if on { list.append(value) }
            rule[keyPath: path] = list
        })
    }

    private func words(_ path: WritableKeyPath<InboxRule, [String]>) -> Binding<String> {
        Binding(get: { rule[keyPath: path].joined(separator: ", ") }, set: { rule[keyPath: path] = InboxRule.words($0) })
    }

    /// A day of the rule (`YYYY-MM-DD`): a switch, and the date while it is on.
    @ViewBuilder
    private func day(_ title: LocalizedStringKey, _ path: WritableKeyPath<InboxRule, String?>) -> some View {
        Toggle(title, isOn: Binding(get: { rule[keyPath: path] != nil }, set: { on in
            rule[keyPath: path] = on ? Self.text(Date()) : nil
        }))
        if let text = rule[keyPath: path], let date = Self.date(text) {
            DatePicker(title, selection: Binding(get: { date }, set: { rule[keyPath: path] = Self.text($0) }), displayedComponents: .date)
                .labelsHidden()
        }
    }

    private static func formatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }

    static func text(_ date: Date) -> String { formatter().string(from: date) }

    static func date(_ text: String) -> Date? { formatter().date(from: text) }
}
