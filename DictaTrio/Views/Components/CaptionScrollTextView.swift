import SwiftUI
import AppKit

struct CaptionScrollTextView: NSViewRepresentable {
    let items: [SubtitleRenderItem]
    let settings: AppSettings
    @Binding var isScrolledUp: Bool
    let scrollToBottomTrigger: Int

    struct StyleKey: Equatable {
        let displayMode: SubtitleDisplayMode
        let fontSize: Double
        let fontName: SubtitleFontName
        let isBold: Bool
        let isItalic: Bool
        let isUnderline: Bool
        let subtitleColor: SubtitleColor
        let originalSubtitleColor: SubtitleColor
        let originalFontScale: Double
        let centered: Bool
        let isLowBackdrop: Bool

        init(_ settings: AppSettings) {
            displayMode = settings.subtitleDisplayMode
            fontSize = settings.subtitleFontSize
            fontName = settings.subtitleFontName
            isBold = settings.subtitleIsBold
            isItalic = settings.subtitleIsItalic
            isUnderline = settings.subtitleIsUnderline
            subtitleColor = settings.subtitleColor
            originalSubtitleColor = settings.originalSubtitleColor
            originalFontScale = settings.originalFontScale
            centered = settings.subtitleCentered
            isLowBackdrop = settings.backgroundOpacity < 0.25
        }
    }

    struct ResolvedStyles {
        let displayMode: SubtitleDisplayMode
        let primaryAttrs: [NSAttributedString.Key: Any]
        let primaryDraftAttrs: [NSAttributedString.Key: Any]
        let originalAttrs: [NSAttributedString.Key: Any]
        let newline = NSAttributedString(string: "\n")

        init(key: StyleKey) {
            self.displayMode = key.displayMode
            let alignment: NSTextAlignment = key.centered ? .center : .left
            let isDarkText = (key.subtitleColor.red + key.subtitleColor.green + key.subtitleColor.blue) < 0.9

            let shadow = NSShadow()
            shadow.shadowColor = isDarkText
                ? NSColor.white.withAlphaComponent(key.isLowBackdrop ? 0.92 : 0.35)
                : NSColor.black.withAlphaComponent(key.isLowBackdrop ? 0.95 : 0.75)
            shadow.shadowOffset = key.isLowBackdrop ? .zero : NSSize(width: 0, height: -1)
            shadow.shadowBlurRadius = key.isLowBackdrop ? 3.5 : 2.0

            let primaryFont = key.fontName.nsFont(
                size: CGFloat(key.fontSize),
                bold: key.isBold,
                italic: key.isItalic
            )
            let originalSize = max(12, CGFloat(key.fontSize * key.originalFontScale))
            let originalFont = key.fontName.nsFont(
                size: originalSize,
                bold: key.isLowBackdrop,
                italic: key.isItalic
            )

            let originalParagraph = NSMutableParagraphStyle()
            originalParagraph.alignment = alignment
            originalParagraph.lineSpacing = 2
            originalParagraph.paragraphSpacing = 2

            let translatedParagraph = NSMutableParagraphStyle()
            translatedParagraph.alignment = alignment
            translatedParagraph.lineSpacing = 3
            translatedParagraph.paragraphSpacing = 10

            var primary: [NSAttributedString.Key: Any] = [
                .font: primaryFont,
                .foregroundColor: key.subtitleColor.nsColor,
                .paragraphStyle: translatedParagraph,
                .shadow: shadow
            ]
            if key.isUnderline {
                primary[.underlineStyle] = NSUnderlineStyle.single.rawValue
            }

            var draft = primary
            draft[.foregroundColor] = key.subtitleColor.nsColor.withAlphaComponent(0.90)

            self.primaryAttrs = primary
            self.primaryDraftAttrs = draft
            self.originalAttrs = [
                .font: originalFont,
                .foregroundColor: key.originalSubtitleColor.nsColor,
                .paragraphStyle: originalParagraph,
                .shadow: shadow
            ]
        }

