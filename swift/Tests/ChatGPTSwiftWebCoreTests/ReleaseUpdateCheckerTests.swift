import Foundation
import XCTest
@testable import ChatGPTSwiftWebCore

final class ReleaseUpdateCheckerTests: XCTestCase {
    func testSemanticVersionRejectsPrefixedAndPrereleaseTags() {
        XCTAssertEqual(SemanticVersion(strictSwiftTag: "v0.2.12"), SemanticVersion(major: 0, minor: 2, patch: 12))
        XCTAssertNil(SemanticVersion(strictSwiftTag: "chatgpt-rust-v0.9.0"))
        XCTAssertNil(SemanticVersion(strictSwiftTag: "v0.2.12-beta.1"))
        XCTAssertNil(SemanticVersion(strictSwiftTag: "0.2.12"))
        XCTAssertTrue(SemanticVersion(major: 0, minor: 2, patch: 12) > SemanticVersion(major: 0, minor: 2, patch: 11))
        XCTAssertTrue(SemanticVersion(major: 0, minor: 10, patch: 0) > SemanticVersion(major: 0, minor: 2, patch: 99))
    }

    func testEvaluateIgnoresOtherProductTagsDraftsPrereleasesAndUntrustedURLs() {
        let records = [
            GitHubReleaseRecord(
                tagName: "chatgpt-rust-v9.9.9",
                htmlURL: "https://github.com/GravityPoet/chatgpt-web-desktop/releases/tag/chatgpt-rust-v9.9.9"
            ),
            GitHubReleaseRecord(
                tagName: "v0.3.0",
                htmlURL: "https://github.com/GravityPoet/chatgpt-web-desktop/releases/tag/v0.3.0",
                draft: true
            ),
            GitHubReleaseRecord(
                tagName: "v0.3.1",
                htmlURL: "https://github.com/GravityPoet/chatgpt-web-desktop/releases/tag/v0.3.1",
                prerelease: true
            ),
            GitHubReleaseRecord(
                tagName: "v0.9.0",
                htmlURL: "https://evil.example/v0.9.0"
            ),
            GitHubReleaseRecord(
                tagName: "v0.2.11",
                htmlURL: "https://github.com/GravityPoet/chatgpt-web-desktop/releases/tag/v0.2.11",
                publishedAt: "2026-12-03T10:00:00Z"
            ),
            GitHubReleaseRecord(
                tagName: "v0.2.12",
                htmlURL: "https://github.com/GravityPoet/chatgpt-web-desktop/releases/tag/v0.2.12",
                publishedAt: "2026-12-06T05:00:00Z"
            ),
        ]

        let olderOutcome = ReleaseUpdateChecker.evaluate(currentVersionString: "0.2.11", records: records)
        guard case let .updateAvailable(current, latest) = olderOutcome else {
            return XCTFail("Expected updateAvailable, got \(olderOutcome)")
        }
        XCTAssertEqual(current, SemanticVersion(major: 0, minor: 2, patch: 11))
        XCTAssertEqual(latest.tagName, "v0.2.12")
        XCTAssertEqual(latest.htmlURL.absoluteString, "https://github.com/GravityPoet/chatgpt-web-desktop/releases/tag/v0.2.12")

        let currentOutcome = ReleaseUpdateChecker.evaluate(currentVersionString: "0.2.12", records: records)
        guard case let .upToDate(cur, latestMatch) = currentOutcome else {
            return XCTFail("Expected upToDate, got \(currentOutcome)")
        }
        XCTAssertEqual(cur, SemanticVersion(major: 0, minor: 2, patch: 12))
        XCTAssertEqual(latestMatch.tagName, "v0.2.12")
    }
}
