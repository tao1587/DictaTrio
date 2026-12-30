import Foundation
import AppKit
import SwiftUI

enum DictationHotkey: String, CaseIterable, Codable, Identifiable {
    case rightOption
    case rightCommand
    case fnKey
    case optionSpace

    var id: String { rawValue }

    var title: String {
        switch self {
        case .rightOption: "右 Option (右 ⌥)"
        case .rightCommand: "右 Command (右 ⌘)"
        case .fnKey: "Fn / 地球键"
        case .optionSpace: "Option + Space (⌥ Space)"
        }
    }

    var shortTitle: String {
        switch self {
        case .rightOption: "右 ⌥"
        case .rightCommand: "右 ⌘"
        case .fnKey: "Fn"
        case .optionSpace: "⌥ Space"
        }
    }

    var isModifierOnly: Bool {
        switch self {
        case .rightOption, .rightCommand, .fnKey: true
        case .optionSpace: false
        }
    }
}

enum DictationTriggerStyle: String, CaseIterable, Codable, Identifiable {
    case hybrid
    case pushToTalk
    case toggle

    var id: String { rawValue }

    var title: String {
        switch self {
        case .hybrid: "智能混合：按住即说，轻点锁定免提"
        case .pushToTalk: "按住说话，松手上屏"
        case .toggle: "按一下开始，再按一下上屏"
        }
    }

    var shortTitle: String {
        switch self {
        case .hybrid: "按住说话 · 轻点免提"
        case .pushToTalk: "按住说话"
        case .toggle: "单击启停"
        }
    }
}

enum DictationEditHotkey: String, CaseIterable, Codable, Identifiable {
    case none, controlOptionSpace, controlShiftR, optionSpace, rightCommand

    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: "关闭"
        case .controlOptionSpace: "⌃ ⌥ Space"
        case .controlShiftR: "⌃ ⇧ R"
        case .optionSpace: "⌥ Space"
        case .rightCommand: "右 ⌘"
        }
    }

    func conflicts(with primary: DictationHotkey) -> Bool { rawValue == primary.rawValue }
}

enum DictationContextPolishMode: String, CaseIterable, Codable, Identifiable {
    case off, smartByApp, always

    var id: String { rawValue }
    var title: String {
        switch self {
        case .off: "关闭"
        case .smartByApp: "按应用自动调整语气和排版"
        case .always: "始终润色"
        }
    }
}

enum DictationHUDPosition: String, CaseIterable, Codable, Identifiable {
    case nearCursor, bottomCenter

    var id: String { rawValue }
    var title: String { self == .nearCursor ? "输入光标附近" : "屏幕底部居中" }
}

enum DictationTranscriptionMode: String, CaseIterable, Codable, Identifiable {
    case smart
    case verbatim

    var id: String { rawValue }

    var title: String {
        switch self {
        case .smart: "智能润色 (SMART) · 去口水词/自动标点"
        case .verbatim: "逐字原样 (VERBATIM) · 极致低延迟"
        }
    }

    var shortTitle: String {
        switch self {
        case .smart: "SMART"
        case .verbatim: "VERBATIM"
        }
    }

    var apiValue: String {
        switch self {
        case .smart: "SMART"
        case .verbatim: "VERBATIM"
        }
    }
}

enum DictationLanguageHint {
    static let presets: [(id: String, name: String)] = [
        ("", "自动识别（88 种语言，中英混说推荐）"),
        ("zh-CN", "简体中文 (zh-CN)"),
        ("zh-TW", "繁體中文 (zh-TW)"),
        ("en-US", "English - US (en-US)"),
        ("ja-JP", "日本語 (ja-JP)"),
        ("ko-KR", "한국어 (ko-KR)")
    ]
}

/// Dictation is a keyboard tool. Only the other two modes own a live session.
enum AppMode: String, CaseIterable, Identifiable {
    case dictation, translate, conversation

    var id: Self { self }
    var title: String {
        switch self {
        case .dictation: "Typeless 语音输入"
        case .translate: "实时翻译"
        case .conversation: "Live 对话"
        }
    }
    var symbol: String {
        switch self {
        case .dictation: "mic.fill"
        case .translate: "captions.bubble.fill"
        case .conversation: "waveform"
        }
    }
    var liveMode: LiveSessionMode? {
        switch self {
        case .dictation: nil
        case .translate: .translate
        case .conversation: .conversation
        }
    }
}

enum LiveSessionMode: String, CaseIterable, Codable, Identifiable {
    case translate
    case conversation

    var id: String { rawValue }

    var title: String {
        switch self {
        case .translate: "实时翻译"
        case .conversation: "Live 对话"
        }
    }

