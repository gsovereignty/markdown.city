import SwiftUI
import MarkdownCityCore

struct NoteRowView: View {
    let note: Note

    var body: some View {
        let snippet = MarkdownNoteTitle.snippet(from: note.body)
        return VStack(alignment: .leading, spacing: 3) {
            Text(MarkdownNoteTitle.displayTitle(body: note.body, storedTitle: note.title))
                .font(.headline)
                .lineLimit(1)
            if !snippet.isEmpty {
                Text(snippet)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }
            HStack(spacing: 6) {
                Text(formatDate(note.updatedAt))
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                ForEach(Array(note.tags.prefix(2)), id: \.self) { t in
                    Text("#" + t)
                        .font(.caption2)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.accentColor.opacity(0.15))
                        .cornerRadius(4)
                }
                if note.tags.count > 2 {
                    Text("+\(note.tags.count - 2)")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
