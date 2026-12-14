import SwiftUI
import AppKit

/// Block-level element parsed from a markdown string.
enum MarkdownBlock: Equatable {
    case heading(level: Int, content: String)
    case paragraph(content: String)
    case unorderedList(items: [String])
    case orderedList(items: [String])
    case codeBlock(language: String?, code: String)
    case blockquote(content: String)
    case table(header: [String], alignments: [NSTextAlignment], rows: [[String]])
    case thematicBreak
}

/// Renders markdown in a single NSTextView for full text selection and drag support.
/// Inline formatting (bold, italic, code, links, strikethrough) is handled within each block
/// via NSAttributedString markdown parsing. GitHub-flavored tables render as `NSTextTable`
/// blocks inside the same text view, so they stay selectable with the surrounding text.
struct MarkdownContentView: NSViewRepresentable {
    let content: String
    let baseFont: Font
    private let baseFontSize: CGFloat

    init(_ content: String, font: Font = DesignSystem.Typography.body) {
        self.content = content
        self.baseFont = font
        if font == DesignSystem.Typography.bodyLarge {
            self.baseFontSize = 15
        } else {
            self.baseFontSize = 14
        }
    }

    func makeNSView(context: Context) -> SelfSizingTextView {
        let wrapper = SelfSizingTextView()
        let textView = wrapper.textView
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.isRichText = true
        textView.usesAdaptiveColorMappingForDarkAppearance = true
        textView.textContainerInset = .zero
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        context.coordinator.wrapper = wrapper
        updateContent(wrapper)

        return wrapper
    }

