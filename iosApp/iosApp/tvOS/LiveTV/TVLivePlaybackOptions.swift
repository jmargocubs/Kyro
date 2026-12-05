#if os(tvOS)
import AetherEngine
import AVFoundation
import Foundation

/// The viewer's Live TV playback choices on this Apple TV. Each one maps to an option the engine
/// implements; there is no quality choice, because a live channel has only the picture it carries.
struct TVLivePlaybackOptions: Equatable {
    enum Buffering: String, CaseIterable, Identifiable {
        case fast, steady
        var id: String { rawValue }
        var title: String { self == .fast ? "Fast Channel Changes" : "Steady Playback" }
        var detail: String {
            self == .fast ? "Starts in a second or two with a small buffer."
                : "Waits 10 to 20 seconds for a deeper buffer. Try it when sound or picture drops out."
        }
    }

    enum Decoder: String, CaseIterable, Identifiable {
        case automatic, software
        var id: String { rawValue }
        var title: String { self == .automatic ? "Automatic" : "Compatibility" }
        var detail: String {
            self == .automatic ? "Uses Apple TV’s own video and audio playback."
                : "Decodes the channel in Kyro X. Try it when a channel has no sound or a broken picture."
        }
    }

    enum Scaling: String, CaseIterable, Identifiable {
        case fit, fill, stretch
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
        var detail: String {
            switch self {
            case .fit: "Shows the whole picture."
            case .fill: "Fills the screen and trims the edges."
            case .stretch: "Fills the screen without trimming. Shapes may look wider."
            }
        }
        var gravity: AVLayerVideoGravity {
            switch self {
            case .fit: .resizeAspect
            case .fill: .resizeAspectFill
            case .stretch: .resize
            }
        }
    }

    var buffering: Buffering = .fast
    var decoder: Decoder = .automatic
    var scaling: Scaling = .fit

    private static let key = "tv.livePlaybackOptions.v1"

    static func load(from defaults: UserDefaults = .standard) -> Self {
        let saved = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        return Self(buffering: saved["buffering"].flatMap(Buffering.init) ?? .fast,
                    decoder: saved["decoder"].flatMap(Decoder.init) ?? .automatic,
                    scaling: saved["scaling"].flatMap(Scaling.init) ?? .fit)
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(["buffering": buffering.rawValue, "decoder": decoder.rawValue, "scaling": scaling.rawValue],
                     forKey: Self.key)
    }

    func apply(to options: inout LoadOptions) {
        if options.isLive { options.liveJoinProfile = buffering == .steady ? .standard : .fastZap }
        if decoder == .software { options.preferredDecodePath = .software }
    }
}
#endif