    var shortTitle: String {
        switch self {
        case .translate: "翻译"
        case .conversation: "对话"
        }
    }

    var defaultModelID: String {
        switch self {
        case .translate: "gemini-4-live-translate"
        case .conversation: "gemini-4-live"
        }
    }

    var fallbackModelIDs: [String] {
        switch self {
        case .translate: ["gemini-3.5-live-translate-preview"]
        case .conversation: ["gemini-live-1", "gemini-3.8-live", "gemini-2.5-flash-native-audio-preview-12-2025"]
        }
    }

    var presetModels: [String] {
        [defaultModelID] + fallbackModelIDs
    }
}

enum SubtitleDisplayMode: String, CaseIterable, Codable, Identifiable {
    case bilingual
    case translatedOnly
    case originalOnly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .bilingual: "双语字幕"
        case .translatedOnly: "仅译文"
        case .originalOnly: "仅原文"
        }
    }

    var shortTitle: String {
        switch self {
        case .bilingual: "双语"
        case .translatedOnly: "译文"
        case .originalOnly: "原文"
        }
    }

    var next: SubtitleDisplayMode {
        switch self {
        case .bilingual: .translatedOnly
        case .translatedOnly: .originalOnly
        case .originalOnly: .bilingual
        }
    }
}

enum LiveThinkingLevel: String, CaseIterable, Codable, Identifiable {
    case minimal
    case low
    case medium
    case high

    var id: String { rawValue }

    var title: String {
        switch self {
        case .minimal: "极速默认 (Minimal)"
        case .low: "轻度思考 (Low)"
        case .medium: "中度思考 (Medium)"
        case .high: "深度思考 (High)"
        }
    }

    nonisolated var apiValue: String? {
        switch self {
        case .minimal: nil
        case .low: "LOW"
        case .medium: "MEDIUM"
        case .high: "HIGH"
        }
    }
}

enum AudioSource: String, CaseIterable, Codable, Identifiable {
    case screen
    case microphone
    case both

    var id: String { rawValue }

    var title: String {
        switch self {
        case .screen: "系统音频"
        case .microphone: "麦克风"
        case .both: "系统 + 麦克风"
        }
    }
}

enum AIProvider: String, CaseIterable, Codable, Identifiable {
    case gemini

    var id: String { rawValue }
    var title: String {
        switch self {
        case .gemini: return "Google Gemini 4 Live"
        }
    }
}

struct LivePresetVoice: Identifiable, Hashable {
    let id: String
    let label: String

    static let featured: [LivePresetVoice] = [
        .init(id: "Kore", label: "Kore (清晰女声)"),
        .init(id: "Aoede", label: "Aoede (自然女声)"),
        .init(id: "Zephyr", label: "Zephyr (明快女声)"),
        .init(id: "Leda", label: "Leda (柔和女声)"),
        .init(id: "Puck", label: "Puck (活泼男声)"),
        .init(id: "Charon", label: "Charon (沉稳男声)"),
        .init(id: "Fenrir", label: "Fenrir (磁性男声)"),
        .init(id: "Orus", label: "Orus (专业男声)")
    ]
}

struct TranslationLanguage: Identifiable, Hashable {
    let id: String
    let name: String
    let shortName: String

    init(id: String, name: String, shortName: String? = nil) {
        self.id = id
        self.name = name
        self.shortName = shortName ?? name
    }
}

extension TranslationLanguage {
    /// Official Gemini Live Translate BCP-47 language codes (Simplified Chinese is `zh-Hans`, Traditional is `zh-Hant`).
    static let featured: [TranslationLanguage] = [
        .init(id: "zh-Hans", name: "简体中文 (zh-Hans)", shortName: "简中"),
        .init(id: "zh-Hant", name: "繁體中文 (zh-Hant)", shortName: "繁中"),
        .init(id: "en", name: "English (en)", shortName: "EN"),
        .init(id: "ja", name: "日本語 (ja)", shortName: "日语"),
        .init(id: "ko", name: "한국어 (ko)", shortName: "韩语")
    ]

