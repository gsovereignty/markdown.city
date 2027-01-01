import SwiftUI
import UIKit
import MarkdownCityCore

struct MarkdownPreviewView: View {
    let markdown: String

    var body: some View {
        let blocks = MarkdownBlock.parse(markdown)
        VStack(alignment: .leading, spacing: 6) {
            ForEach(blocks.indices, id: \.self) { idx in
                blockView(blocks[idx])
            }
        }
    }

    @ViewBuilder
    private func blockView(_ block: MarkdownBlock) -> some View {
        switch block {
        case .code(let code):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .background(Color.secondary.opacity(0.12))
            .cornerRadius(4)
        case .table(let table):
            tableBlock(table)
        case .rule:
            Divider().padding(.vertical, 4)
        case .heading(let level, let text):
            VStack(alignment: .leading, spacing: 4) {
                Text(MarkdownBlock.inline(text))
                    .font(.system(size: headingSize(level), weight: .bold))
                    .frame(maxWidth: .infinity, alignment: .leading)
                if level <= 2 { Divider() }
            }
            .padding(.top, 2)
        case .quote(let lines):
            HStack(alignment: .top, spacing: 8) {
                Rectangle().fill(Color.accentColor).frame(width: 3)
                Text(MarkdownBlock.inline(lines.joined(separator: "\n")))
                    .italic()
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .bullet(let text):
            let item = Self.bulletParts(text)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(item.marker).bold().frame(width: 14, alignment: .leading)
                Text(MarkdownBlock.inline(item.body))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .numbered(let num, let text):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(num).").bold().frame(minWidth: 22, alignment: .leading)
                Text(MarkdownBlock.inline(text))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .paragraph(let text):
            Text(MarkdownBlock.inline(text))
                .lineSpacing(3)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .spacer:
            Spacer().frame(height: 6)
        }
    }

    /// Renders GFM task-list items as ☐/☑ and strips the marker from the inline body; other bullets keep •.
    private static func bulletParts(_ text: String) -> (marker: String, body: String) {
        if text.hasPrefix("[ ] ") { return ("☐", String(text.dropFirst(4))) }
        if text.hasPrefix("[x] ") || text.hasPrefix("[X] ") { return ("☑", String(text.dropFirst(4))) }
        return ("•", text)
    }

    private func headingSize(_ level: Int) -> CGFloat {
        switch level {
        case 1: return 28
        case 2: return 23
        case 3: return 20
        case 4: return 18
        default: return 16
        }
    }

    private func tableColumnWidths(_ table: MarkdownTable) -> [CGFloat] {
        table.header.indices.map { col in
            let longest = ([table.header[col]] + table.rows.map { $0[col] })
                .map { $0.count }
                .max() ?? 0
            return min(max(CGFloat(longest) * 7.2 + 18, 76), 260)
        }
    }

    private func tableTextAlignment(_ alignment: MarkdownTableAlignment) -> TextAlignment {
        switch alignment {
        case .left: return .leading
        case .center: return .center
        case .right: return .trailing
        }
    }

    private func tableFrameAlignment(_ alignment: MarkdownTableAlignment) -> Alignment {
        switch alignment {
        case .left: return .topLeading
        case .center: return .top
        case .right: return .topTrailing
        }
    }

    private func tableCell(
        _ text: String,
        width: CGFloat,
        alignment: MarkdownTableAlignment,
        isHeader: Bool
    ) -> some View {
        Text(MarkdownBlock.inline(text))
            .font(.system(size: 13, weight: isHeader ? .bold : .regular))
            .multilineTextAlignment(tableTextAlignment(alignment))
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: max(0, width - 16), alignment: tableFrameAlignment(alignment))
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
    }

    private func tableRow(
        _ cells: [String],
        widths: [CGFloat],
        alignments: [MarkdownTableAlignment],
        isHeader: Bool
    ) -> some View {
        let totalWidth = widths.reduce(0, +)
        return HStack(alignment: .top, spacing: 0) {
            ForEach(Array(cells.enumerated()), id: \.offset) { index, cell in
                tableCell(
                    cell,
                    width: widths[index],
                    alignment: alignments.indices.contains(index) ? alignments[index] : .left,
                    isHeader: isHeader
                )
            }
        }
        .frame(width: totalWidth, alignment: .leading)
        .background(isHeader ? Color.secondary.opacity(0.12) : Color.clear)
        .overlay(alignment: .topLeading) {
            GeometryReader { geo in
                Path { path in
                    var x: CGFloat = 0
                    for index in widths.indices {
                        x += widths[index]
                        if index < widths.count - 1 {
                            path.move(to: CGPoint(x: x - 0.5, y: 0))
                            path.addLine(to: CGPoint(x: x - 0.5, y: geo.size.height))
                        }
                    }
                }
                .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
            }
        }
    }

    private func tableBlock(_ table: MarkdownTable) -> some View {
        let widths = tableColumnWidths(table)
        let totalWidth = widths.reduce(0, +)
        let gridLine = Color.secondary.opacity(0.25)
        return ScrollView(.horizontal, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 0) {
                tableRow(table.header, widths: widths, alignments: table.alignments, isHeader: true)
                ForEach(Array(table.rows.enumerated()), id: \.offset) { _, row in
                    Rectangle()
                        .fill(gridLine)
                        .frame(width: totalWidth, height: 1)
                    tableRow(row, widths: widths, alignments: table.alignments, isHeader: false)
                }
            }
            .frame(width: totalWidth, alignment: .leading)
            .background(Color(uiColor: .systemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Color.secondary.opacity(0.3), lineWidth: 1)
            )
        }
        .padding(.vertical, 6)
    }
}
