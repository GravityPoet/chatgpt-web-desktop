import Foundation

/// Persists per-profile, per-conversation prompt drafts.
///
/// Production storage uses private `0600` JSON files under Application Support with an LRU cap
/// and 30-day TTL so unsent drafts never bloat or leak through `~/Library/Preferences/*.plist`.
/// Legacy plaintext `UserDefaults.standard` draft entries are migrated automatically on first read
/// or write and deleted from preferences. Tests that inject an isolated `UserDefaults` suite
/// continue to stay hermetically scoped to that suite.
enum PromptDraftStore {
    private static let restoreDefaultsKey = "ChatGPTSwiftWeb.PromptDraftRestoreEnabled"
    private static let maximumCharacters = 200_000
    static let maximumEntriesPerProfile = 30
    static let maximumAge: TimeInterval = 30 * 24 * 60 * 60

    private struct DraftEntry: Codable, Equatable {
        var text: String
        var updatedAt: Date
    }

    private struct DraftEnvelope: Codable, Equatable {
        var schemaVersion: Int
        var entries: [String: DraftEntry]
    }

    static func isRestoreEnabled(defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: restoreDefaultsKey) == nil {
            return true
        }
        return defaults.bool(forKey: restoreDefaultsKey)
    }

    static func setRestoreEnabled(_ enabled: Bool, defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: restoreDefaultsKey)
    }

    static func draft(for profileID: String?, defaults: UserDefaults = .standard, storageDirectory: URL? = nil, now: Date = Date()) -> String {
        draft(for: profileID, conversationID: nil, defaults: defaults, storageDirectory: storageDirectory, now: now)
    }

    static func draft(
        for profileID: String?,
        conversationID: String?,
        defaults: UserDefaults = .standard,
        storageDirectory: URL? = nil,
        now: Date = Date()
    ) -> String {
        if usesFileStorage(defaults: defaults, storageDirectory: storageDirectory) {
            let entries = loadFileEntries(profileID: profileID, defaults: defaults, storageDirectory: storageDirectory, now: now)
            let slot = conversationSlot(conversationID)
            if let text = entries[slot]?.text {
                return text
            }
            if slot == "/" {
                return entries[legacyRootSlot]?.text ?? ""
            }
            return ""
        }
        return defaults.string(forKey: draftKey(profileID: profileID, conversationID: conversationID))
            ?? (conversationID == nil || conversationID == "/" ? (defaults.string(forKey: draftKey(profileID: profileID)) ?? "") : "")
    }

    static func hasDrafts(for profileID: String?, defaults: UserDefaults = .standard, storageDirectory: URL? = nil, now: Date = Date()) -> Bool {
        totalDraftCharacters(for: profileID, defaults: defaults, storageDirectory: storageDirectory, now: now) > 0
    }

    static func migrateLegacyDefaultsIfNeeded(for profileID: String?, defaults: UserDefaults = .standard, storageDirectory: URL? = nil, now: Date = Date()) {
        guard usesFileStorage(defaults: defaults, storageDirectory: storageDirectory) else { return }
        _ = loadFileEntries(profileID: profileID, defaults: defaults, storageDirectory: storageDirectory, now: now)
    }

    static func draftSummary(for profileID: String?, defaults: UserDefaults = .standard, storageDirectory: URL? = nil, now: Date = Date()) -> String {
        let count = totalDraftCharacters(for: profileID, defaults: defaults, storageDirectory: storageDirectory, now: now)
        guard count > 0 else {
            return "无"
        }
        return "\(count) 个字符，按会话保存在本机私有文件中"
    }

    static func saveDraft(_ rawText: String, profileID: String?, defaults: UserDefaults = .standard, storageDirectory: URL? = nil, now: Date = Date()) {
        saveDraft(rawText, profileID: profileID, conversationID: nil, defaults: defaults, storageDirectory: storageDirectory, now: now)
    }

    static func saveDraft(
        _ rawText: String,
        profileID: String?,
        conversationID: String?,
        defaults: UserDefaults = .standard,
        storageDirectory: URL? = nil,
        now: Date = Date()
    ) {
        let text = normalizedDraft(rawText)
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

        if usesFileStorage(defaults: defaults, storageDirectory: storageDirectory) {
            var entries = loadFileEntries(profileID: profileID, defaults: defaults, storageDirectory: storageDirectory, now: now)
            let slot = conversationSlot(conversationID)
            if slot == "/" {
                entries.removeValue(forKey: legacyRootSlot)
            }
            if entries[slot]?.text == text {
                return
            }
            entries[slot] = DraftEntry(text: text, updatedAt: now)
            entries = prunedEntries(entries, now: now)
            persistFileEntries(entries, profileID: profileID, storageDirectory: storageDirectory)
            return
        }

        let key = draftKey(profileID: profileID, conversationID: conversationID)
        if conversationID == "/" { defaults.removeObject(forKey: draftKey(profileID: profileID)) }
        guard defaults.string(forKey: key) != text else { return }
        defaults.set(text, forKey: key)
    }

    static func clearDraft(for profileID: String?, defaults: UserDefaults = .standard, storageDirectory: URL? = nil) {
        clearAllDrafts(for: profileID, defaults: defaults, storageDirectory: storageDirectory)
    }

    static func clearDraft(
        for profileID: String?,
        conversationID: String?,
        defaults: UserDefaults = .standard,
        storageDirectory: URL? = nil,
        now: Date = Date()
    ) {
        if usesFileStorage(defaults: defaults, storageDirectory: storageDirectory) {
            var entries = loadFileEntries(profileID: profileID, defaults: defaults, storageDirectory: storageDirectory, now: now)
            let slot = conversationSlot(conversationID)
            entries.removeValue(forKey: slot)
            if slot == "/" {
                entries.removeValue(forKey: legacyRootSlot)
            }
            persistFileEntries(entries, profileID: profileID, storageDirectory: storageDirectory)
            return
        }
        defaults.removeObject(forKey: draftKey(profileID: profileID, conversationID: conversationID))
        if conversationID == "/" { defaults.removeObject(forKey: draftKey(profileID: profileID)) }
    }

    static func clearAllDrafts(for profileID: String?, defaults: UserDefaults = .standard, storageDirectory: URL? = nil) {
        removeLegacyDefaultsDrafts(for: profileID, defaults: defaults)
        if usesFileStorage(defaults: defaults, storageDirectory: storageDirectory),
           let url = draftFileURL(for: profileID, storageDirectory: storageDirectory) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    static func profileDrafts(
        for profileID: String,
        defaults: UserDefaults = .standard,
        storageDirectory: URL? = nil,
        now: Date = Date()
    ) -> [String: String] {
        if usesFileStorage(defaults: defaults, storageDirectory: storageDirectory) {
            let entries = loadFileEntries(profileID: profileID, defaults: defaults, storageDirectory: storageDirectory, now: now)
            var result: [String: String] = [:]
            for (slot, entry) in entries {
                let key = slot == legacyRootSlot ? draftKey(profileID: profileID) : draftKey(profileID: profileID, conversationID: slot)
                result[key] = entry.text
            }
            return result
        }
        let prefix = draftKey(profileID: profileID)
        return defaults.dictionaryRepresentation().filter { $0.key == prefix || $0.key.hasPrefix(prefix + ".") }.compactMapValues { $0 as? String }
    }

    static func restoreProfileDrafts(
        _ drafts: [String: String],
        profileID: String,
        defaults: UserDefaults = .standard,
        storageDirectory: URL? = nil,
        now: Date = Date()
    ) {
        let prefix = draftKey(profileID: profileID)
        if usesFileStorage(defaults: defaults, storageDirectory: storageDirectory) {
            var entries = loadFileEntries(profileID: profileID, defaults: defaults, storageDirectory: storageDirectory, now: now)
            var changed = false
            for (key, text) in drafts where key == prefix || key.hasPrefix(prefix + ".") {
                let slot = key == prefix ? legacyRootSlot : String(key.dropFirst(prefix.count + 1))
                if entries[slot] == nil {
                    entries[slot] = DraftEntry(text: normalizedDraft(text), updatedAt: now)
                    changed = true
                }
            }
            if changed {
                persistFileEntries(prunedEntries(entries, now: now), profileID: profileID, storageDirectory: storageDirectory)
            }
            return
        }
        for (key, text) in drafts where (key == prefix || key.hasPrefix(prefix + ".")) && defaults.object(forKey: key) == nil {
            defaults.set(text, forKey: key)
        }
    }

    private static let legacyRootSlot = "__root__"

    private static func usesFileStorage(defaults: UserDefaults, storageDirectory: URL?) -> Bool {
        storageDirectory != nil || defaults === UserDefaults.standard
    }

    private static func conversationSlot(_ conversationID: String?) -> String {
        guard let conversationID, !conversationID.isEmpty else {
            return legacyRootSlot
        }
        return conversationID
    }

    private static func totalDraftCharacters(
        for profileID: String?,
        defaults: UserDefaults,
        storageDirectory: URL?,
        now: Date
    ) -> Int {
        if usesFileStorage(defaults: defaults, storageDirectory: storageDirectory) {
            let entries = loadFileEntries(profileID: profileID, defaults: defaults, storageDirectory: storageDirectory, now: now)
            return entries.values.reduce(0) { $0 + $1.text.count }
        }
        let prefix = draftKey(profileID: profileID)
        return defaults.dictionaryRepresentation()
            .filter { $0.key == prefix || $0.key.hasPrefix(prefix + ".") }
            .values
            .compactMap { $0 as? String }
            .reduce(0) { $0 + $1.count }
    }

    private static func draftStorageRoot(storageDirectory: URL?) -> URL? {
        if let storageDirectory {
            return storageDirectory
        }
        guard let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let bundleID = Bundle.main.bundleIdentifier ?? "local.chatgpt-web.swift"
        return appSupport
            .appendingPathComponent(bundleID, isDirectory: true)
            .appendingPathComponent("drafts", isDirectory: true)
    }

    private static func draftFileURL(for profileID: String?, storageDirectory: URL?) -> URL? {
        guard let root = draftStorageRoot(storageDirectory: storageDirectory) else { return nil }
        let rawID = (profileID?.isEmpty == false ? profileID! : "default")
        let safeID = rawID.map { character -> Character in
            character.isASCII && (character.isLetter || character.isNumber || character == "-" || character == "_") ? character : "_"
        }
        return root.appendingPathComponent(String(safeID) + ".json", isDirectory: false)
    }

    private static func loadFileEntries(
        profileID: String?,
        defaults: UserDefaults,
        storageDirectory: URL?,
        now: Date
    ) -> [String: DraftEntry] {
        var entries: [String: DraftEntry] = [:]
        var needsPersist = false

        if let url = draftFileURL(for: profileID, storageDirectory: storageDirectory),
           let data = try? Data(contentsOf: url),
           let envelope = try? JSONDecoder().decode(DraftEnvelope.self, from: data) {
            entries = envelope.entries
        }

        // One-time transparent migration from legacy UserDefaults.standard keys.
        if defaults === UserDefaults.standard {
            let prefix = draftKey(profileID: profileID)
            let legacyEntries = defaults.dictionaryRepresentation()
                .filter { $0.key == prefix || $0.key.hasPrefix(prefix + ".") }
                .compactMapValues { $0 as? String }
            if !legacyEntries.isEmpty {
                for (key, text) in legacyEntries {
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { continue }
                    let slot = key == prefix ? legacyRootSlot : String(key.dropFirst(prefix.count + 1))
                    if entries[slot] == nil {
                        entries[slot] = DraftEntry(text: normalizedDraft(text), updatedAt: now)
                    }
                }
                removeLegacyDefaultsDrafts(for: profileID, defaults: defaults)
                needsPersist = true
            }
        }

        let pruned = prunedEntries(entries, now: now)
        if pruned.count != entries.count {
            needsPersist = true
        }
        if needsPersist {
            persistFileEntries(pruned, profileID: profileID, storageDirectory: storageDirectory)
        }
        return pruned
    }

    private static func prunedEntries(_ entries: [String: DraftEntry], now: Date) -> [String: DraftEntry] {
        let cutoff = now.addingTimeInterval(-maximumAge)
        let fresh = entries.filter { _, entry in
            entry.updatedAt >= cutoff && !entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard fresh.count > maximumEntriesPerProfile else {
            return fresh
        }
        let kept = fresh.sorted { lhs, rhs in
            if lhs.value.updatedAt != rhs.value.updatedAt {
                return lhs.value.updatedAt > rhs.value.updatedAt
            }
            return lhs.key < rhs.key
        }.prefix(maximumEntriesPerProfile)
        return Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
    }

    private static func persistFileEntries(_ entries: [String: DraftEntry], profileID: String?, storageDirectory: URL?) {
        guard let url = draftFileURL(for: profileID, storageDirectory: storageDirectory) else { return }
        if entries.isEmpty {
            try? FileManager.default.removeItem(at: url)
            return
        }
        let envelope = DraftEnvelope(schemaVersion: 1, entries: entries)
        guard let data = try? JSONEncoder().encode(envelope) else { return }
        try? BrowserDataBoundary.writeSensitiveData(data, to: url)
    }

    private static func removeLegacyDefaultsDrafts(for profileID: String?, defaults: UserDefaults) {
        let rootKey = draftKey(profileID: profileID)
        let prefix = rootKey + "."
        for key in defaults.dictionaryRepresentation().keys where key == rootKey || key.hasPrefix(prefix) {
            defaults.removeObject(forKey: key)
        }
    }

    private static func draftKey(profileID: String?) -> String {
        "ChatGPTSwiftWeb.PromptDraft." + (profileID ?? "default")
    }

    private static func draftKey(profileID: String?, conversationID: String?) -> String {
        guard let conversationID, !conversationID.isEmpty else { return draftKey(profileID: profileID) }
        return draftKey(profileID: profileID) + "." + conversationID
    }

    private static func normalizedDraft(_ rawText: String) -> String {
        let text = rawText.replacingOccurrences(of: "\r\n", with: "\n")
        if text.count <= maximumCharacters {
            return text
        }
        return String(text.prefix(maximumCharacters))
    }
}
