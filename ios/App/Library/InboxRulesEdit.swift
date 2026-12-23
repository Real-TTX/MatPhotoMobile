import Foundation
import MatKit
import Observation

/// The import rules of a library while they are looked at and edited (`InboxRulesView`). They are read once: a rule open over the list has the list appear
/// anew afterwards, and reading them again then took back what had been changed in it. What is changed stays here until it is saved.
@MainActor
@Observable
final class InboxRulesEdit {
    let api: PhotoAPI
    let library: String

    var rules: [InboxRule] = []
    /// The library has rules of its own (else MatPhoto's default is shown).
    private(set) var custom = false
    private(set) var canChange = false
    private(set) var imageModel: ImageModelState?
    private(set) var loaded = false
    /// A MatPhoto of before the import rules.
    private(set) var outdated = false
    /// Why the rules could not be read.
    private(set) var loadFailure: String?
    private(set) var saving = false
    /// Why a change was refused.
    var failure: String?

    /// The rules as MatPhoto has them.
    private var saved: [InboxRule] = []
    /// The rules "Back to the default" put here: left as they are, the library loses its own rules and gets MatPhoto's default again, whatever that will be.
    private var standard: [InboxRule]?

    init(api: PhotoAPI, library: String) {
        self.api = api
        self.library = library
    }

    /// Something is not saved yet.
    var changed: Bool { rules != saved }

    func load() async {
        guard !loaded else { return }
        loadFailure = nil
        outdated = false
        do {
            take(try await api.inboxRules(library))
        } catch let error as MatAPIError where error.status == 404 {
            outdated = true
        } catch {
            // (the page went before the answer came: it asks again when it is back)
            loadFailure = ErrorText.of(error)
        }
    }

    func backToDefault() {
        rules = [InboxRule(kinds: ["screenshots"])]
        standard = rules
    }

    /// Saves the rules; false when MatPhoto did not take them (`failure` says why).
    @discardableResult
    func save() async -> Bool {
        saving = true
        defer { saving = false }
        do {
            take(try await api.saveInboxRules(library, rules == standard ? nil : rules))
            return true
        } catch {
            failure = Self.text(of: error)
            return false
        }
    }

    /// Whether MatPhoto took it (else `failure` says why).
    @discardableResult
    func switchImageModel(_ on: Bool) async -> Bool {
        do {
            imageModel = try await api.setImageModel(library, on).imageModel
            return true
        } catch {
            failure = ErrorText.of(error)
            return false
        }
    }

    private func take(_ set: InboxRuleSet) {
        rules = set.rules
        saved = set.rules
        standard = nil
        custom = set.custom
        canChange = set.canChange
        imageModel = set.imageModel
        loaded = true
    }

    /// MatPhoto names the rule it refuses (`rules[2].when.kinds`): the third one.
    static func text(of error: Error) -> String? {
        guard let text = ErrorText.of(error) else { return nil }
        guard let field = (error as? MatAPIError)?.field, field.hasPrefix("rules["), let index = Int(field.dropFirst("rules[".count).prefix { $0 != "]" }) else {
            return text
        }

        return String(localized: "Rule \(index + 1): \(text)")
    }
}
