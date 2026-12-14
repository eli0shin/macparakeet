import AppKit
import XCTest
@testable import MacParakeet

@MainActor
final class MarkdownContentViewTableTests: XCTestCase {
    private let summary = """
    ## Action Items

    | Owner | Task | Due |
    |:------|:----:|----:|
    | Alice | Ship **release** notes | Friday |
    | Bob | Review `a\\|b` parsing |
    Follow up | next week | Monday | extra

    Wrap-up paragraph.
    """

    func testParsesGitHubFlavoredTableBetweenBlocks() {
        XCTAssertEqual(MarkdownContentView.parse(summary), [
            .heading(level: 2, content: "Action Items"),
            .table(
                header: ["Owner", "Task", "Due"],
                alignments: [.natural, .center, .right],
                rows: [
                    ["Alice", "Ship **release** notes", "Friday"],
                    ["Bob", "Review `a|b` parsing"],
                    ["Follow up", "next week", "Monday", "extra"],
                ]
            ),
            .paragraph(content: "Wrap-up paragraph."),
        ])
    }

    func testTableInterruptsParagraphAndListAndEndsAtList() {
        let markdown = """
        Decisions below:
        | A | B |
        | --- | --- |
        | 1 | 2 |
        - item
        | C |
        | - |
        """

        XCTAssertEqual(MarkdownContentView.parse(markdown), [
            .paragraph(content: "Decisions below:"),
            .table(header: ["A", "B"], alignments: [.natural, .natural], rows: [["1", "2"]]),
            .unorderedList(items: ["item"]),
            .table(header: ["C"], alignments: [.natural], rows: []),
        ])
    }

    func testPipeTextWithoutDelimiterRowStaysParagraph() {
        XCTAssertEqual(MarkdownContentView.parse("a | b\nc | d"), [.paragraph(content: "a | b c | d")])
        XCTAssertEqual(
            MarkdownContentView.parse("| a | b |\n| --- |"),
            [.paragraph(content: "| a | b | | --- |")]
        )
    }

    func testRendersTableCellsInRowsAndColumns() throws {
        let attributed = MarkdownContentView(summary).attributedContent()

        XCTAssertTrue(attributed.string.contains("Ship release notes"), "cells get inline markdown parsing")
        XCTAssertTrue(attributed.string.contains("Review a|b parsing"), "escaped pipe stays in its cell")
        XCTAssertFalse(attributed.string.contains("|---"))

        let dueBlock = try tableBlock(in: attributed, containing: "Due")
        XCTAssertEqual(dueBlock.startingRow, 0)
        XCTAssertEqual(dueBlock.startingColumn, 2)
        XCTAssertEqual(dueBlock.table.numberOfColumns, 3)
        let fridayBlock = try tableBlock(in: attributed, containing: "Friday")
        XCTAssertEqual(fridayBlock.startingRow, 1)
        XCTAssertTrue(fridayBlock.table === dueBlock.table)

        let layout = TableLayout(attributed, width: 600)
        let owner = layout.rect("Owner"), due = layout.rect("Due"), alice = layout.rect("Alice")
        let friday = layout.rect("Friday"), task = layout.rect("Task")
        XCTAssertEqual(owner.midY, due.midY, accuracy: 1, "header cells share a row")
        XCTAssertEqual(alice.midY, friday.midY, accuracy: 1, "body cells share a row")
        XCTAssertGreaterThan(task.minX, owner.maxX)
        XCTAssertGreaterThan(due.minX, task.maxX)
        XCTAssertGreaterThan(alice.minY, owner.maxY)
        XCTAssertGreaterThan(layout.rect("Wrap-up").minY, layout.rect("Monday").maxY)
    }

    func testColumnsFollowTheWidthTheTableIsLaidOutIn() {
        let markdown = """
        | Owner | Task | Due |
        |---|---|---|
        | Alice | Ship the release notes for the new onboarding flow and coordinate with marketing | Fri |
        """
        let layout = TableLayout(MarkdownContentView(markdown).attributedContent(), width: 900)
        let taskLineHeight = layout.rect("Task").height

        XCTAssertEqual(layout.rect("Ship").midY, layout.rect("marketing").midY, accuracy: 1, "fits on one line")
        XCTAssertLessThan(layout.rect("Fri").maxX, 850, "table hugs its content")

        layout.resize(to: 320)
        XCTAssertGreaterThan(layout.rect("marketing").minY - layout.rect("Ship").minY, taskLineHeight * 1.5, "long column wraps")
        XCTAssertEqual(layout.rect("Alice").midY, layout.rect("Fri").midY, accuracy: 1, "short columns keep one line")
        XCTAssertLessThanOrEqual(layout.rect("Fri").maxX, 320)
    }