    static let all: [TranslationLanguage] = featured + [
        .init(id: "es", name: "Spanish (es)", shortName: "ES"),
        .init(id: "fr", name: "French (fr)", shortName: "FR"),
        .init(id: "de", name: "German (de)", shortName: "DE"),
        .init(id: "ru", name: "Russian (ru)", shortName: "RU"),
        .init(id: "pt-BR", name: "Portuguese - Brazil (pt-BR)", shortName: "PT-BR"),
        .init(id: "pt-PT", name: "Portuguese - Portugal (pt-PT)", shortName: "PT-PT"),
        .init(id: "it", name: "Italian (it)", shortName: "IT"),
        .init(id: "vi", name: "Vietnamese (vi)", shortName: "VI"),
        .init(id: "th", name: "Thai (th)", shortName: "TH"),
        .init(id: "id", name: "Indonesian (id)", shortName: "ID"),
        .init(id: "ms", name: "Malay (ms)", shortName: "MS"),
        .init(id: "ar", name: "Arabic (ar)", shortName: "AR"),
        .init(id: "hi", name: "Hindi (hi)", shortName: "HI"),
        .init(id: "nl", name: "Dutch (nl)", shortName: "NL"),
        .init(id: "pl", name: "Polish (pl)", shortName: "PL"),
        .init(id: "tr", name: "Turkish (tr)", shortName: "TR"),
        .init(id: "uk", name: "Ukrainian (uk)", shortName: "UK"),
        .init(id: "sv", name: "Swedish (sv)", shortName: "SV"),
        .init(id: "no", name: "Norwegian (no)", shortName: "NO"),
        .init(id: "da", name: "Danish (da)", shortName: "DA"),
        .init(id: "fi", name: "Finnish (fi)", shortName: "FI"),
        .init(id: "cs", name: "Czech (cs)", shortName: "CS"),
        .init(id: "el", name: "Greek (el)", shortName: "EL"),
        .init(id: "he", name: "Hebrew (he)", shortName: "HE"),
        .init(id: "hu", name: "Hungarian (hu)", shortName: "HU"),
        .init(id: "ro", name: "Romanian (ro)", shortName: "RO"),
        .init(id: "fil", name: "Filipino (fil)", shortName: "FIL"),
        .init(id: "af", name: "Afrikaans (af)", shortName: "AF"),
        .init(id: "sq", name: "Albanian (sq)", shortName: "SQ"),
        .init(id: "am", name: "Amharic (am)", shortName: "AM"),
        .init(id: "hy", name: "Armenian (hy)", shortName: "HY"),
        .init(id: "az", name: "Azerbaijani (az)", shortName: "AZ"),
        .init(id: "eu", name: "Basque (eu)", shortName: "EU"),
        .init(id: "be", name: "Belarusian (be)", shortName: "BE"),
        .init(id: "bn", name: "Bengali (bn)", shortName: "BN"),
        .init(id: "bg", name: "Bulgarian (bg)", shortName: "BG"),
        .init(id: "ca", name: "Catalan (ca)", shortName: "CA"),
        .init(id: "hr", name: "Croatian (hr)", shortName: "HR"),
        .init(id: "et", name: "Estonian (et)", shortName: "ET"),
        .init(id: "gl", name: "Galician (gl)", shortName: "GL"),
        .init(id: "ka", name: "Georgian (ka)", shortName: "KA"),
        .init(id: "gu", name: "Gujarati (gu)", shortName: "GU"),
        .init(id: "ha", name: "Hausa (ha)", shortName: "HA"),
        .init(id: "is", name: "Icelandic (is)", shortName: "IS"),
        .init(id: "jv", name: "Javanese (jv)", shortName: "JV"),
        .init(id: "kn", name: "Kannada (kn)", shortName: "KN"),
        .init(id: "kk", name: "Kazakh (kk)", shortName: "KK"),
        .init(id: "km", name: "Khmer (km)", shortName: "KM"),
        .init(id: "lo", name: "Lao (lo)", shortName: "LO"),
        .init(id: "lv", name: "Latvian (lv)", shortName: "LV"),
        .init(id: "lt", name: "Lithuanian (lt)", shortName: "LT"),
        .init(id: "mk", name: "Macedonian (mk)", shortName: "MK"),
        .init(id: "ml", name: "Malayalam (ml)", shortName: "ML"),
        .init(id: "mr", name: "Marathi (mr)", shortName: "MR"),
        .init(id: "mn", name: "Mongolian (mn)", shortName: "MN"),
        .init(id: "my", name: "Myanmar (my)", shortName: "MY"),
        .init(id: "ne", name: "Nepali (ne)", shortName: "NE"),
        .init(id: "fa", name: "Persian (fa)", shortName: "FA"),
        .init(id: "pa", name: "Punjabi (pa)", shortName: "PA"),
        .init(id: "sr", name: "Serbian (sr)", shortName: "SR"),
        .init(id: "si", name: "Sinhala (si)", shortName: "SI"),
        .init(id: "sk", name: "Slovak (sk)", shortName: "SK"),
        .init(id: "sl", name: "Slovenian (sl)", shortName: "SL"),
        .init(id: "su", name: "Sundanese (su)", shortName: "SU"),
        .init(id: "sw", name: "Swahili (sw)", shortName: "SW"),
        .init(id: "ta", name: "Tamil (ta)", shortName: "TA"),
        .init(id: "te", name: "Telugu (te)", shortName: "TE"),
        .init(id: "ur", name: "Urdu (ur)", shortName: "UR"),
        .init(id: "uz", name: "Uzbek (uz)", shortName: "UZ"),
        .init(id: "zu", name: "Zulu (zu)", shortName: "ZU")
    ]