    func updateNSView(_ wrapper: SelfSizingTextView, context: Context) {
        if content != context.coordinator.lastContent {
            context.coordinator.lastContent = content
            updateContent(wrapper)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    final class Coordinator {
        var lastContent: String?
        weak var wrapper: SelfSizingTextView?
    }

    private func updateContent(_ wrapper: SelfSizingTextView) {
        wrapper.textView.textStorage?.setAttributedString(attributedContent())
        wrapper.invalidateIntrinsicContentSize()
    }

    // MARK: - Attributed String Building

    func attributedContent() -> NSAttributedString {
        buildAttributedString(blocks: Self.parse(content))
    }

    private func buildAttributedString(blocks: [MarkdownBlock]) -> NSAttributedString {
        let result = NSMutableAttributedString()

        // Bridge SwiftUI design tokens into appearance-aware NSColors. The
        // `NSColor(_ swiftuiColor:)` initializer preserves the dynamic light/dark
        // resolution of `Color(light:dark:)`.
        let textColor = NSColor(DesignSystem.Colors.textPrimary)
        let secondaryColor = NSColor(DesignSystem.Colors.textSecondary)
        let tertiaryColor = NSColor(DesignSystem.Colors.textTertiary)
        let accentColor = NSColor(DesignSystem.Colors.accent)

        let bodyFont = NSFont.systemFont(ofSize: baseFontSize)
        let bodyParagraphStyle = NSMutableParagraphStyle()
        bodyParagraphStyle.lineSpacing = 4
        bodyParagraphStyle.paragraphSpacing = 10

        for (index, block) in blocks.enumerated() {
            switch block {
            case let .heading(level, text):
                let font: NSFont
                switch level {
                case 1: font = NSFont.systemFont(ofSize: 22, weight: .semibold)
                case 2: font = NSFont.systemFont(ofSize: 17, weight: .semibold)
                case 3: font = NSFont.systemFont(ofSize: 15, weight: .semibold)
                default: font = NSFont.systemFont(ofSize: 14, weight: .semibold)
                }
                let style = NSMutableParagraphStyle()
                style.paragraphSpacing = 6
                if index > 0 { style.paragraphSpacingBefore = level <= 2 ? 12 : 8 }

                let headingStr = inlineAttributedString(text, baseFont: font, color: textColor)
                headingStr.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: headingStr.length))
                result.append(headingStr)
                result.append(NSAttributedString(string: "\n"))

            case let .paragraph(text):
                let paraStr = inlineAttributedString(text, baseFont: bodyFont, color: textColor)
                paraStr.addAttribute(.paragraphStyle, value: bodyParagraphStyle, range: NSRange(location: 0, length: paraStr.length))
                result.append(paraStr)
                result.append(NSAttributedString(string: "\n"))

            case let .unorderedList(items):
                let listStyle = NSMutableParagraphStyle()
                listStyle.lineSpacing = 3
                listStyle.paragraphSpacing = 5
                listStyle.headIndent = 20
                listStyle.firstLineHeadIndent = 4
                listStyle.tabStops = [NSTextTab(textAlignment: .natural, location: 20)]

                for (i, item) in items.enumerated() {
                    let bullet = NSMutableAttributedString(string: "\u{2022}\t", attributes: [
                        .font: bodyFont,
                        .foregroundColor: tertiaryColor,
                        .paragraphStyle: listStyle
                    ])
                    let itemStr = inlineAttributedString(item, baseFont: bodyFont, color: textColor)
                    itemStr.addAttribute(.paragraphStyle, value: listStyle, range: NSRange(location: 0, length: itemStr.length))
                    bullet.append(itemStr)
                    result.append(bullet)
                    if i < items.count - 1 || index < blocks.count - 1 {
                        result.append(NSAttributedString(string: "\n"))
                    }
                }
                if index < blocks.count - 1 {
                    let spacer = NSMutableAttributedString(string: "\n")
                    let spacerStyle = NSMutableParagraphStyle()
                    spacerStyle.paragraphSpacing = 4
                    spacer.addAttribute(.paragraphStyle, value: spacerStyle, range: NSRange(location: 0, length: 1))
                    result.append(spacer)
                }

            case let .orderedList(items):
                let listStyle = NSMutableParagraphStyle()
                listStyle.lineSpacing = 3
                listStyle.paragraphSpacing = 5
                listStyle.headIndent = 28
                listStyle.firstLineHeadIndent = 4
                listStyle.tabStops = [NSTextTab(textAlignment: .natural, location: 28)]

                for (i, item) in items.enumerated() {
                    let marker = NSMutableAttributedString(string: "\(i + 1).\t", attributes: [
                        .font: bodyFont,
                        .foregroundColor: tertiaryColor,
                        .paragraphStyle: listStyle
                    ])
                    let itemStr = inlineAttributedString(item, baseFont: bodyFont, color: textColor)
                    itemStr.addAttribute(.paragraphStyle, value: listStyle, range: NSRange(location: 0, length: itemStr.length))
                    marker.append(itemStr)
                    result.append(marker)
                    if i < items.count - 1 || index < blocks.count - 1 {
                        result.append(NSAttributedString(string: "\n"))
                    }
                }
                if index < blocks.count - 1 {
                    let spacer = NSMutableAttributedString(string: "\n")
                    let spacerStyle = NSMutableParagraphStyle()
                    spacerStyle.paragraphSpacing = 4
                    spacer.addAttribute(.paragraphStyle, value: spacerStyle, range: NSRange(location: 0, length: 1))
                    result.append(spacer)
                }

            case let .codeBlock(_, code):
                let codeFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
                let codeStyle = NSMutableParagraphStyle()
                codeStyle.lineSpacing = 2
                codeStyle.paragraphSpacing = 10

                // Apply the alpha inside a dynamic NSColor provider so the result
                // re-resolves on light/dark flip. We resolve `surfaceElevated` under
                // the supplied appearance, then attach the alpha — this keeps the
                // single source of truth (`DesignSystem.Colors.surfaceElevated`)
                // without snapping to the appearance that was current at first draw.
                let codeBackground = NSColor(name: nil) { appearance in
                    var resolved = NSColor.clear
                    appearance.performAsCurrentDrawingAppearance {
                        resolved = NSColor(DesignSystem.Colors.surfaceElevated)
                    }
                    return resolved.withAlphaComponent(0.7)
                }
                let codeStr = NSMutableAttributedString(string: code, attributes: [
                    .font: codeFont,
                    .foregroundColor: textColor,
                    .paragraphStyle: codeStyle,
                    .backgroundColor: codeBackground
                ])
                result.append(codeStr)
                result.append(NSAttributedString(string: "\n"))

            case let .blockquote(text):
                let quoteStyle = NSMutableParagraphStyle()
                quoteStyle.lineSpacing = 3
                quoteStyle.paragraphSpacing = 10
                quoteStyle.headIndent = 16
                quoteStyle.firstLineHeadIndent = 16

                let bar = NSMutableAttributedString(string: "\u{2503} ", attributes: [
                    .font: bodyFont,
                    .foregroundColor: accentColor.withAlphaComponent(0.4),
                    .paragraphStyle: quoteStyle
                ])
                let quoteStr = inlineAttributedString(text, baseFont: bodyFont, color: secondaryColor)
                quoteStr.addAttribute(.paragraphStyle, value: quoteStyle, range: NSRange(location: 0, length: quoteStr.length))
                bar.append(quoteStr)
                result.append(bar)
                result.append(NSAttributedString(string: "\n"))

            case let .table(header, alignments, rows):
                result.append(tableAttributedString(
                    header: header,
                    alignments: alignments,
                    rows: rows,
                    bodyFont: bodyFont,
                    textColor: textColor,
                    borderColor: tertiaryColor.withAlphaComponent(0.35)
                ))

            case .thematicBreak:
                let hrStyle = NSMutableParagraphStyle()
                hrStyle.paragraphSpacing = 10
                hrStyle.paragraphSpacingBefore = 10
                let hr = NSMutableAttributedString(string: "\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\n", attributes: [
                    .font: NSFont.systemFont(ofSize: 8),
                    .foregroundColor: tertiaryColor.withAlphaComponent(0.4),
                    .paragraphStyle: hrStyle
                ])
                result.append(hr)
            }
        }

        // Trim trailing newline. A trailing table keeps it: the newline terminates
        // its last cell paragraph, and an empty last cell has no other character.
        let endsWithTable: Bool
        if case .table = blocks.last { endsWithTable = true } else { endsWithTable = false }
        if !endsWithTable, result.length > 0, result.string.hasSuffix("\n") {
            result.deleteCharacters(in: NSRange(location: result.length - 1, length: 1))
        }

        return result
    }