    func testColumnSharingKeepsShortColumnsWholeAndWordsUnbroken() {
        let chrome = MarkdownTableColumns.cellChrome
        let columns = MarkdownTableColumns(minimum: [40, 80, 30], natural: [50, 600, 30])

        XCTAssertEqual(columns.contentWidths(available: 680 + 3 * chrome + 20), [50, 600, 30])
        XCTAssertEqual(columns.contentWidths(available: 300 + 3 * chrome).map { $0.rounded() }, [50, 220, 30])
        XCTAssertEqual(columns.contentWidths(available: 155 + 3 * chrome).map { $0.rounded() }, [45, 80, 30])
        XCTAssertEqual(columns.contentWidths(available: 75 + 3 * chrome).map { $0.rounded() }, [20, 40, 15])
    }

    func testTrailingTableWithEmptyLastCellKeepsItsCell() throws {
        let attributed = MarkdownContentView("| A | B |\n| - | - |\n| 1 |").attributedContent()

        XCTAssertTrue(attributed.string.hasSuffix("\n"))
        let lastStyle = try XCTUnwrap(
            attributed.attribute(.paragraphStyle, at: attributed.length - 1, effectiveRange: nil) as? NSParagraphStyle
        )
        let lastBlock = try XCTUnwrap(lastStyle.textBlocks.first as? NSTextTableBlock)
        XCTAssertEqual(lastBlock.startingRow, 1)
        XCTAssertEqual(lastBlock.startingColumn, 1)
    }

    func testTrailingTableSizesViewWithoutEmptyLineBelowIt() throws {
        let wrapper = SelfSizingTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 10))
        wrapper.textView.textContainer?.lineFragmentPadding = 0
        wrapper.textView.textStorage?.setAttributedString(
            MarkdownContentView("Intro\n\n| A | B |\n| - | - |\n| 1 | 2 |").attributedContent()
        )
        let layoutManager = try XCTUnwrap(wrapper.textView.layoutManager)
        let container = try XCTUnwrap(wrapper.textView.textContainer)
        layoutManager.ensureLayout(for: container)
        let text = wrapper.textView.string as NSString
        let lastCell = layoutManager.boundingRect(
            forGlyphRange: layoutManager.glyphRange(forCharacterRange: text.range(of: "2"), actualCharacterRange: nil),
            in: container
        )

        let height = wrapper.intrinsicContentSize.height
        XCTAssertLessThan(height, layoutManager.usedRect(for: container).height)
        XCTAssertGreaterThan(height, lastCell.maxY)
        XCTAssertLessThanOrEqual(height, lastCell.maxY + 20, "cell padding and table margin only")
    }

    @MainActor
    private final class TableLayout {
        let textView: NSTextView
        let text: NSString

        init(_ attributed: NSAttributedString, width: CGFloat) {
            textView = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 10))
            textView.textContainer?.lineFragmentPadding = 0
            textView.textStorage?.setAttributedString(attributed)
            text = attributed.string as NSString
        }

        func resize(to width: CGFloat) {
            textView.setFrameSize(NSSize(width: width, height: 10))
            textView.textContainer?.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        }

        func rect(_ string: String) -> NSRect {
            let layoutManager = textView.layoutManager!
            let container = textView.textContainer!
            layoutManager.ensureLayout(for: container)
            let glyphs = layoutManager.glyphRange(forCharacterRange: text.range(of: string), actualCharacterRange: nil)
            return layoutManager.boundingRect(forGlyphRange: glyphs, in: container)
        }
    }

    private func tableBlock(in attributed: NSAttributedString, containing string: String) throws -> NSTextTableBlock {
        let location = (attributed.string as NSString).range(of: string).location
        XCTAssertNotEqual(location, NSNotFound)
        let style = try XCTUnwrap(attributed.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle)
        return try XCTUnwrap(style.textBlocks.first as? NSTextTableBlock)
    }
}
