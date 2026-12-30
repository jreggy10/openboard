import AppKit
import ImageIO

/// A part of a note that folds: a `+++ Title` line, its text, and a closing `+++` line. Linear writes
/// them this way in its exports. Folded, only the title shows.
struct MarkdownSection {
    let index: Int
    /// From the title line up to and with the closing line.
    let range: NSRange
    let header: NSRange
    let closing: NSRange

    /// Whether the caret or selection is past the title, so the section has to show.
    func holds(_ active: NSRange?) -> Bool {
        guard let active else { return false }
        let body = NSRange(location: NSMaxRange(header) + 1, length: max(0, NSMaxRange(range) - NSMaxRange(header) - 1))
        return NSIntersectionRange(active, body).length > 0 || (active.length == 0 && NSLocationInRange(active.location, body))
    }

    /// The sections of `text`, in order. A title without a closing line is plain text, and code
    /// blocks are left alone.
    static func all(in text: NSString) -> [MarkdownSection] {
        guard text.range(of: "+++").location != NSNotFound else { return [] }
        var sections: [MarkdownSection] = []
        var header: NSRange?
        var inFence = false
        text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .byParagraphs) { raw, line, _, _ in
            let trimmed = (raw ?? "").trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```"), !(trimmed.count > 6 && trimmed.hasSuffix("```")) { inFence.toggle() }
            guard !inFence, trimmed.hasPrefix("+++") else { return }
            if trimmed == "+++" {
                if let opened = header {
                    sections.append(MarkdownSection(
                        index: sections.count, range: NSUnionRange(opened, line), header: opened, closing: line
                    ))
                }
                header = nil
            } else if raw?.hasPrefix("+++ ") == true {
                header = line
            }
        }
        return sections
    }

    /// Room for the triangle, and how far a section's title sits in.
    static let indent: CGFloat = 20

    /// Styles the section's own lines: its title, its closing line, and all of it while folded.
    /// Returns false for a line inside an open section, which is styled like any other.
    func styleLine(_ storage: NSTextStorage, line: NSRange, enclosing: NSRange, isOpen: Bool, isActive: Bool) -> Bool {
        if line.location == header.location {
            let marker = NSRange(location: line.location, length: 4)
            storage.addAttribute(.font, value: NSFont.systemFont(ofSize: MarkdownStyler.bodyFont.pointSize, weight: .medium), range: line)
            storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: marker)
            if !isActive {
                let style = NSMutableParagraphStyle()
                style.firstLineHeadIndent = Self.indent
                style.headIndent = Self.indent
                storage.addAttribute(.paragraphStyle, value: style, range: enclosing)
                storage.addAttribute(.markdownHidden, value: true, range: marker)
                storage.addAttributes([.markdownSection: index, .markdownSectionOpen: isOpen], range: line)
            }
            return true
        }
        if !isOpen {
            Self.collapse(storage, line: line, enclosing: enclosing)
            return true
        }
        guard line.location == closing.location else { return false }
        if isActive {
            storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: line)
        } else {
            Self.collapse(storage, line: line, enclosing: enclosing)
        }
        return true
    }

    /// A line that takes no room at all.
    private static func collapse(_ storage: NSTextStorage, line: NSRange, enclosing: NSRange) {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = 0.01
        style.maximumLineHeight = 0.01
        storage.addAttributes([.paragraphStyle: style, .font: NSFont.systemFont(ofSize: 0.1)], range: enclosing)
        if line.length > 0 { storage.addAttribute(.markdownHidden, value: true, range: line) }
    }
}

/// Attached images in a note: `![…](attachments/KEY)` on a line of its own shows as the picture, as
/// wide as the text at most. Images on the web are never loaded.
struct MarkdownImages {
    let folder: URL
    let width: CGFloat
    static let maxHeight: CGFloat = 520
    private static let spacing: CGFloat = 8

    nonisolated private static let line = try! NSRegularExpression(pattern: #"^\s*!\[[^\]\n]*\]\(attachments/([^)\s/]+)\)\s*$"#)

    /// The file a line shows, if it is an image line.
    nonisolated static func key(in raw: String) -> String? {
        let all = NSRange(location: 0, length: (raw as NSString).length)
        guard let match = line.firstMatch(in: raw, range: all) else { return nil }
        let key = (raw as NSString).substring(with: match.range(at: 1))
        return key.hasPrefix(".") ? nil : key
    }

    /// Hides the line's Markdown and makes room for its picture. False when there is nothing to show.
    func styleLine(_ storage: NSTextStorage, raw: String, line: NSRange, enclosing: NSRange) -> Bool {
        guard width > 0, let key = Self.key(in: raw) else { return false }
        let url = folder.appending(path: key)
        guard let image = Self.load(url) else { return false }
        let scale = min(1, width / image.size.width, Self.maxHeight / image.size.height)
        let size = NSSize(width: floor(image.size.width * scale), height: floor(image.size.height * scale))
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = size.height + Self.spacing
        style.maximumLineHeight = size.height + Self.spacing
        storage.addAttribute(.paragraphStyle, value: style, range: enclosing)
        storage.addAttribute(.markdownHidden, value: true, range: line)
        storage.addAttribute(.markdownImage, value: Shown(url: url, image: image, size: size), range: line)
        return true
    }

    final class Shown: NSObject {
        let url: URL
        let image: NSImage
        let size: NSSize

        init(url: URL, image: NSImage, size: NSSize) {
            (self.url, self.image, self.size) = (url, image, size)
        }
    }

    private static let cache: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.countLimit = 24
        return cache
    }()

