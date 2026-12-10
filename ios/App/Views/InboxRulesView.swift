import MatKit
import SwiftUI

/// The rules of the inbox of a library (MatPhoto `docs/INBOX-RULES.md`, step 3): read from MatPhoto, edited here, saved with "Save" (an Editor of the library).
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

    var body: some View {
        Form {
            if outdated {
                Label("This MatPhoto has no rules of the inbox yet. Update MatPhoto.", systemImage: "exclamationmark.triangle")
            } else if !loaded {
                ProgressView()
            } else {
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
                    Text(custom ? String(localized: "Each rule says when and then; the first that fits a file wins. Suggested files wait in “Tidy up?” of the review; a rule that rejects or discards acts by itself – also in the automatic sorting of this iPhone's backup.")
                         : String(localized: "This library has no rules of its own yet: screenshots are suggested."))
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
        .navigationTitle("Rules of the inbox")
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
        custom = set.custom
        canChange = set.canChange
        changed = false
        toDefault = false
        loaded = true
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
                TextField("Name (the reason the review shows)", text: $rule.name)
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
                Text("Separated by commas: “WhatsApp, Download”, the folder of a phone's backup (“iPhone”).")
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
