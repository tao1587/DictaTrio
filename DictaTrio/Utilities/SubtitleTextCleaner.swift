import Foundation

/// Cleans spoken hesitation fillers (uh/um/erm/呃/嗯) and accidental word stutters ("the the", "I I")
/// while preserving real words, names, and technical terms.
nonisolated enum SubtitleTextCleaner {
    private static let englishFillerFinalRegex = try! NSRegularExpression(
        pattern: #"(?i)(?:^|(?<=[\s,;:\-\(]))(?:uh+|um+|erm+|hmm+|hm+|ah+|eh+|mm+|uh-?huh|mm-?hmm|mhm)(?=$|[\s,.;:!?\)])"#,
        options: []
    )

    /// For live unfinished drafts, only strip fillers followed by whitespace or punctuation so partial words like "um..." ("umbrella") are never clipped.
    private static let englishFillerDraftRegex = try! NSRegularExpression(
        pattern: #"(?i)(?:^|(?<=[\s,;:\-\(]))(?:uh+|um+|erm+|hmm+|hm+|ah+|eh+|mm+|uh-?huh|mm-?hmm|mhm)(?=[\s,.;:!?\)])"#,
        options: []
    )

    private static let englishStutterRegex = try! NSRegularExpression(
        pattern: #"(?i)\b([A-Za-z][A-Za-z']{0,15})\s+\1\b"#,
        options: []
    )

    private static let cjkLeadingFillerRegex = try! NSRegularExpression(
        pattern: #"^[呃嗯唔额欸诶]+[，,、\s]*"#,
        options: []
    )

    private static let cjkInlineFillerRegex = try! NSRegularExpression(
        pattern: #"(?<=[，,、。\s])[呃嗯唔额欸诶]+(?=[，,、。！？!?\s]|$)"#,
        options: []
    )

    private static let cjkStutterRegex = try! NSRegularExpression(
        pattern: #"(就是|那个|这个|然后|其实|所以)\s*\1"#,
        options: []
    )

    private static let multiSpaceRegex = try! NSRegularExpression(
        pattern: #"[ \t]{2,}"#,
        options: []
    )

    private static let spaceBeforePunctRegex = try! NSRegularExpression(
        pattern: #"\s+([,.;:!?，。！？；：])"#,
        options: []
    )

    private static let duplicateCommaRegex = try! NSRegularExpression(
        pattern: #"([,，]\s*){2,}"#,
        options: []
    )

    private static let leadingStrayPunctRegex = try! NSRegularExpression(
        pattern: #"^[,，、;；:\-\s]+"#,
        options: []
    )

    private static let postSentenceLowerRegex = try! NSRegularExpression(
        pattern: #"([.!?]\s+)([a-z])"#,
        options: []
    )

    private static let validDoubledEnglishWords: Set<String> = ["had", "that"]

    private final class CleanCache: @unchecked Sendable {
        struct Key: Hashable {
            let text: String
            let isDraft: Bool
        }
        private let lock = NSLock()
        private var storage: [Key: String] = [:]
        private var order: [Key] = []
        private let limit = 24

        func get(_ key: Key) -> String? {
            lock.lock()
            let hit = storage[key]
            lock.unlock()
            return hit
        }

        func set(_ value: String, for key: Key) {
            lock.lock()
            if storage[key] == nil {
                order.append(key)
                if order.count > limit {
                    let evicted = order.removeFirst()
                    storage.removeValue(forKey: evicted)
                }
            }
            storage[key] = value
            lock.unlock()
        }
    }

    private static let cache = CleanCache()

    nonisolated static func clean(_ text: String, isDraft: Bool) -> String {
        guard !text.isEmpty else { return "" }
        let key = CleanCache.Key(text: text, isDraft: isDraft)
        if let cached = cache.get(key) { return cached }
        let cleaned = cleanUncached(text, isDraft: isDraft)
        cache.set(cleaned, for: key)
        return cleaned
    }

    nonisolated static func cleanUncached(_ text: String, isDraft: Bool) -> String {
        var s = text
        guard !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "" }

        let hadLeadingCapital = s.trimmingCharacters(in: .whitespacesAndNewlines).first?.isUppercase == true

        // 1. Remove unambiguous English hesitation sounds (uh, um, erm, hmm, etc.)
        let fillerRegex = isDraft ? englishFillerDraftRegex : englishFillerFinalRegex
        s = replace(fillerRegex, in: s, with: "")

        // 2. Collapse accidental English word stutters ("I I" -> "I", "the the" -> "the", "you're you're" -> "you're")
        s = collapseEnglishStutters(s)

        // 3. Remove unambiguous Chinese hesitation fillers & common verbal stutters
        s = replace(cjkLeadingFillerRegex, in: s, with: "")
        s = replace(cjkInlineFillerRegex, in: s, with: "")
        s = replace(cjkStutterRegex, in: s, with: "$1")

        // 4. Tidy punctuation and spacing left behind by removed fillers
        s = replace(duplicateCommaRegex, in: s, with: "$1")
        s = replace(spaceBeforePunctRegex, in: s, with: "$1")
        s = replace(multiSpaceRegex, in: s, with: " ")
        s = replace(leadingStrayPunctRegex, in: s, with: "")
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)

        // Restore sentence-initial capitalization if a leading "Um, they..." or ". Um uh shout..." left lowercase
        if hadLeadingCapital, let first = s.first, first.isLowercase, first.isASCII {
            s = first.uppercased() + s.dropFirst()
        }
        s = capitalizeAfterSentenceBoundary(s)

        return s
    }

    private nonisolated static func capitalizeAfterSentenceBoundary(_ input: String) -> String {
        var result = input
        let ns = result as NSString
        let matches = postSentenceLowerRegex.matches(in: result, range: NSRange(location: 0, length: ns.length))
        for match in matches.reversed() {
            guard match.numberOfRanges >= 3,
                  let letterRange = Range(match.range(at: 2), in: result) else { continue }
            result.replaceSubrange(letterRange, with: result[letterRange].uppercased())
        }
        return result
    }

    private nonisolated static func collapseEnglishStutters(_ input: String) -> String {
        var result = input
        // Repeat up to 3 passes in case of triple stutter ("the the the")
        for _ in 0..<3 {
            let ns = result as NSString
            let matches = englishStutterRegex.matches(in: result, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { break }

            var changed = false
            for match in matches.reversed() {
                guard match.numberOfRanges >= 2 else { continue }
                let word = ns.substring(with: match.range(at: 1))
                if validDoubledEnglishWords.contains(word.lowercased()) {
                    continue
                }
                if let swiftRange = Range(match.range, in: result) {
                    result.replaceSubrange(swiftRange, with: word)
                    changed = true
                }
            }
            if !changed { break }
        }
        return result
    }

    private nonisolated static func replace(_ regex: NSRegularExpression, in text: String, with template: String) -> String {
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
    }
}
