import SwiftUI

/// A thin progress bar (0-1) for showing watch progress.
/// White fill on a translucent track; Apple TV uses Kyro X's red line, sized for the couch.
struct ProgressBar: View {
    let value: Double

    #if os(tvOS)
    private let height: CGFloat = 6
    private let fill = KyroTheme.accent
    #else
    private let height: CGFloat = 3
    private let fill = Color.siloOnSurface
    #endif

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.white.opacity(0.2))
                    .frame(height: height)

                RoundedRectangle(cornerRadius: 2)
                    .fill(fill)
                    .frame(width: geo.size.width * min(max(value, 0), 1), height: height)
            }
        }
        .frame(height: height)
    }
}
