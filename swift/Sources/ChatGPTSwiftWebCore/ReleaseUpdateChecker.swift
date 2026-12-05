import Foundation

public struct SemanticVersion: Comparable, Equatable, Hashable, Sendable {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    /// Parses strict `major.minor.patch` or `v<major>.<minor>.<patch>`.
    /// Intentionally rejects prefixed product tags such as `chatgpt-rust-v0.1.0` or pre-release suffixes.
    public init?(strictSwiftTag raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("v") else { return nil }
        self.init(versionString: String(trimmed.dropFirst()))
    }

    public init?(versionString raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let components = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard components.count == 3 else { return nil }
        var values: [Int] = []
        for component in components {
            guard !component.isEmpty, component.allSatisfy(\.isASCII), component.allSatisfy(\.isNumber),
                  let parsed = Int(component) else {
                return nil
            }
            values.append(parsed)
        }
        self.major = values[0]
        self.minor = values[1]
        self.patch = values[2]
    }

    public var stringValue: String {
        "\(major).\(minor).\(patch)"
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }
}

public struct GitHubReleaseRecord: Decodable, Equatable, Sendable {
    public let tagName: String
    public let name: String?
    public let htmlURL: String
    public let draft: Bool
    public let prerelease: Bool
    public let publishedAt: String?

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case htmlURL = "html_url"
        case draft
        case prerelease
        case publishedAt = "published_at"
    }

    public init(
        tagName: String,
        name: String? = nil,
        htmlURL: String,
        draft: Bool = false,
        prerelease: Bool = false,
        publishedAt: String? = nil
    ) {
        self.tagName = tagName
        self.name = name
        self.htmlURL = htmlURL
        self.draft = draft
        self.prerelease = prerelease
        self.publishedAt = publishedAt
    }
}

public struct SwiftReleaseCandidate: Equatable, Sendable {
    public let version: SemanticVersion
    public let tagName: String
    public let htmlURL: URL
    public let publishedAt: String?

    public init(version: SemanticVersion, tagName: String, htmlURL: URL, publishedAt: String?) {
        self.version = version
        self.tagName = tagName
        self.htmlURL = htmlURL
        self.publishedAt = publishedAt
    }
}

public enum ReleaseCheckOutcome: Equatable, Sendable {
    case upToDate(current: SemanticVersion, latest: SwiftReleaseCandidate)
    case updateAvailable(current: SemanticVersion, latest: SwiftReleaseCandidate)
    case noMatchingRelease
}

public enum ReleaseUpdateChecker {
    public static func latestSwiftRelease(in records: [GitHubReleaseRecord]) -> SwiftReleaseCandidate? {
        records
            .compactMap { record -> SwiftReleaseCandidate? in
                guard !record.draft, !record.prerelease,
                      let version = SemanticVersion(strictSwiftTag: record.tagName),
                      let url = URL(string: record.htmlURL),
                      url.scheme?.lowercased() == "https",
                      let host = url.host?.lowercased(),
                      host == "github.com" || host.hasSuffix(".github.com") else {
                    return nil
                }
                return SwiftReleaseCandidate(
                    version: version,
                    tagName: record.tagName,
                    htmlURL: url,
                    publishedAt: record.publishedAt
                )
            }
            .max(by: { $0.version < $1.version })
    }

    public static func evaluate(currentVersionString: String, data: Data) throws -> ReleaseCheckOutcome {
        let records = try JSONDecoder().decode([GitHubReleaseRecord].self, from: data)
        return evaluate(currentVersionString: currentVersionString, records: records)
    }

    public static func evaluate(currentVersionString: String, records: [GitHubReleaseRecord]) -> ReleaseCheckOutcome {
        guard let latest = latestSwiftRelease(in: records) else {
            return .noMatchingRelease
        }
        guard let current = SemanticVersion(versionString: currentVersionString) else {
            return .updateAvailable(current: SemanticVersion(major: 0, minor: 0, patch: 0), latest: latest)
        }
        if latest.version > current {
            return .updateAvailable(current: current, latest: latest)
        }
        return .upToDate(current: current, latest: latest)
    }
}