    nonisolated static func normalizeCode(_ code: String) -> String {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        switch trimmed.lowercased() {
        case "zh", "zh-cn", "zh-sg", "zh_cn", "zh-hans", "zh-hans-cn", "zh-hans-us":
            return "zh-Hans"
        case "zh-tw", "zh-hk", "zh-mo", "zh_tw", "zh-hant", "zh-hant-tw", "zh-hant-us":
            return "zh-Hant"
        case "pt":
            return "pt-BR"
        case "tl":
            return "fil"
        default:
            return trimmed.isEmpty ? "zh-Hans" : trimmed
        }
    }

    static func name(for code: String) -> String {
        let norm = normalizeCode(code)
        return all.first { $0.id == norm }?.name ?? norm
    }

    static func shortName(for code: String) -> String {
        let norm = normalizeCode(code)
        return all.first { $0.id == norm }?.shortName ?? norm
    }
}

enum SubtitleFontName: String, CaseIterable, Codable, Identifiable {
    case system = "System"
    case pingFang = "PingFang SC"
    case helveticaNeue = "Helvetica Neue"
    case avenir = "Avenir"
    case georgia = "Georgia"
    case futura = "Futura"
    case palatino = "Palatino"
    case menlo = "Menlo"
    case courierNew = "Courier New"
    case timesNewRoman = "Times New Roman"
    case arial = "Arial"

    var id: String { rawValue }
    var displayName: String { rawValue }

    func nsFont(size: CGFloat, bold: Bool, italic: Bool) -> NSFont {
        if self == .system {
            let weight: NSFont.Weight = bold ? .bold : .regular
            let base = NSFont.systemFont(ofSize: size, weight: weight)
            if italic {
                return NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask)
            }
            return base
        }

        var traits: NSFontTraitMask = []
        if bold { traits.insert(.boldFontMask) }
        if italic { traits.insert(.italicFontMask) }

        if let font = NSFontManager.shared.font(withFamily: rawValue, traits: traits, weight: bold ? 9 : 5, size: size) {
            return font
        }
        return NSFont.systemFont(ofSize: size, weight: bold ? .bold : .regular)
    }
}

struct SubtitleColor: Codable, Equatable, Hashable {
    var red: Double
    var green: Double
    var blue: Double
    var alpha: Double

    static let white = SubtitleColor(red: 1, green: 1, blue: 1, alpha: 1)
    static let softWhite = SubtitleColor(red: 0.86, green: 0.90, blue: 0.95, alpha: 0.88)
    static let black = SubtitleColor(red: 0.08, green: 0.09, blue: 0.12, alpha: 1)
    static let yellow = SubtitleColor(red: 1, green: 0.95, blue: 0.35, alpha: 1)
    static let cyan = SubtitleColor(red: 0.4, green: 0.92, blue: 1, alpha: 1)
    static let green = SubtitleColor(red: 0.3, green: 1, blue: 0.5, alpha: 1)
    static let orange = SubtitleColor(red: 1, green: 0.65, blue: 0.15, alpha: 1)
    static let pink = SubtitleColor(red: 1, green: 0.5, blue: 0.78, alpha: 1)

    var nsColor: NSColor {
        NSColor(red: red, green: green, blue: blue, alpha: alpha)
    }

    var swiftUIColor: Color {
        Color(red: red, green: green, blue: blue, opacity: alpha)
    }

    static let presets: [(name: String, color: SubtitleColor)] = [
        ("White", .white),
        ("Soft White", .softWhite),
        ("Black", .black),
        ("Yellow", .yellow),
        ("Cyan", .cyan),
        ("Green", .green),
        ("Orange", .orange),
        ("Pink", .pink),
    ]
}

struct AppSettings: Codable, Equatable {
    var activeProvider: AIProvider = .gemini
    var apiKey = ""

    // Mode & Models
    var sessionMode: LiveSessionMode = .translate
    private var isDictationMode = true
    var autoStartTranslation = false
    var autoStartConversation = false
    var dictationAcrossModes = false