    /// Lays out a table as one paragraph per cell, each carrying an
    /// `NSTextTableBlock`, in row-major order as `NSTextTable` requires.
    private func tableAttributedString(
        header: [String],
        alignments: [NSTextAlignment],
        rows: [[String]],
        bodyFont: NSFont,
        textColor: NSColor,
        borderColor: NSColor
    ) -> NSAttributedString {
        let headerFont = NSFont.systemFont(ofSize: bodyFont.pointSize, weight: .semibold)
        let cells = ([header] + rows).enumerated().map { rowIndex, row in
            alignments.indices.map { column -> NSMutableAttributedString in
                let text = column < row.count ? row[column] : ""
                let font = rowIndex == 0 ? headerFont : bodyFont
                let cell = inlineAttributedString(text, baseFont: font, color: textColor)
                cell.append(NSAttributedString(string: "\n", attributes: [
                    .font: font,
                    .foregroundColor: textColor
                ]))
                return cell
            }
        }

        let table = MarkdownTextTable(columns: MarkdownTableColumns(measuring: cells))
        table.setWidth(10, type: .absoluteValueType, for: .margin, edge: .maxY)

        let headerBackground = NSColor(name: nil) { appearance in
            var resolved = NSColor.clear
            appearance.performAsCurrentDrawingAppearance {
                resolved = NSColor(DesignSystem.Colors.surfaceElevated)
            }
            return resolved.withAlphaComponent(0.7)
        }

        let result = NSMutableAttributedString()
        for (rowIndex, row) in cells.enumerated() {
            for (column, cell) in row.enumerated() {
                let block = table.makeCell(row: rowIndex, column: column)
                block.setWidth(6, type: .absoluteValueType, for: .padding, edge: .minY)
                block.setWidth(6, type: .absoluteValueType, for: .padding, edge: .maxY)
                block.setWidth(MarkdownTableColumns.horizontalPadding, type: .absoluteValueType, for: .padding, edge: .minX)
                block.setWidth(MarkdownTableColumns.horizontalPadding, type: .absoluteValueType, for: .padding, edge: .maxX)
                block.setWidth(MarkdownTableColumns.border, type: .absoluteValueType, for: .border)
                block.setBorderColor(borderColor)
                if rowIndex == 0 { block.backgroundColor = headerBackground }

                let style = NSMutableParagraphStyle()
                style.textBlocks = [block]
                style.alignment = alignments[column]
                style.lineSpacing = 2
                cell.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: cell.length))
                result.append(cell)
            }
        }
        return result
    }

    private func inlineAttributedString(_ source: String, baseFont: NSFont, color: NSColor) -> NSMutableAttributedString {
        if let swiftAttr = try? AttributedString(
            markdown: source,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            let nsAttr = NSMutableAttributedString(swiftAttr)
            let fullRange = NSRange(location: 0, length: nsAttr.length)
            nsAttr.enumerateAttributes(in: fullRange) { attrs, range, _ in
                nsAttr.addAttribute(.foregroundColor, value: color, range: range)

                if let existingFont = attrs[.font] as? NSFont {
                    let traits = existingFont.fontDescriptor.symbolicTraits
                    var newFont = baseFont
                    if traits.contains(.bold) && traits.contains(.italic) {
                        newFont = NSFontManager.shared.convert(baseFont, toHaveTrait: [.boldFontMask, .italicFontMask])
                    } else if traits.contains(.bold) {
                        newFont = NSFont.systemFont(ofSize: baseFont.pointSize, weight: .semibold)
                    } else if traits.contains(.italic) {
                        newFont = NSFontManager.shared.convert(baseFont, toHaveTrait: .italicFontMask)
                    }
                    if existingFont.fontDescriptor.symbolicTraits.contains(.monoSpace) {
                        newFont = NSFont.monospacedSystemFont(ofSize: baseFont.pointSize - 1, weight: .regular)
                    }
                    nsAttr.addAttribute(.font, value: newFont, range: range)
                } else {
                    nsAttr.addAttribute(.font, value: baseFont, range: range)
                }
            }
            return nsAttr
        }

        return NSMutableAttributedString(string: source, attributes: [
            .font: baseFont,
            .foregroundColor: color
        ])
    }

    // MARK: - Block Parser

    static func parse(_ content: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        let lines = content.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var index = 0

        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                index += 1
                continue
            }

            if trimmed.hasPrefix("```") {
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var codeLines: [String] = []
                index += 1
                while index < lines.count {
                    if lines[index].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                        index += 1
                        break
                    }
                    codeLines.append(lines[index])
                    index += 1
                }
                blocks.append(.codeBlock(
                    language: lang.isEmpty ? nil : lang,
                    code: codeLines.joined(separator: "\n")
                ))
                continue
            }

            if isThematicBreak(trimmed) {
                blocks.append(.thematicBreak)
                index += 1
                continue
            }

            if let heading = parseHeading(trimmed) {
                blocks.append(heading)
                index += 1
                continue
            }

            if let alignments = tableAlignments(lines, headerAt: index) {
                let header = tableCells(trimmed)
                var rows: [[String]] = []
                index += 2
                while index < lines.count {
                    let l = lines[index].trimmingCharacters(in: .whitespaces)
                    if l.isEmpty || l.hasPrefix("```") || l.hasPrefix(">") ||
                       isThematicBreak(l) || parseHeading(l) != nil ||
                       isUnorderedListItem(l) || isOrderedListItem(l) {
                        break
                    }
                    rows.append(tableCells(l))
                    index += 1
                }
                blocks.append(.table(header: header, alignments: alignments, rows: rows))
                continue
            }

            if isUnorderedListItem(trimmed) {
                var items: [String] = []
                while index < lines.count {
                    let l = lines[index].trimmingCharacters(in: .whitespaces)
                    if isUnorderedListItem(l) {
                        items.append(String(l.dropFirst(2)))
                        index += 1
                    } else if l.isEmpty || tableAlignments(lines, headerAt: index) != nil {
                        break
                    } else {
                        if !items.isEmpty {
                            items[items.count - 1] += " " + l
                        }
                        index += 1
                    }
                }
                blocks.append(.unorderedList(items: items))
                continue
            }

            if isOrderedListItem(trimmed) {
                var items: [String] = []
                while index < lines.count {
                    let l = lines[index].trimmingCharacters(in: .whitespaces)
                    if isOrderedListItem(l) {
                        items.append(stripOrderedMarker(l))
                        index += 1
                    } else if l.isEmpty || tableAlignments(lines, headerAt: index) != nil {
                        break
                    } else {
                        if !items.isEmpty {
                            items[items.count - 1] += " " + l
                        }
                        index += 1
                    }
                }
                blocks.append(.orderedList(items: items))
                continue
            }

            if trimmed.hasPrefix(">") {
                var quoteLines: [String] = []
                while index < lines.count {
                    let l = lines[index].trimmingCharacters(in: .whitespaces)
                    guard l.hasPrefix(">") else { break }
                    let dropCount = l.hasPrefix("> ") ? 2 : 1
                    quoteLines.append(String(l.dropFirst(dropCount)))
                    index += 1
                }
                blocks.append(.blockquote(content: quoteLines.joined(separator: "\n")))
                continue
            }

            var paraLines: [String] = []
            while index < lines.count {
                let t = lines[index].trimmingCharacters(in: .whitespaces)
                if t.isEmpty || t.hasPrefix("```") || isThematicBreak(t) ||
                   parseHeading(t) != nil || isUnorderedListItem(t) ||
                   isOrderedListItem(t) || t.hasPrefix(">") ||
                   tableAlignments(lines, headerAt: index) != nil {
                    break
                }
                paraLines.append(t)
                index += 1
            }
            if !paraLines.isEmpty {
                blocks.append(.paragraph(content: paraLines.joined(separator: " ")))
            }
        }

        return blocks
    }

    /// Returns the column alignments when `lines[headerAt]` starts a GitHub-flavored
    /// table: a row containing a pipe followed by a delimiter row such as
    /// `| :--- | :---: | ---: |` with the same number of cells.
    private static func tableAlignments(_ lines: [String], headerAt index: Int) -> [NSTextAlignment]? {
        guard index + 1 < lines.count else { return nil }
        let headerLine = lines[index].trimmingCharacters(in: .whitespaces)
        let delimiterLine = lines[index + 1].trimmingCharacters(in: .whitespaces)
        guard headerLine.contains("|"), delimiterLine.contains("|") else { return nil }

        let delimiters = tableCells(delimiterLine)
        guard !delimiters.isEmpty,
              delimiters.count == tableCells(headerLine).count else { return nil }

        var alignments: [NSTextAlignment] = []
        for cell in delimiters {
            let leading = cell.hasPrefix(":")
            let trailing = cell.hasSuffix(":")
            let dashes = cell.dropFirst(leading ? 1 : 0).dropLast(trailing ? 1 : 0)
            guard !dashes.isEmpty, dashes.allSatisfy({ $0 == "-" }) else { return nil }
            switch (leading, trailing) {
            case (true, true): alignments.append(.center)
            case (false, true): alignments.append(.right)
            default: alignments.append(.natural)
            }
        }
        return alignments
    }

    /// Splits a table row into trimmed cells. Leading and trailing pipes are optional,
    /// and `\|` is a literal pipe inside a cell.
    private static func tableCells(_ line: String) -> [String] {
        var cells: [String] = []
        var current = ""
        var escaped = false
        for char in line.trimmingCharacters(in: .whitespaces) {
            if escaped {
                if char != "|" { current.append("\\") }
                current.append(char)
                escaped = false
            } else if char == "\\" {
                escaped = true
            } else if char == "|" {
                cells.append(current)
                current = ""
            } else {
                current.append(char)
            }
        }
        if escaped { current.append("\\") }
        cells.append(current)

        let trimmedLine = line.trimmingCharacters(in: .whitespaces)
        if trimmedLine.hasPrefix("|") { cells.removeFirst() }
        if trimmedLine.hasSuffix("|"), !trimmedLine.hasSuffix("\\|"), !cells.isEmpty { cells.removeLast() }
        return cells.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func parseHeading(_ line: String) -> MarkdownBlock? {
        var level = 0
        for char in line {
            if char == "#" { level += 1 }
            else { break }
        }
        guard level >= 1, level <= 6,
              line.count > level,
              line[line.index(line.startIndex, offsetBy: level)] == " " else {
            return nil
        }
        return .heading(level: level, content: String(line.dropFirst(level + 1)))
    }

    private static func isThematicBreak(_ line: String) -> Bool {
        let stripped = line.replacingOccurrences(of: " ", with: "")
        return stripped.count >= 3 && (
            stripped.allSatisfy { $0 == "-" } ||
            stripped.allSatisfy { $0 == "*" } ||
            stripped.allSatisfy { $0 == "_" }
        )
    }

    private static func isUnorderedListItem(_ line: String) -> Bool {
        line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("+ ")
    }

    private static func isOrderedListItem(_ line: String) -> Bool {
        guard let dotIndex = line.firstIndex(of: ".") else { return false }
        let prefix = line[line.startIndex..<dotIndex]
        guard !prefix.isEmpty, prefix.allSatisfy(\.isWholeNumber) else { return false }
        let afterDot = line.index(after: dotIndex)
        return afterDot < line.endIndex && line[afterDot] == " "
    }

    private static func stripOrderedMarker(_ line: String) -> String {
        guard let dotIndex = line.firstIndex(of: "."),
              line.index(after: dotIndex) < line.endIndex else { return line }
        return String(line[line.index(dotIndex, offsetBy: 2)...])
    }
}

