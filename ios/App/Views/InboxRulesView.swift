import MatKit
import SwiftUI

/// The import rules of a library (MatPhoto `docs/INBOX-RULES.md`, step 3): read from MatPhoto, edited here, saved with "Save" (an Editor of the library).
/// MatPhoto's order: the first rule that fits wins – reordered by dragging, removed by swiping.
struct InboxRulesView: View {
    let api: PhotoAPI
    let library: String
    let libraryName: String

    @State private var rules: [InboxRule] = []
    @State private var custom = false
    @State private var canChange = false
    @State private var loaded = false
    @State private var changed = false
    @State private var toDefault = false
    @State private var saving = false
    @State private var failure: String?
    @State private var outdated = false
    @State private var model: ImageModelState?

    var body: some View {
        Form {
            if outdated {
                Label("Import rules need a newer MatPhoto.", systemImage: "exclamationmark.triangle")
            } else if !loaded {
                ProgressView()
            } else {
                if let model {
                    Section {
                        if model.available {
                            Toggle("Use the image model", isOn: Binding(get: { model.enabled }, set: { on in switchModel(on) }))
                                .disabled(!canChange)
                                .accessibilityIdentifier("imageModel")
                            if model.enabled && model.total > 0 {
                                LabeledContent("Analysed", value: "\(model.done) / \(model.total)")
                            }
                        } else {
                            Text("The image model is not installed on this MatPhoto.")
                                .foregroundStyle(.secondary)
                        }
                    } footer: {
                        Text("Required for “Like photos you rejected” and “Content”. Runs on the server.")
                    }
                }

                Section {
                    ForEach($rules) { $rule in
                        NavigationLink {
                            InboxRuleEditor(rule: $rule, editable: canChange)
                                .onChange(of: rule) { _, _ in changed = true; toDefault = false }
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
                    .onMove(perform: canChange ? { from, to in rules.move(fromOffsets: from, toOffset: to); changed = true; toDefault = false } : nil)
                    .onDelete(perform: canChange ? { offsets in rules.remove(atOffsets: offsets); changed = true; toDefault = false } : nil)
                    if rules.isEmpty {
                        Text("No rules: the import suggests nothing.")
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text(libraryName)
                } footer: {
                    Text(custom ? String(localized: "The first matching rule applies. Suggestions appear under “Clean up”; Reject and Discard apply at once, also when sorting automatically.")
                         : String(localized: "Default: screenshots are suggested."))
                }

                if canChange {
                    Section {
                        Button {
                            rules.append(InboxRule(kinds: ["screenshots"]))
                            changed = true
                            toDefault = false
                        } label: {
                            Label("Add a rule", systemImage: "plus")
                        }
                        .accessibilityIdentifier("addInboxRule")
                        if custom || changed {
                            Button("Back to the default") {
                                rules = [InboxRule(kinds: ["screenshots"])]
                                toDefault = true
                                changed = true
                            }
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
        .navigationTitle("Import rules")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if canChange {
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView()
                    } else {
                        Button("Save") { save() }
                            .disabled(!changed)
                            .accessibilityIdentifier("saveInboxRules")
                    }
                }
                ToolbarItem(placement: .topBarLeading) { EditButton() }
            }
        }
        .alert("That did not work", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
        .task(id: library) { await load() }
    }

    private func load() async {
        do {
            take(try await api.inboxRules(library))
        } catch let error as MatAPIError where error.status == 404 {
            outdated = true
        } catch {
            failure = error.localizedDescription
        }
    }

    private func take(_ set: InboxRuleSet) {
        rules = set.rules
        model = set.imageModel
        custom = set.custom
        canChange = set.canChange
        changed = false
        toDefault = false
        loaded = true
    }

    private func switchModel(_ on: Bool) {
        Task {
            do {
                model = try await api.setImageModel(library, on).imageModel
            } catch let error as MatAPIError {
                failure = error.message
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    private func save() {
        saving = true
        Task {
            defer { saving = false }
            do {
                take(try await api.saveInboxRules(library, toDefault ? nil : rules))
            } catch let error as MatAPIError {
                // "rules[2].when.kinds": the rule the refusal is about
                if let field = error.field, field.hasPrefix("rules["), let end = field.firstIndex(of: "]"), let index = Int(field[field.index(field.startIndex, offsetBy: 6)..<end]) {
                    failure = String(localized: "Rule \(index + 1): \(error.message)")
                } else {
                    failure = error.message
                }
            } catch {
                failure = error.localizedDescription
            }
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
                        .foregroundStyle(.orange)
                }
            }
        }
        .matReadableWidth()
        .disabled(!editable)
        .navigationTitle(rule.summary)
        .navigationBarTitleDisplayMode(.inline)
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
