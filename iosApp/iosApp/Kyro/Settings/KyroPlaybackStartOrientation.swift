import Foundation

/// Build 164: which way a movie or episode starts on iPhone. Kyro-only and kept apart from the
/// shared `player.orientation_mode` (the rotation lock, which Android reads too), so neither can
/// change the other. Platform-neutral so host checks compile it alone.
enum KyroPlaybackStartOrientation: String, CaseIterable, Identifiable, Sendable {
    /// Turns the screen to landscape as the player opens, the way most video apps start.
    case landscape
    case portrait
    /// The orientation the phone is held in.
    case followDevice

    static let defaultsKey = "kyro.player.startOrientation"
    static let standard: Self = .landscape

    var id: String { rawValue }

    var title: String {
        switch self {
        case .landscape: "Landscape"
        case .portrait: "Portrait"
        case .followDevice: "Follow Device"
        }
    }

    static func load(from defaults: UserDefaults) -> Self {
        defaults.string(forKey: defaultsKey).flatMap(Self.init(rawValue:)) ?? standard
    }

    func save(to defaults: UserDefaults) {
        defaults.set(rawValue, forKey: Self.defaultsKey)
    }
}

/// How a movie or episode session starts, from the start preference and the rotation lock.
struct KyroPlaybackStartPlan: Equatable, Sendable {
    enum Target: Equatable, Sendable {
        case landscape
        case portrait
        /// Whatever the phone is held in.
        case device
    }

    let target: Target
    /// Start locked to landscape because the user's rotation lock (`player.orientation_mode`) says so.
    let locksLandscape: Bool
    /// The player turns the screen itself: the turn runs as a cut, landscape is held until the
    /// phone itself turns sideways (or the user rotates), and closing returns to portrait the same way.
    let isPlayerRequested: Bool

    /// - Parameters:
    ///   - isPhone: iPad keeps the earlier behaviour exactly: the lock alone decides.
    ///   - landscapeLockPersisted: `player.orientation_mode == landscapeLocked`.
    ///   - deviceIsLandscape: the phone is held sideways now.
    static func make(preference: KyroPlaybackStartOrientation, isPhone: Bool,
                     landscapeLockPersisted: Bool, deviceIsLandscape: Bool) -> Self {
        guard isPhone else {
            return Self(target: landscapeLockPersisted ? .landscape : .device,
                        locksLandscape: landscapeLockPersisted, isPlayerRequested: false)
        }
        switch preference {
        case .landscape:
            return Self(target: .landscape, locksLandscape: landscapeLockPersisted, isPlayerRequested: true)
        case .portrait:
            // The lock is a landscape lock; a portrait start begins unlocked.
            return Self(target: .portrait, locksLandscape: false, isPlayerRequested: false)
        case .followDevice:
            return Self(target: .device, locksLandscape: landscapeLockPersisted && deviceIsLandscape,
                        isPlayerRequested: false)
        }
    }
}