    var appMode: AppMode {
        get { isDictationMode ? .dictation : (sessionMode == .translate ? .translate : .conversation) }
        set {
            isDictationMode = newValue == .dictation
            if let live = newValue.liveMode { sessionMode = live }
        }
    }

    var shouldAutoStart: Bool {
        switch appMode {
        case .dictation: false
        case .translate: autoStartTranslation
        case .conversation: autoStartConversation
        }
    }

    var monitorsDictation: Bool {
        dictationEnabled && (isDictationMode || dictationAcrossModes)
    }
    var translateModelID: String = LiveSessionMode.translate.defaultModelID
    var liveChatModelID: String = LiveSessionMode.conversation.defaultModelID

    // Translate Mode — default Simplified Chinese (`zh-Hans`)
    var targetLanguageCode: String = "zh-Hans"
    var userPrompt = "Translate incoming speech naturally into fluent subtitles. Keep technical terms, code identifiers, and product/person names accurate."
    var filterFillerWords: Bool = true
    var audioSource: AudioSource = .screen
    var echoTargetLanguage = false
    var translateVoiceName: String = ""

    // Bilingual & Floating Subtitle Box
    var subtitleDisplayMode: SubtitleDisplayMode = .bilingual
    var visibleSubtitleLines: Int = 1 // Default 1 line (1 bilingual EN+ZH cue visible; scroll up for full history)
    var smoothSubtitlePacing: Bool = true // Smooth steady reveal pacing + clause splitting to reduce visual jitter
    var autoHideOnSilence: Bool = true // Automatically hide subtitle box when no audio is detected
    var autoHideSilenceSeconds: Double = 15
    var originalSubtitleColor: SubtitleColor = .softWhite
    var originalFontScale: Double = 0.74
    var subtitleCentered: Bool = true
    var alwaysOnTop: Bool = true
    var edgeSnapEnabled: Bool = true
    var clickThroughOverlay: Bool = false

    // Live Conversation Mode
    var liveChatAudioSource: AudioSource = .microphone
    var liveChatVoiceName: String = "Kore"
    var liveChatThinkingLevel: LiveThinkingLevel = .minimal
    var liveChatSystemPrompt = "You are a helpful, concise real-time voice and screen assistant powered by Gemini 4 Live. Respond naturally in the user's language. When screen video or audio is shared, directly help explain or discuss what is playing."
    var liveChatEnableGoogleSearch: Bool = false
    var liveChatShareScreenVideo: Bool = false
    var liveChatMuted: Bool = false

    // Shared Audio & Window
    var selectedMicrophoneDeviceUID: String? = nil
    var backgroundOpacity = 0.80
    var liveChatBackgroundOpacity = 0.80
    var subtitleScreenFrame: SubtitleScreenFrame?

    // Audio Player (Translate mode defaults muted so original video audio isn't talked over)
    var audioPlayerVolume: Double = 1.0
    var audioPlayerMuted: Bool = true

    // Subtitle styling
    var subtitleFontSize: Double = 22
    var subtitleFontName: SubtitleFontName = .system
    var subtitleIsBold: Bool = true
    var subtitleIsItalic: Bool = false
    var subtitleIsUnderline: Bool = false
    var subtitleColor: SubtitleColor = .white

    // Fast Voice Dictation (gemini-transcribe-live-1 -> active input window)
    var dictationEnabled: Bool = true
    var dictationModelID: String = "gemini-transcribe-live-1"
    var dictationHotkey: DictationHotkey = .rightOption
    var dictationTriggerStyle: DictationTriggerStyle = .hybrid
    var dictationEditHotkey: DictationEditHotkey = .controlOptionSpace
    var dictationTemporaryInputSource = false
    var dictationContextPolishMode: DictationContextPolishMode = .smartByApp
    var dictationOutputLanguage = ""
    var dictationHUDPosition: DictationHUDPosition = .nearCursor
    var dictationPrewarmConnection = true
    var dictationTypelessMigratedV1 = true
    var dictationMode: DictationTranscriptionMode = .smart
    var dictationLanguageHint: String = ""
    var dictationCustomVocabulary: String = ""
    var dictationAutoPaste = true
    var dictationRestoreClipboard: Bool = true
    var dictationPlaySoundEffects: Bool = true
    var dictationOnDevicePreview: Bool = true
    var dictationLocalFastMode: Bool = false

    static let dictationPresetModels: [String] = [
        "gemini-transcribe-live-1",
        "gemini-3.5-transcribe-live"
    ]

    static let dictationOutputLanguages = ["", "简体中文", "English", "日本語", "繁體中文", "한국어"]

    var dictationVocabularyList: [String] {
        DictionaryRuleParser.cached(dictationCustomVocabulary).vocabularyTerms
    }