// MARK: - Markdown Tables

/// Measured content widths of a markdown table's columns, and how to share an
/// available width among them: the table hugs its content when it fits;
/// otherwise short columns keep their unwrapped width, long columns split the
/// rest evenly and wrap, and no column shrinks below its longest word unless
/// even the longest words do not fit.
struct MarkdownTableColumns: Equatable {
    static let horizontalPadding: CGFloat = 8
    static let border: CGFloat = 1
    /// Horizontal space a cell reserves outside its content. AppKit reserves a
    /// full border on both sides of each cell, even with collapsed borders.
    static let cellChrome = (horizontalPadding + border) * 2

    /// Longest word per column.
    var minimum: [CGFloat]
    /// Unwrapped content width per column.
    var natural: [CGFloat]

    init(minimum: [CGFloat], natural: [CGFloat]) {
        self.minimum = minimum
        self.natural = natural
    }

    init(measuring rows: [[NSAttributedString]]) {
        let columnCount = rows.map(\.count).max() ?? 0
        var minimum = [CGFloat](repeating: 0, count: columnCount)
        var natural = [CGFloat](repeating: 0, count: columnCount)
        for row in rows {
            for (column, cell) in row.enumerated() {
                let text = cell.string as NSString
                let content = cell.attributedSubstring(from: NSRange(
                    location: 0,
                    length: text.length - (text.hasSuffix("\n") ? 1 : 0)
                ))
                natural[column] = max(natural[column], ceil(content.size().width))
                content.string.enumerateWords { range in
                    minimum[column] = max(minimum[column], ceil(content.attributedSubstring(from: range).size().width))
                }
            }
        }
        self.init(minimum: minimum, natural: natural)
    }

