#if os(tvOS)
import SwiftUI

/// Live TV page grid geometry (Build 99). Columns are adaptive, so a narrower viewport shows
/// fewer, equally sized cards instead of squeezing a fixed five.
enum TVLiveTVPageLayout {
    static let minimumCardWidth: CGFloat = 300
    static let columnSpacing: CGFloat = 28
    static let rowSpacing: CGFloat = 28
    static let channelRowSpacing: CGFloat = 32

    static let categoryColumns = [
        GridItem(.adaptive(minimum: minimumCardWidth, maximum: 460), spacing: columnSpacing)
    ]
    /// Top-aligned, so one-line and two-line channel names share a row evenly.
    static let channelColumns = [
        GridItem(.adaptive(minimum: minimumCardWidth, maximum: 460), spacing: columnSpacing, alignment: .top)
    ]

    /// Category card content height: a two-line 27 pt title over the 23 pt channel count. Every
    /// card uses it, so rows stay even whether a title wraps or not.
    static let categoryCardContentHeight: CGFloat = 96
    static let categoryCardPadding: CGFloat = 20
    static var categoryCardHeight: CGFloat { categoryCardContentHeight + 2 * categoryCardPadding }

    /// Columns on a full-width page.
    static let pageColumnCount = columnCount(width: TVScreenLayout.referenceScreen.width
                                             - 2 * TVScreenLayout.pageHorizontalInset)

    static func columnCount(width: CGFloat) -> Int {
        TVScreenLayout.adaptiveColumnCount(width: width, minimum: minimumCardWidth, spacing: columnSpacing)
    }
}

/// A category card's face: the name over its channel count, in a fixed 136 pt card.
struct TVLiveTVCategoryCardLabel: View {
    let title: String
    let count: Int
    var isPinned = false

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.system(size: 27, weight: .semibold))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(count == 1 ? "1 channel" : "\(count.formatted()) channels")
                    .font(.system(size: 23))
                    .foregroundStyle(Color.siloSecondaryText)
            }
            Spacer(minLength: 0)
            if isPinned {
                Image(systemName: "pin.fill").font(.system(size: 23)).foregroundStyle(Color.siloSecondaryText)
                    .accessibilityLabel("Pinned")
            }
        }
        .frame(maxWidth: .infinity, minHeight: TVLiveTVPageLayout.categoryCardContentHeight,
               maxHeight: TVLiveTVPageLayout.categoryCardContentHeight, alignment: .topLeading)
        .padding(TVLiveTVPageLayout.categoryCardPadding)
        .background(Color.siloSurface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}
#endif
