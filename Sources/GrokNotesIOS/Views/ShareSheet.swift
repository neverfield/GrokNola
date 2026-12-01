import GrokNotesCore
import SwiftUI
import UIKit

/// Wraps `UIActivityViewController` so `.groknola` bundles and Markdown share cleanly over AirDrop, Files, Mail, etc.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    var onComplete: (() -> Void)? = nil

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in
            onComplete?()
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct SharePayload: Identifiable {
    let id = UUID()
    let items: [Any]
    var cleanupURL: URL? = nil
}

struct BannerStackView: View {
    @EnvironmentObject private var state: IOSAppState

    var body: some View {
        if !state.banners.isEmpty {
            VStack(spacing: GrokSpacing.xs) {
                ForEach(state.banners) { item in
                    HStack(alignment: .center, spacing: GrokSpacing.sm) {
                        Image(systemName: icon(for: item.severity))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(color(for: item.severity))
                        Text(item.message)
                            .font(GrokTypography.meta)
                            .foregroundStyle(GrokColors.ink)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if let action = item.action {
                            Button(action.label) {
                                action.perform()
                                state.dismissBanner(item.id)
                            }
                            .font(GrokTypography.meta.weight(.semibold))
                            .foregroundStyle(GrokColors.amberText)
                        }
                        Button {
                            state.dismissBanner(item.id)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(GrokColors.inkMuted)
                        }
                        .accessibilityLabel("Dismiss")
                    }
                    .padding(.horizontal, GrokSpacing.md)
                    .padding(.vertical, GrokSpacing.sm)
                    .background(GrokColors.paper2)
                    .overlay(
                        RoundedRectangle(cornerRadius: GrokRadius.row)
                            .stroke(color(for: item.severity).opacity(0.35), lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: GrokRadius.row))
                }
            }
            .padding(.horizontal, GrokSpacing.lg)
            .padding(.top, GrokSpacing.xs)
        }
    }

    private func icon(for severity: BannerItem.Severity) -> String {
        switch severity {
        case .info: return "info.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        }
    }

    private func color(for severity: BannerItem.Severity) -> Color {
        switch severity {
        case .info: return GrokColors.info
        case .warning: return GrokColors.warning
        case .error: return GrokColors.error
        }
    }
}

struct IOSTrashToast: View {
    @ObservedObject var trash: MeetingTrash
    let onUndo: (MeetingTrash.Notice) -> Void

    var body: some View {
        if let notice = trash.notice {
            HStack(spacing: GrokSpacing.md) {
                Text("Moved \"\(notice.title)\" to Trash")
                    .font(GrokTypography.secondary)
                    .foregroundStyle(GrokColors.ink)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button("Undo") {
                    onUndo(notice)
                }
                .font(GrokTypography.secondary.weight(.semibold))
                .foregroundStyle(GrokColors.amberText)
            }
            .padding(.horizontal, GrokSpacing.lg)
            .padding(.vertical, GrokSpacing.md)
            .background(GrokColors.paper2)
            .overlay(
                RoundedRectangle(cornerRadius: GrokRadius.panel)
                    .stroke(GrokColors.hairline, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: GrokRadius.panel))
            .shadow(color: Color.black.opacity(0.12), radius: 8, y: 4)
            .padding(.horizontal, GrokSpacing.lg)
            .padding(.bottom, GrokSpacing.sm)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}