    /// Content width of each column when the table may use `available` points.
    func contentWidths(available: CGFloat) -> [CGFloat] {
        let room = max(0, available - CGFloat(natural.count) * Self.cellChrome)
        if natural.reduce(0, +) <= room {
            return natural
        }
        let minimumTotal = minimum.reduce(0, +)
        if minimumTotal >= room {
            // Even single words do not fit: break words rather than clip columns.
            guard minimumTotal > 0 else { return minimum }
            return minimum.map { $0 * room / minimumTotal }
        }
        // Find the cap where clamping every column to [minimum, cap] and to its
        // natural width uses exactly the room.
        func widths(cap: CGFloat) -> [CGFloat] {
            zip(minimum, natural).map { max($0, min($1, cap)) }
        }
        var low: CGFloat = 0
        var high = natural.max() ?? 0
        for _ in 0..<40 {
            let cap = (low + high) / 2
            if widths(cap: cap).reduce(0, +) > room { high = cap } else { low = cap }
        }
        return widths(cap: low)
    }
}

private extension String {
    /// Calls `body` with the UTF-16 range of each whitespace-separated word.
    func enumerateWords(_ body: (NSRange) -> Void) {
        let text = self as NSString
        var start: Int?
        for index in 0...text.length {
            let isSpace = index == text.length ||
                CharacterSet.whitespacesAndNewlines.contains(UnicodeScalar(text.character(at: index)) ?? " ")
            if isSpace, let wordStart = start {
                body(NSRange(location: wordStart, length: index - wordStart))
                start = nil
            } else if !isSpace, start == nil {
                start = index
            }
        }
    }
}

