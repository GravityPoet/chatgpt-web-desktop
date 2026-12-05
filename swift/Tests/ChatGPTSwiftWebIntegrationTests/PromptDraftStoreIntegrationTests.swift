import Foundation
import XCTest
@testable import ChatGPTSwiftWeb

final class PromptDraftStoreIntegrationTests: XCTestCase {
    func testClearingDraftRemovesStoredTextForOnlyThatProfile() throws {
        let suiteName = "ChatGPTSwiftWeb.PromptDraftStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let profileID = "profile-a"
        let otherProfileID = "profile-b"

        PromptDraftStore.saveDraft("sensitive local draft", profileID: profileID, defaults: defaults)
        PromptDraftStore.saveDraft("other draft", profileID: otherProfileID, defaults: defaults)
        PromptDraftStore.clearDraft(for: profileID, defaults: defaults)

        XCTAssertEqual(PromptDraftStore.draft(for: profileID, defaults: defaults), "")
        XCTAssertEqual(PromptDraftStore.draft(for: otherProfileID, defaults: defaults), "other draft")
    }

    func testConversationDraftsStaySeparateAndProfileClearRemovesAll() throws {
        let suiteName = "ChatGPTSwiftWeb.PromptDraftStoreConversationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        PromptDraftStore.saveDraft("one", profileID: "p", conversationID: "c1", defaults: defaults)
        PromptDraftStore.saveDraft("two", profileID: "p", conversationID: "c2", defaults: defaults)
        XCTAssertEqual(PromptDraftStore.draft(for: "p", conversationID: "c1", defaults: defaults), "one")
        XCTAssertEqual(PromptDraftStore.draft(for: "p", conversationID: "c2", defaults: defaults), "two")
        PromptDraftStore.clearAllDrafts(for: "p", defaults: defaults)
        XCTAssertEqual(PromptDraftStore.draft(for: "p", conversationID: "c1", defaults: defaults), "")
        XCTAssertEqual(PromptDraftStore.draft(for: "p", conversationID: "c2", defaults: defaults), "")
    }

    func testFileBackedDraftStoreEnforces0600PermissionsLRUCapAndTTL() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChatGPTSwiftWebDraftFileTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let profile = "file-profile"
        let baseDate = Date(timeIntervalSince1970: 1_750_000_000)

        // Write 35 conversations; only the most recent 30 should survive LRU pruning.
        for index in 0..<35 {
            PromptDraftStore.saveDraft(
                "draft-\(index)",
                profileID: profile,
                conversationID: "/c/\(index)",
                storageDirectory: root,
                now: baseDate.addingTimeInterval(Double(index) * 60)
            )
        }

        let fileURL = root.appendingPathComponent("\(profile).json")
        let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)

        let laterDate = baseDate.addingTimeInterval(35 * 60)
        XCTAssertEqual(PromptDraftStore.draft(for: profile, conversationID: "/c/0", storageDirectory: root, now: laterDate), "")
        XCTAssertEqual(PromptDraftStore.draft(for: profile, conversationID: "/c/4", storageDirectory: root, now: laterDate), "")
        XCTAssertEqual(PromptDraftStore.draft(for: profile, conversationID: "/c/5", storageDirectory: root, now: laterDate), "draft-5")
        XCTAssertEqual(PromptDraftStore.draft(for: profile, conversationID: "/c/34", storageDirectory: root, now: laterDate), "draft-34")
        XCTAssertTrue(PromptDraftStore.hasDrafts(for: profile, storageDirectory: root, now: laterDate))

        // After 31 days, all entries expire.
        let expiredDate = laterDate.addingTimeInterval(31 * 24 * 60 * 60)
        XCTAssertEqual(PromptDraftStore.draft(for: profile, conversationID: "/c/34", storageDirectory: root, now: expiredDate), "")
        XCTAssertFalse(PromptDraftStore.hasDrafts(for: profile, storageDirectory: root, now: expiredDate))
    }
}