    var effectiveEditHotkey: DictationEditHotkey {
        guard !dictationEditHotkey.conflicts(with: dictationHotkey) else { return .none }
        return dictationEditHotkey.resolvingConflicts(with: GlobalHotkeyManager.systemChords)
    }

    var effectiveAudioSource: AudioSource {
        sessionMode == .translate ? audioSource : liveChatAudioSource
    }

    var effectiveOutputMuted: Bool {
        sessionMode == .translate ? audioPlayerMuted : liveChatMuted
    }

    var selectedModelID: String {
        let raw = sessionMode == .translate ? translateModelID : liveChatModelID
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? sessionMode.defaultModelID : trimmed
    }

    /// Computes clean subtitle window height for `visibleSubtitleLines` cues.
    func recommendedTranslateWindowHeight() -> CGFloat {
        let lines = max(1, min(10, visibleSubtitleLines))
        let primaryLineH = CGFloat(subtitleFontSize) * 1.42
        let originalLineH = max(14, CGFloat(subtitleFontSize * originalFontScale)) * 1.38
        let perCueHeight: CGFloat
        switch subtitleDisplayMode {
        case .bilingual:
            perCueHeight = originalLineH + primaryLineH + 14
        case .translatedOnly, .originalOnly:
            perCueHeight = primaryLineH + 12
        }
        let chromeAndPadding: CGFloat = 46
        return max(92, chromeAndPadding + CGFloat(lines) * perCueHeight)
    }

    func requiresSessionRestart(comparedTo other: AppSettings) -> Bool {
        if activeProvider != other.activeProvider
            || apiKey != other.apiKey
            || sessionMode != other.sessionMode
            || selectedMicrophoneDeviceUID != other.selectedMicrophoneDeviceUID {
            return true
        }

        switch sessionMode {
        case .translate:
            return translateModelID != other.translateModelID
                || targetLanguageCode != other.targetLanguageCode
                || userPrompt != other.userPrompt
                || filterFillerWords != other.filterFillerWords
                || audioSource != other.audioSource
                || echoTargetLanguage != other.echoTargetLanguage
                || translateVoiceName != other.translateVoiceName
        case .conversation:
            return liveChatModelID != other.liveChatModelID
                || liveChatAudioSource != other.liveChatAudioSource
                || liveChatVoiceName != other.liveChatVoiceName
                || liveChatThinkingLevel != other.liveChatThinkingLevel
                || liveChatSystemPrompt != other.liveChatSystemPrompt
                || liveChatEnableGoogleSearch != other.liveChatEnableGoogleSearch
                || liveChatShareScreenVideo != other.liveChatShareScreenVideo
        }
    }

    /// True only when local audio/video capture pipelines must be rebuilt (not just the Gemini WebSocket).
    func requiresCaptureRestart(comparedTo other: AppSettings) -> Bool {
        if sessionMode != other.sessionMode
            || selectedMicrophoneDeviceUID != other.selectedMicrophoneDeviceUID {
            return true
        }
        switch sessionMode {
        case .translate:
            return audioSource != other.audioSource
        case .conversation:
            return liveChatAudioSource != other.liveChatAudioSource
                || liveChatShareScreenVideo != other.liveChatShareScreenVideo
        }
    }

