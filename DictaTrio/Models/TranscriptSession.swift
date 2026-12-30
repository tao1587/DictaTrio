import Foundation

struct TranscriptSession: Identifiable, Codable, Equatable {
    let id: UUID
    let startedAt: Date
    var endedAt: Date?
    let targetLanguage: String
    let audioSource: String
    var sessionMode: LiveSessionMode?
    var lines: [TranscriptLine]

    var effectiveMode: LiveSessionMode {
        sessionMode ?? .translate
    }

    private static let sessionDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    var displayTitle: String {
        Self.sessionDateFormatter.string(from: startedAt)
    }

    var duration: TimeInterval? {
        guard let endedAt else { return nil }
        return endedAt.timeIntervalSince(startedAt)
    }

    var formattedDuration: String {
        guard let duration else { return "In progress…" }
        let minutes = Int(duration) / 60
        let seconds = Int(duration) % 60
        if minutes > 0 {
            return "\(minutes)m \(seconds)s"
        }
        return "\(seconds)s"
    }

    var fullText: String {
        lines.map { line in
            if let original = line.originalText, !original.isEmpty {
                return "\(original)\n\(line.text)"
            } else {
                return line.text
            }
        }.joined(separator: "\n")
    }

    var wordCount: Int {
        lines.reduce(0) { $0 + $1.text.split(separator: " ").count + ($1.originalText?.split(separator: " ").count ?? 0) }
    }

    var shareText: String {
        textForMode(.both)
    }

    func textForMode(_ mode: TranscriptViewMode) -> String {
        let isChat = effectiveMode == .conversation
        let srcLabel = isChat ? "You" : "Original"
        let dstLabel = isChat ? "Gemini" : "Translated"
        let header = """
        Session: \(Self.sessionDateFormatter.string(from: startedAt))
        Mode: \(effectiveMode.title) (\(effectiveMode.defaultModelID))
        Source: \(audioSource)
        Target: \(targetLanguage)
        Duration: \(formattedDuration)
        ----------------------------------------
        """

        let body = lines.map { line in
            let timeStr = line.formattedTime
            switch mode {
            case .both:
                if let original = line.originalText, !original.isEmpty {
                    return "[\(timeStr)]\n\(srcLabel): \(original)\n\(dstLabel): \(line.text)"
                } else {
                    return "[\(timeStr)]\n\(dstLabel): \(line.text)"
                }
            case .original:
                return "[\(timeStr)]\n\(srcLabel): \(line.originalText ?? line.text)"
            case .translated:
                return "[\(timeStr)]\n\(dstLabel): \(line.text)"
            }
        }.joined(separator: "\n\n")

        return "\(header)\n\n\(body)"
    }
}

struct TranscriptLine: Identifiable, Codable, Equatable {
    let id: UUID
    let text: String
    let originalText: String?
    let languageCode: String?
    let timestamp: Date

    init(id: UUID = UUID(), text: String, originalText: String? = nil, languageCode: String?, timestamp: Date = Date()) {
        self.id = id
        self.text = text
        self.originalText = originalText
        self.languageCode = languageCode
        self.timestamp = timestamp
    }

    private static let lineTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeStyle = .medium
        return formatter
    }()

    var formattedTime: String {
        Self.lineTimeFormatter.string(from: timestamp)
    }
}

enum TranscriptViewMode: String, CaseIterable, Identifiable, Codable {
    case both = "Both"
    case original = "Original"
    case translated = "Translated"

    var id: String { rawValue }
}