    /// The picture at its size in points, read no larger than a page shows it.
    private static func load(_ url: URL) -> NSImage? {
        if let cached = cache.object(forKey: url as NSURL) { return cached }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let picture = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 1600,
              ] as CFDictionary)
        else { return nil }
        // A Retina screenshot says so in its resolution: 144 dots per inch is two pixels a point.
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let pixels = max(properties?[kCGImagePropertyPixelWidth] as? CGFloat ?? 0, properties?[kCGImagePropertyPixelHeight] as? CGFloat ?? 0)
        let density = max(1, (properties?[kCGImagePropertyDPIWidth] as? CGFloat ?? 72) / 72)
        let longest = CGFloat(max(picture.width, picture.height))
        let points = max(pixels, longest) / density / longest
        let image = NSImage(cgImage: picture, size: NSSize(width: CGFloat(picture.width) * points, height: CGFloat(picture.height) * points))
        cache.setObject(image, forKey: url as NSURL)
        return image
    }
}

extension NSAttributedString.Key {
    /// The title line of a folding section, by its place in the text, and whether it is open.
    nonisolated static let markdownSection = NSAttributedString.Key("OAMarkdownSection")
    nonisolated static let markdownSectionOpen = NSAttributedString.Key("OAMarkdownSectionOpen")
    /// The picture drawn in place of its line.
    nonisolated static let markdownImage = NSAttributedString.Key("OAMarkdownImage")
}

/// A notes editor as tall as its text has nothing to scroll: the wheel scrolls the page it is on.
final class MarkdownScrollView: NSScrollView {
    var passesScrolling = false

    override func scrollWheel(with event: NSEvent) {
        if passesScrolling { nextResponder?.scrollWheel(with: event) } else { super.scrollWheel(with: event) }
    }
}

extension MarkdownTextView {
    private func lineRect(at character: Int) -> NSRect? {
        guard let layout = layoutManager, let storage = textStorage, character < storage.length else { return nil }
        let glyph = layout.glyphIndexForCharacter(at: character)
        return layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            .offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    /// Where a click folds or unfolds each section: its triangle and title.
    func sectionHeaders() -> [(index: Int, isOpen: Bool, rect: NSRect)] {
        guard let storage = textStorage, storage.length > 0 else { return [] }
        var headers: [(Int, Bool, NSRect)] = []
        storage.enumerateAttribute(.markdownSection, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let index = value as? Int, let rect = lineRect(at: range.location) else { return }
            let isOpen = storage.attribute(.markdownSectionOpen, at: range.location, effectiveRange: nil) as? Bool ?? false
            headers.append((index, isOpen, rect))
        }
        return headers
    }

    func drawSectionMarks() {
        let configuration = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
            .applying(.init(paletteColors: [.secondaryLabelColor]))
        for header in sectionHeaders() {
            let symbol = header.isOpen ? "arrowtriangle.down.fill" : "arrowtriangle.forward.fill"
            let label = header.isOpen ? String(localized: "Fold section") : String(localized: "Unfold section")
            guard let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?.withSymbolConfiguration(configuration) else { continue }
            image.draw(in: NSRect(
                x: header.rect.minX + 2, y: header.rect.midY - image.size.height / 2, width: image.size.width, height: image.size.height
            ), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }

    func images() -> [(url: URL, image: NSImage, rect: NSRect)] {
        guard let storage = textStorage, storage.length > 0 else { return [] }
        var images: [(URL, NSImage, NSRect)] = []
        storage.enumerateAttribute(.markdownImage, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let shown = value as? MarkdownImages.Shown, let line = lineRect(at: range.location) else { return }
            images.append((shown.url, shown.image, NSRect(origin: NSPoint(x: line.minX, y: line.minY + 4), size: shown.size)))
        }
        return images
    }

    func drawImages() {
        for (_, image, rect) in images() {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).addClip()
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    /// Keeps the caret in view in an editor that is as tall as its text, on the page that scrolls it.
    func showCaretInPage() {
        guard (enclosingScrollView as? MarkdownScrollView)?.passesScrolling == true else { return }
        // After SwiftUI has given the editor its new height.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isFocused, let layout = self.layoutManager, let container = self.textContainer,
                  let page = self.enclosingScrollView?.superview?.enclosingScrollView?.documentView
            else { return }
            let glyphs = layout.glyphRange(forCharacterRange: self.selectedRange(), actualCharacterRange: nil)
            let caret = layout.boundingRect(forGlyphRange: glyphs, in: container)
                .offsetBy(dx: self.textContainerOrigin.x, dy: self.textContainerOrigin.y)
            page.scrollToVisible(self.convert(caret, to: page).insetBy(dx: 0, dy: -40))
        }
    }
}