    /// Instant Make-Before-Break for discrete picker switches; short debounce only for free-text typing.
    func restartDebounceMilliseconds(comparedTo other: AppSettings) -> Int {
        if apiKey != other.apiKey || userPrompt != other.userPrompt || liveChatSystemPrompt != other.liveChatSystemPrompt {
            return 250
        }
        return 0
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AppSettings()
        activeProvider = try c.decodeIfPresent(AIProvider.self, forKey: .activeProvider) ?? defaults.activeProvider
        apiKey = try c.decodeIfPresent(String.self, forKey: .apiKey) ?? defaults.apiKey
        sessionMode = try c.decodeIfPresent(LiveSessionMode.self, forKey: .sessionMode) ?? defaults.sessionMode
        // Older versions always selected translation when dictation was enabled.
        // Surface the new practice page once, preserving their previous live configuration.
        let wasDictating = try c.decodeIfPresent(Bool.self, forKey: .dictationEnabled) == true
        isDictationMode = try c.decodeIfPresent(Bool.self, forKey: .isDictationMode)
            ?? (sessionMode == .translate && (wasDictating || !c.contains(.sessionMode)))
        autoStartTranslation = try c.decodeIfPresent(Bool.self, forKey: .autoStartTranslation) ?? false
        autoStartConversation = try c.decodeIfPresent(Bool.self, forKey: .autoStartConversation) ?? false
        dictationAcrossModes = try c.decodeIfPresent(Bool.self, forKey: .dictationAcrossModes) ?? wasDictating
        translateModelID = try c.decodeIfPresent(String.self, forKey: .translateModelID) ?? defaults.translateModelID
        liveChatModelID = try c.decodeIfPresent(String.self, forKey: .liveChatModelID) ?? defaults.liveChatModelID
        let rawLang = try c.decodeIfPresent(String.self, forKey: .targetLanguageCode) ?? defaults.targetLanguageCode
        targetLanguageCode = TranslationLanguage.normalizeCode(rawLang)
        userPrompt = try c.decodeIfPresent(String.self, forKey: .userPrompt) ?? defaults.userPrompt
        filterFillerWords = try c.decodeIfPresent(Bool.self, forKey: .filterFillerWords) ?? defaults.filterFillerWords
        audioSource = try c.decodeIfPresent(AudioSource.self, forKey: .audioSource) ?? defaults.audioSource
        echoTargetLanguage = try c.decodeIfPresent(Bool.self, forKey: .echoTargetLanguage) ?? defaults.echoTargetLanguage
        translateVoiceName = try c.decodeIfPresent(String.self, forKey: .translateVoiceName) ?? defaults.translateVoiceName
        subtitleDisplayMode = try c.decodeIfPresent(SubtitleDisplayMode.self, forKey: .subtitleDisplayMode) ?? defaults.subtitleDisplayMode
        let decodedLines = try c.decodeIfPresent(Int.self, forKey: .visibleSubtitleLines) ?? defaults.visibleSubtitleLines
        visibleSubtitleLines = max(1, min(10, decodedLines))
        smoothSubtitlePacing = try c.decodeIfPresent(Bool.self, forKey: .smoothSubtitlePacing) ?? defaults.smoothSubtitlePacing
        autoHideOnSilence = try c.decodeIfPresent(Bool.self, forKey: .autoHideOnSilence) ?? defaults.autoHideOnSilence
        let decodedSilence = try c.decodeIfPresent(Double.self, forKey: .autoHideSilenceSeconds) ?? defaults.autoHideSilenceSeconds
        autoHideSilenceSeconds = max(5, min(120, decodedSilence))
        originalSubtitleColor = try c.decodeIfPresent(SubtitleColor.self, forKey: .originalSubtitleColor) ?? defaults.originalSubtitleColor
        originalFontScale = try c.decodeIfPresent(Double.self, forKey: .originalFontScale) ?? defaults.originalFontScale
        subtitleCentered = try c.decodeIfPresent(Bool.self, forKey: .subtitleCentered) ?? defaults.subtitleCentered
        alwaysOnTop = try c.decodeIfPresent(Bool.self, forKey: .alwaysOnTop) ?? defaults.alwaysOnTop
        edgeSnapEnabled = try c.decodeIfPresent(Bool.self, forKey: .edgeSnapEnabled) ?? defaults.edgeSnapEnabled
        clickThroughOverlay = try c.decodeIfPresent(Bool.self, forKey: .clickThroughOverlay) ?? defaults.clickThroughOverlay
        liveChatAudioSource = try c.decodeIfPresent(AudioSource.self, forKey: .liveChatAudioSource) ?? defaults.liveChatAudioSource
        liveChatVoiceName = try c.decodeIfPresent(String.self, forKey: .liveChatVoiceName) ?? defaults.liveChatVoiceName
        liveChatThinkingLevel = try c.decodeIfPresent(LiveThinkingLevel.self, forKey: .liveChatThinkingLevel) ?? defaults.liveChatThinkingLevel
        liveChatSystemPrompt = try c.decodeIfPresent(String.self, forKey: .liveChatSystemPrompt) ?? defaults.liveChatSystemPrompt
        liveChatEnableGoogleSearch = try c.decodeIfPresent(Bool.self, forKey: .liveChatEnableGoogleSearch) ?? defaults.liveChatEnableGoogleSearch
        liveChatShareScreenVideo = try c.decodeIfPresent(Bool.self, forKey: .liveChatShareScreenVideo) ?? defaults.liveChatShareScreenVideo
        liveChatMuted = try c.decodeIfPresent(Bool.self, forKey: .liveChatMuted) ?? defaults.liveChatMuted
        selectedMicrophoneDeviceUID = try c.decodeIfPresent(String.self, forKey: .selectedMicrophoneDeviceUID)
        backgroundOpacity = try c.decodeIfPresent(Double.self, forKey: .backgroundOpacity) ?? defaults.backgroundOpacity
        liveChatBackgroundOpacity = try c.decodeIfPresent(Double.self, forKey: .liveChatBackgroundOpacity)
            ?? min(0.95, max(0.72, backgroundOpacity))
        subtitleScreenFrame = try c.decodeIfPresent(SubtitleScreenFrame.self, forKey: .subtitleScreenFrame)
        audioPlayerVolume = try c.decodeIfPresent(Double.self, forKey: .audioPlayerVolume) ?? defaults.audioPlayerVolume
        audioPlayerMuted = try c.decodeIfPresent(Bool.self, forKey: .audioPlayerMuted) ?? defaults.audioPlayerMuted
        subtitleFontSize = try c.decodeIfPresent(Double.self, forKey: .subtitleFontSize) ?? defaults.subtitleFontSize
        subtitleFontName = try c.decodeIfPresent(SubtitleFontName.self, forKey: .subtitleFontName) ?? defaults.subtitleFontName
        subtitleIsBold = try c.decodeIfPresent(Bool.self, forKey: .subtitleIsBold) ?? defaults.subtitleIsBold
        subtitleIsItalic = try c.decodeIfPresent(Bool.self, forKey: .subtitleIsItalic) ?? defaults.subtitleIsItalic
        subtitleIsUnderline = try c.decodeIfPresent(Bool.self, forKey: .subtitleIsUnderline) ?? defaults.subtitleIsUnderline
        subtitleColor = try c.decodeIfPresent(SubtitleColor.self, forKey: .subtitleColor) ?? defaults.subtitleColor
        dictationEnabled = try c.decodeIfPresent(Bool.self, forKey: .dictationEnabled) ?? defaults.dictationEnabled
        dictationModelID = try c.decodeIfPresent(String.self, forKey: .dictationModelID) ?? defaults.dictationModelID
        dictationHotkey = try c.decodeIfPresent(DictationHotkey.self, forKey: .dictationHotkey) ?? defaults.dictationHotkey
        dictationTriggerStyle = try c.decodeIfPresent(DictationTriggerStyle.self, forKey: .dictationTriggerStyle) ?? defaults.dictationTriggerStyle
        dictationEditHotkey = try c.decodeIfPresent(DictationEditHotkey.self, forKey: .dictationEditHotkey) ?? defaults.dictationEditHotkey
        dictationTemporaryInputSource = try c.decodeIfPresent(Bool.self, forKey: .dictationTemporaryInputSource) ?? defaults.dictationTemporaryInputSource
        dictationContextPolishMode = try c.decodeIfPresent(DictationContextPolishMode.self, forKey: .dictationContextPolishMode) ?? defaults.dictationContextPolishMode
        dictationOutputLanguage = try c.decodeIfPresent(String.self, forKey: .dictationOutputLanguage) ?? defaults.dictationOutputLanguage
        dictationHUDPosition = try c.decodeIfPresent(DictationHUDPosition.self, forKey: .dictationHUDPosition) ?? defaults.dictationHUDPosition
        dictationPrewarmConnection = try c.decodeIfPresent(Bool.self, forKey: .dictationPrewarmConnection) ?? defaults.dictationPrewarmConnection
        if try c.decodeIfPresent(Bool.self, forKey: .dictationTypelessMigratedV1) != true {
            dictationTriggerStyle = .hybrid
            dictationHUDPosition = .nearCursor
        }
        dictationTypelessMigratedV1 = true
        dictationMode = try c.decodeIfPresent(DictationTranscriptionMode.self, forKey: .dictationMode) ?? defaults.dictationMode
        dictationLanguageHint = try c.decodeIfPresent(String.self, forKey: .dictationLanguageHint) ?? defaults.dictationLanguageHint
        dictationCustomVocabulary = try c.decodeIfPresent(String.self, forKey: .dictationCustomVocabulary) ?? defaults.dictationCustomVocabulary
        dictationAutoPaste = try c.decodeIfPresent(Bool.self, forKey: .dictationAutoPaste) ?? true
        dictationRestoreClipboard = try c.decodeIfPresent(Bool.self, forKey: .dictationRestoreClipboard) ?? defaults.dictationRestoreClipboard
        dictationPlaySoundEffects = try c.decodeIfPresent(Bool.self, forKey: .dictationPlaySoundEffects) ?? defaults.dictationPlaySoundEffects
        dictationOnDevicePreview = try c.decodeIfPresent(Bool.self, forKey: .dictationOnDevicePreview) ?? defaults.dictationOnDevicePreview
        dictationLocalFastMode = try c.decodeIfPresent(Bool.self, forKey: .dictationLocalFastMode) ?? defaults.dictationLocalFastMode
    }
}

struct SubtitleScreenFrame: Codable, Equatable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double
}
