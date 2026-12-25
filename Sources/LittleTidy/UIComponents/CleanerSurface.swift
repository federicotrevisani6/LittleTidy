import AppKit
import SwiftUI

extension View {
    func cleanerSurface(cornerRadius: CGFloat = 10) -> some View {
        self
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(Color(nsColor: .separatorColor).opacity(0.5), lineWidth: 0.5)
            )
    }

    func cleanerSubtleSurface(cornerRadius: CGFloat = 8) -> some View {
        self
            .background(Color(nsColor: .quaternaryLabelColor).opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    func cleanerInteractiveSurface(cornerRadius: CGFloat = 10) -> some View {
        self
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(Color(nsColor: .separatorColor).opacity(0.7), lineWidth: 0.5)
            )
    }
}

/// Consistent page header across detail screens: one title weight and size,
/// optional concise subtitle, and trailing actions aligned to the title.
struct CleanerPageHeader<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var trailing: Trailing

    init(
        _ title: String,
        subtitle: String? = nil,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.title2.weight(.semibold))
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(Color.cleanerSecondaryText)
                }
            }
            Spacer(minLength: 12)
            trailing
        }
    }
}
