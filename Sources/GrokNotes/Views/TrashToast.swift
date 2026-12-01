import GrokNotesCore
import SwiftUI

/// "Deleted “Title”  Undo" along the bottom of the window after a delete.
struct TrashToast: View {
    @ObservedObject var trash: MeetingTrash
    let undo: (UUID) -> Void

    var body: some View {
        ZStack {
            if let notice = trash.notice {
                HStack(spacing: GrokSpacing.md) {
                    Image(systemName: notice.error == nil ? "trash" : "exclamationmark.triangle.fill")
                        .foregroundStyle(notice.error == nil ? GrokColors.inkMuted : GrokColors.warning)
                        .accessibilityHidden(true)
                    Text(notice.error.map { "Could not delete “\(notice.title)”. \($0)" } ?? "Deleted “\(notice.title)”")
                        .lineLimit(2)
                    if notice.error == nil {
                        Button("Undo") { undo(notice.meetingID) }
                            .help("Restore the meeting (Command-Z)")
                    }
                    Button { trash.dismiss() } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Dismiss")
                }
                .font(.callout)
                .padding(.horizontal, GrokSpacing.lg)
                .padding(.vertical, GrokSpacing.sm)
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(GrokColors.hairline))
                .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
                .padding(.bottom, 64)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: trash.notice)
    }
}