/// A table whose column widths follow the width it is laid out in, so it
/// reflows as the pane resizes. AppKit's automatic table layout splits columns
/// evenly regardless of content, and its fixed layout reads every cell's width
/// when it lays out the first one, so all cell widths are set together before
/// AppKit lays out any cell at a new width.
final class MarkdownTextTable: NSTextTable {
    let columns: MarkdownTableColumns
    private var laidOutWidth: CGFloat?
    /// Weak because each block retains its table.
    private let cells = NSHashTable<NSTextTableBlock>.weakObjects()

    func makeCell(row: Int, column: Int) -> NSTextTableBlock {
        let block = NSTextTableBlock(table: self, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
        cells.add(block)
        return block
    }

    init(columns: MarkdownTableColumns) {
        self.columns = columns
        super.init()
        numberOfColumns = columns.natural.count
        layoutAlgorithm = .fixedLayoutAlgorithm
        collapsesBorders = true
        hidesEmptyCells = false
    }

    /// A decoded table keeps the cell widths it was archived with.
    required init?(coder: NSCoder) {
        columns = MarkdownTableColumns(minimum: [], natural: [])
        super.init(coder: coder)
    }

    override func rect(
        for block: NSTextTableBlock,
        layoutAt startingPoint: NSPoint,
        in rect: NSRect,
        textContainer: NSTextContainer,
        characterRange charRange: NSRange
    ) -> NSRect {
        if laidOutWidth != rect.width {
            laidOutWidth = rect.width
            let widths = columns.contentWidths(available: rect.width)
            for cell in cells.allObjects where widths.indices.contains(cell.startingColumn) {
                cell.setValue(widths[cell.startingColumn], type: .absoluteValueType, for: .width)
            }
        }
        return super.rect(
            for: block,
            layoutAt: startingPoint,
            in: rect,
            textContainer: textContainer,
            characterRange: charRange
        )
    }
}

// MARK: - Self-Sizing NSTextView Container

/// An NSView that wraps an NSTextView and reports its intrinsic content size
/// based on the text layout, so SwiftUI can size it correctly.
final class SelfSizingTextView: NSView {
    let textView: NSTextView = {
        let tv = NSTextView()
        tv.autoresizingMask = [.width]
        tv.translatesAutoresizingMaskIntoConstraints = false
        return tv
    }()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(textView)
        NSLayoutConstraint.activate([
            textView.leadingAnchor.constraint(equalTo: leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: trailingAnchor),
            textView.topAnchor.constraint(equalTo: topAnchor),
            textView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        guard let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer else {
            return super.intrinsicContentSize
        }
        layoutManager.ensureLayout(for: textContainer)
        var height = layoutManager.usedRect(for: textContainer).height
        // Text ending in a newline (a trailing table's last cell) gets an empty
        // insertion-point line; this read-only view does not need room for it.
        if layoutManager.extraLineFragmentTextContainer === textContainer {
            height = min(height, layoutManager.extraLineFragmentRect.minY)
        }
        return NSSize(width: NSView.noIntrinsicMetric, height: height)
    }

    override func layout() {
        super.layout()
        // When our width changes, the text reflows — recalculate height
        textView.textContainer?.containerSize = NSSize(width: bounds.width, height: .greatestFiniteMagnitude)
        invalidateIntrinsicContentSize()
    }
}
