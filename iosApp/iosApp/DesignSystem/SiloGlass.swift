import SwiftUI

#if os(iOS)
/// Popup-only finish. Don't put this behind native menus or page chrome:
/// the system owns the former, and the latter intentionally samples artwork.
private struct KyroPopupBackground: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let dark = colorScheme == .dark
        let surface = dark ? KyroSignature.card : Color(red: 1, green: 0.975, blue: 0.98)
        surface.opacity(reduceTransparency ? 1 : 0.97)
            .overlay(alignment: .top) {
                if !reduceTransparency {
                    LinearGradient(colors: [KyroSignature.crimson.opacity(dark ? 0.10 : 0.035), .clear],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: 48)
                }
            }
            .accessibilityHidden(true)
    }
}

extension View {
    /// The system presentation still supplies the corner shape and shadow.
    func kyroPopupSheetBackground() -> some View {
        presentationBackground { KyroPopupBackground() }
    }

    /// Cover the popover body independently of how the OS draws its glass and arrow.
    func kyroPopupPopoverBackground() -> some View {
        background { KyroPopupBackground().ignoresSafeArea() }
    }

    func kyroPopupConfirmation(_ title: String, isPresented: Binding<Bool>,
                               message: String? = nil, confirm: String,
                               role: ButtonRole? = nil, action: @escaping () -> Void) -> some View {
        sheet(isPresented: isPresented) {
            KyroPopupConfirmation(title: title, message: message, confirm: confirm, role: role, action: action)
        }
    }
}

private struct KyroPopupConfirmation: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    let title: String
    let message: String?
    let confirm: String
    let role: ButtonRole?
    let action: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                if let message {
                    Text(message).foregroundStyle(.secondary)
                }
                Divider()
                Button(role: role) {
                    action()
                    dismiss()
                } label: {
                    Text(confirm).fontWeight(.semibold)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .tint(role == .destructive ? KyroSignature.crimsonDeep : KyroSignature.burgundy)
                Button("Cancel", role: .cancel) { dismiss() }
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .foregroundStyle(colorScheme == .dark ? Color.white : Color.black)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 460)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .kyroPopupSheetBackground()
    }
}

/// A compact iOS popover with a bounded scrolling fallback for Dynamic Type.
struct KyroPopupOptions<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        ViewThatFits(in: .vertical) {
            rows
            ScrollView { rows }
                .scrollBounceBehavior(.basedOnSize)
        }
        .frame(idealWidth: 280, maxWidth: 300)
        .presentationCompactAdaptation(.popover)
        .kyroPopupPopoverBackground()
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 2) { content }
            .buttonStyle(.plain)
            .padding(8)
    }
}

struct KyroPopupOptionLabel: View {
    let title: String
    let icon: String
    var selected = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).frame(width: 24).accessibilityHidden(true)
            Text(title)
            Spacer(minLength: 0)
            if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
        }
        .foregroundStyle(.primary)
        .frame(minHeight: 44)
        .padding(.horizontal, 10)
        .contentShape(Rectangle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
#endif

extension View {
    /// Silo's Liquid Glass background in `shape` on Apple 26+, with the native
    /// material fallback used by iOS 18. This is the single place glass styling
    /// is configured so call sites keep the same tint and shape conventions.
    @ViewBuilder
    func siloGlass(in shape: some Shape, tint: Color? = nil, interactive: Bool = false) -> some View {
        #if os(iOS)
        if #available(iOS 26.0, *) {
            self.glassEffect(
                siloGlassConfiguration(tint: tint, interactive: interactive),
                in: shape
            )
        } else {
            self.background(.ultraThinMaterial, in: shape)
        }
        #else
        self.glassEffect(
            siloGlassConfiguration(tint: tint, interactive: interactive),
            in: shape
        )
        #endif
    }

    /// Glass for surfaces drawn over LIVE VIDEO (player HUD, controls,
    /// notices). Backdrop-sampling effects — glassEffect and the legacy
    /// materials alike — make the render server re-sample and re-blur the
    /// covered video region on every video frame, which A12-class Apple
    /// TVs pay for as a visible spike whenever the player menu is up.
    /// Low-power devices and iOS 18 (whose oldest supported phone is the
    /// A12 iPhone XS) draw a non-sampling translucent fill instead;
    /// everything else gets standard Silo glass.
    @ViewBuilder
    func siloPlayerGlass(in shape: some Shape, tint: Color? = nil, interactive: Bool = false) -> some View {
        #if os(iOS)
        if #available(iOS 26.0, *) {
            self.siloGlass(in: shape, tint: tint, interactive: interactive)
        } else {
            // Avoid per-frame backdrop sampling over video on A12-era phones.
            // Layer the tint over the fill as glass would, so the white
            // play/pause disc stays white under its dark glyph.
            self.background {
                ZStack {
                    shape.fill(Color(white: 0.10).opacity(0.88))
                    if let tint { shape.fill(tint) }
                }
            }
        }
        #else
        if DevicePower.isLowPowerAppleTV {
            self.background(shape.fill(Color(white: 0.10).opacity(0.88)))
        } else {
            self.siloGlass(in: shape, tint: tint, interactive: interactive)
        }
        #endif
    }
}

@available(iOS 26.0, macOS 26.0, tvOS 26.0, watchOS 26.0, visionOS 26.0, *)
private func siloGlassConfiguration(tint: Color?, interactive: Bool) -> Glass {
    var glass = Glass.regular
    if let tint { glass = glass.tint(tint) }
    if interactive { glass = glass.interactive() }
    return glass
}