        func append(_ item: SubtitleRenderItem, to result: NSMutableAttributedString, hasPrecedingContent: Bool) -> NSRange {
            let start = result.length
            let orig = item.original?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let trans = item.translated.trimmingCharacters(in: .whitespacesAndNewlines)
            var hasContent = hasPrecedingContent

            switch displayMode {
            case .bilingual:
                if !orig.isEmpty {
                    if hasContent { result.append(newline) }
                    result.append(NSAttributedString(string: orig, attributes: originalAttrs))
                    hasContent = true
                }
                if !trans.isEmpty {
                    if hasContent { result.append(newline) }
                    result.append(NSAttributedString(string: trans, attributes: item.isDraft ? primaryDraftAttrs : primaryAttrs))
                }

            case .translatedOnly:
                if !trans.isEmpty {
                    if hasContent { result.append(newline) }
                    result.append(NSAttributedString(string: trans, attributes: item.isDraft ? primaryDraftAttrs : primaryAttrs))
                }

            case .originalOnly:
                if !orig.isEmpty {
                    if hasContent { result.append(newline) }
                    result.append(NSAttributedString(string: orig, attributes: primaryAttrs))
                }
            }

            return NSRange(location: start, length: result.length - start)
        }
    }

    static func buildAttributedSubtitles(items: [SubtitleRenderItem], settings: AppSettings) -> NSAttributedString {
        let styles = ResolvedStyles(key: StyleKey(settings))
        let result = NSMutableAttributedString()
        for item in items {
            _ = styles.append(item, to: result, hasPrecedingContent: result.length > 0)
        }
        return result
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.appearance = NSAppearance(named: .darkAqua)
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = false
        scrollView.borderType = .noBorder
        scrollView.scrollerStyle = .overlay
        scrollView.verticalScroller?.controlSize = .small
        scrollView.contentView.postsBoundsChangedNotifications = true

        let textView = NSTextView()
        textView.appearance = NSAppearance(named: .darkAqua)
        textView.drawsBackground = false
        textView.isEditable = false
        textView.isSelectable = true
        textView.textContainerInset = NSSize(width: 6, height: 6)
        textView.textContainer?.widthTracksTextView = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.layoutManager?.allowsNonContiguousLayout = true

        scrollView.documentView = textView
        context.coordinator.attach(to: scrollView) { scrolledUp in
            DispatchQueue.main.async {
                if self.isScrolledUp != scrolledUp {
                    self.isScrolledUp = scrolledUp
                }
            }
        }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView else { return }

        if context.coordinator.lastScrollTrigger != scrollToBottomTrigger {
            context.coordinator.lastScrollTrigger = scrollToBottomTrigger
            context.coordinator.userScrolledUp = false
            DispatchQueue.main.async {
                self.isScrolledUp = false
                context.coordinator.scrollToBottom(in: scrollView, animated: true)
            }
        }

        let isPureTransparent = settings.backgroundOpacity <= 0.02
        if scrollView.autohidesScrollers != isPureTransparent {
            scrollView.autohidesScrollers = isPureTransparent
        }

        let styleKey = StyleKey(settings)
        let styleChanged = context.coordinator.lastStyleKey != styleKey
        let itemsChanged = context.coordinator.lastItems != items

        if styleChanged || itemsChanged {
            let shouldFollowBottom = !context.coordinator.userScrolledUp || isNearBottom(scrollView)
            let savedOriginY = scrollView.contentView.bounds.origin.y

            if let textStorage = textView.textStorage {
                context.coordinator.applyUpdate(
                    items: items,
                    styleKey: styleKey,
                    styleChanged: styleChanged,
                    to: textStorage
                )
            }

            if shouldFollowBottom || items.isEmpty {
                context.coordinator.userScrolledUp = false
                DispatchQueue.main.async {
                    if self.isScrolledUp { self.isScrolledUp = false }
                    // Instant pin during continuous streaming eliminates overlapping animation jitter
                    context.coordinator.scrollToBottom(in: scrollView, animated: false)
                }
            } else {
                // Preserve user's exact reading position while scrolling through history
                scrollView.contentView.scroll(to: NSPoint(x: 0, y: savedOriginY))
                scrollView.reflectScrolledClipView(scrollView.contentView)
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    private func isNearBottom(_ scrollView: NSScrollView) -> Bool {
        guard let documentView = scrollView.documentView else { return true }
        let maxY = max(0, documentView.bounds.height - scrollView.contentSize.height)
        let currentY = scrollView.contentView.bounds.origin.y
        return maxY - currentY < 42
    }

    @MainActor
    final class Coordinator {
        var lastItems: [SubtitleRenderItem] = []
        var lastStyleKey: StyleKey?
        var cachedStyles: ResolvedStyles?
        private var itemRanges: [NSRange] = []
        var lastScrollTrigger = 0
        var userScrolledUp = false
        private var isProgrammaticScroll = false
        private var boundsObserver: NSObjectProtocol?
        private weak var observedScrollView: NSScrollView?
        private var onScrolledUpChange: ((Bool) -> Void)?

        func applyUpdate(
            items: [SubtitleRenderItem],
            styleKey: StyleKey,
            styleChanged: Bool,
            to textStorage: NSTextStorage
        ) {
            let styles: ResolvedStyles
            if styleChanged || cachedStyles == nil {
                styles = ResolvedStyles(key: styleKey)
                cachedStyles = styles
                lastStyleKey = styleKey
            } else {
                styles = cachedStyles!
            }

            // Full rebuild on style change, empty transition, or mismatched range table
            if styleChanged || items.isEmpty || lastItems.isEmpty || itemRanges.count != lastItems.count {
                let rebuilt = NSMutableAttributedString()
                var ranges: [NSRange] = []
                ranges.reserveCapacity(items.count)
                for item in items {
                    ranges.append(styles.append(item, to: rebuilt, hasPrecedingContent: rebuilt.length > 0))
                }
                textStorage.beginEditing()
                textStorage.setAttributedString(rebuilt)
                textStorage.endEditing()
                itemRanges = ranges
                lastItems = items
                return
            }

            // Detect front-trim (when captions cap at 500 and drop oldest leading lines)
            var previousItems = lastItems
            var previousRanges = itemRanges
            var frontDeleteLength = 0
            if previousItems.first != items.first, previousItems.count >= 2, items.count >= 2 {
                let maxProbe = min(8, previousItems.count - 1)
                for drop in 1...maxProbe where previousItems[drop] == items[0] {
                    if let firstNonEmpty = (drop..<previousRanges.count).first(where: { previousRanges[$0].length > 0 }) {
                        let startLoc = previousRanges[firstNonEmpty].location
                        // Non-empty item that previously followed earlier content starts with a 1-char "\n"
                        let hadLeadingNewline = startLoc > 0
                        frontDeleteLength = startLoc + (hadLeadingNewline ? 1 : 0)
                        var shifted: [NSRange] = []
                        shifted.reserveCapacity(previousRanges.count - drop)
                        for idx in drop..<previousRanges.count {
                            let r = previousRanges[idx]
                            if idx < firstNonEmpty {
                                shifted.append(NSRange(location: 0, length: 0))
                            } else if idx == firstNonEmpty {
                                shifted.append(NSRange(location: 0, length: max(0, r.length - (hadLeadingNewline ? 1 : 0))))
                            } else {
                                shifted.append(NSRange(location: r.location - frontDeleteLength, length: r.length))
                            }
                        }
                        previousRanges = shifted
                    } else {
                        frontDeleteLength = textStorage.length
                        previousRanges = Array(repeating: NSRange(location: 0, length: 0), count: previousRanges.count - drop)
                    }
                    previousItems.removeFirst(drop)
                    break
                }
            }

            // Compute shared prefix between previousItems and new items
            let sharedLimit = min(previousItems.count, items.count)
            var commonPrefix = 0
            while commonPrefix < sharedLimit && previousItems[commonPrefix] == items[commonPrefix] {
                commonPrefix += 1
            }

            let prefixEnd = commonPrefix > 0
                ? (previousRanges[commonPrefix - 1].location + previousRanges[commonPrefix - 1].length)
                : 0

            let suffix = NSMutableAttributedString()
            var newSuffixRanges: [NSRange] = []
            newSuffixRanges.reserveCapacity(items.count - commonPrefix)
            for idx in commonPrefix..<items.count {
                let localRange = styles.append(
                    items[idx],
                    to: suffix,
                    hasPrecedingContent: (prefixEnd + suffix.length) > 0
                )
                newSuffixRanges.append(NSRange(location: prefixEnd + localRange.location, length: localRange.length))
            }

            textStorage.beginEditing()
            if frontDeleteLength > 0 {
                textStorage.deleteCharacters(in: NSRange(location: 0, length: min(frontDeleteLength, textStorage.length)))
            }
            let tailRange = NSRange(location: prefixEnd, length: max(0, textStorage.length - prefixEnd))
            textStorage.replaceCharacters(in: tailRange, with: suffix)
            textStorage.endEditing()

            previousRanges.removeSubrange(commonPrefix...)
            previousRanges.append(contentsOf: newSuffixRanges)
            itemRanges = previousRanges
            lastItems = items
        }

        func attach(to scrollView: NSScrollView, onScrolledUpChange: @escaping (Bool) -> Void) {
            if let boundsObserver {
                NotificationCenter.default.removeObserver(boundsObserver)
            }
            observedScrollView = scrollView
            self.onScrolledUpChange = onScrolledUpChange
            boundsObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scrollView.contentView,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleBoundsDidChange()
                }
            }
        }

        deinit {
            if let boundsObserver {
                NotificationCenter.default.removeObserver(boundsObserver)
            }
        }

        private func handleBoundsDidChange() {
            guard !isProgrammaticScroll,
                  let scrollView = observedScrollView,
                  let documentView = scrollView.documentView else { return }

            let docHeight = documentView.bounds.height
            let clipHeight = scrollView.contentView.bounds.height
            let maxY = max(0, docHeight - clipHeight)
            guard maxY > 12 else {
                if userScrolledUp {
                    userScrolledUp = false
                    onScrolledUpChange?(false)
                }
                return
            }

            let distanceFromBottom = maxY - scrollView.contentView.bounds.origin.y
            if distanceFromBottom > 36 {
                if !userScrolledUp {
                    userScrolledUp = true
                    onScrolledUpChange?(true)
                }
            } else if distanceFromBottom <= 18 {
                if userScrolledUp {
                    userScrolledUp = false
                    onScrolledUpChange?(false)
                }
            }
        }

        func scrollToBottom(in scrollView: NSScrollView, animated: Bool) {
            guard let documentView = scrollView.documentView else { return }
            let documentHeight = documentView.bounds.height
            let clipHeight = scrollView.contentView.bounds.height
            let maxY = max(0, documentHeight - clipHeight)
            let targetPoint = NSPoint(x: 0, y: maxY)

            isProgrammaticScroll = true
            if animated {
                NSAnimationContext.runAnimationGroup({ context in
                    context.duration = 0.18
                    context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    scrollView.contentView.animator().setBoundsOrigin(targetPoint)
                }, completionHandler: { [weak self] in
                    Task { @MainActor [weak self] in
                        self?.isProgrammaticScroll = false
                    }
                })
            } else {
                scrollView.contentView.setBoundsOrigin(targetPoint)
                isProgrammaticScroll = false
            }
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }
}
