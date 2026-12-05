import Foundation

public enum DownloadFilename {
    public static func uniqueDownloadURL(
        suggestedFilename: String,
        in directory: URL,
        fileExists: (String) -> Bool
    ) -> URL {
        let sanitized = sanitize(suggestedFilename)
        let ext = URL(fileURLWithPath: sanitized).pathExtension
        let stem = URL(fileURLWithPath: sanitized).deletingPathExtension().lastPathComponent
        var candidate = directory.appendingPathComponent(sanitized)
        var index = 1

        while fileExists(candidate.path) {
            let nextName = ext.isEmpty ? "\(stem)-\(index)" : "\(stem)-\(index).\(ext)"
            candidate = directory.appendingPathComponent(nextName)
            index += 1
        }

        return candidate
    }

    public static let maxFilenameUTF8Bytes = 240

    public static func sanitize(_ filename: String) -> String {
        let scalars = filename.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        var cleaned = String(String.UnicodeScalarView(scalars))
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: "\\", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") {
            cleaned.removeFirst()
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
            return "chatgpt-download"
        }
        return clampUTF8Bytes(cleaned, limit: maxFilenameUTF8Bytes)
    }

    private static func clampUTF8Bytes(_ filename: String, limit: Int) -> String {
        guard filename.utf8.count > limit else {
            return filename
        }
        let ext = URL(fileURLWithPath: filename).pathExtension
        let stem = URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent
        let suffix = ext.isEmpty || ext.utf8.count > 24 ? "" : ".\(ext)"
        let stemBudget = max(1, limit - suffix.utf8.count)
        var truncatedStem = ""
        var usedBytes = 0
        for character in stem {
            let charBytes = String(character).utf8.count
            if usedBytes + charBytes > stemBudget {
                break
            }
            truncatedStem.append(character)
            usedBytes += charBytes
        }
        let result = (truncatedStem.isEmpty ? "chatgpt-download" : truncatedStem) + suffix
        return result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "chatgpt-download" : result
    }

    public static func remoteImageFilename(suggestedFilename: String?, sourceURL: URL, mimeType: String?) -> String {
        imageFilename(
            suggestedFilename: suggestedFilename,
            fallback: sourceURL.lastPathComponent.isEmpty ? "chatgpt-image" : sourceURL.lastPathComponent,
            mimeType: mimeType
        )
    }

    public static func imageFilename(suggestedFilename: String?, fallback: String, mimeType: String?) -> String {
        let rawName = suggestedFilename?.trimmingCharacters(in: .whitespacesAndNewlines)
        var filename = rawName?.isEmpty == false ? rawName! : fallback
        if filename.isEmpty || filename == "/" {
            filename = "chatgpt-image"
        }

        if URL(fileURLWithPath: filename).pathExtension.isEmpty,
           let ext = fileExtension(forMIMEType: mimeType) {
            filename += ".\(ext)"
        }

        return filename
    }

    public static func fileExtension(forMIMEType mimeType: String?) -> String? {
        switch mimeType?.lowercased() {
        case "image/png":
            return "png"
        case "image/jpeg", "image/jpg":
            return "jpg"
        case "image/webp":
            return "webp"
        case "image/gif":
            return "gif"
        case "image/svg+xml":
            return "svg"
        case "image/avif":
            return "avif"
        case "image/heic":
            return "heic"
        default:
            return nil
        }
    }
}
