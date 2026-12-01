import Foundation

/// Build 162: what the full-screen Live TV and Sports player offers, decided once from facts the
/// player already has. Views draw this; they do not make their own policy.
///
/// Live channels are live-only: Kyro has no timeshift buffer, so the player never shows a seek
/// bar, rewind or skip controls. Pause holds the picture until the provider drops the stream.
struct LiveTVPlayerChromeLayout: Equatable, Sendable {
    enum Context: Equatable, Sendable {
        /// An ordinary Live TV channel.
        case liveTV
        /// A Sports Hub event. `streamCount` counts every stream offered for it.
        case sports(streamCount: Int)
    }

    enum BottomAction: String, Equatable, Sendable, CaseIterable {
        case channels
        case otherStreams
        case pictureInPicture
        case rotate
    }

    let showsChannelStep: Bool
    let showsTransport: Bool
    let showsSeek: Bool
    let bottomActions: [BottomAction]

    init(context: Context, state: LiveTVPlaybackState, canStepChannels: Bool,
         supportsPictureInPicture: Bool, showsRotate: Bool) {
        let isSports: Bool
        let hasOtherStreams: Bool
        switch context {
        case .liveTV:
            isSports = false
            hasOtherStreams = false
        case .sports(let streamCount):
            isSports = true
            hasOtherStreams = streamCount > 1
        }
        // Channel up/down would leave the event's stream list, so Sports switches only through
        // Other Streams.
        showsChannelStep = !isSports && canStepChannels
        showsTransport = LiveTVTransportControl(state: state) != nil
        showsSeek = false
        var actions: [BottomAction] = []
        if hasOtherStreams { actions.append(.otherStreams) }
        // The channel picker stays available in both contexts, as in Build 161.
        actions.append(.channels)
        if supportsPictureInPicture { actions.append(.pictureInPicture) }
        if showsRotate { actions.append(.rotate) }
        bottomActions = actions
    }
}

/// The transport control a Live TV player shows for the session's state. Pause only while there is
/// something to pause; play only when paused. Connecting and failed show none, so a failure never
/// looks like active playback. Shared by the full-screen player and both inline players.
enum LiveTVTransportControl: Equatable {
    case pause
    case resume

    init?(state: LiveTVPlaybackState) {
        switch state {
        case .playing, .buffering: self = .pause
        case .paused: self = .resume
        case .connecting, .failed, .stopped: return nil
        }
    }

    var symbol: String {
        switch self {
        case .pause: "pause.fill"
        case .resume: "play.fill"
        }
    }

    var accessibilityLabel: String {
        switch self {
        case .pause: "Pause live stream"
        case .resume: "Resume live stream"
        }
    }
}

#if os(iOS) || KYRO_LIVETV_HOST_TESTS
/// Build 162: channel up and down in the full-screen player. Steps through the playing channel's
/// own provider category in provider order and wraps at either end, so the viewer stays in the
/// lineup they chose from. Bounded work: one offset query, one count and a one-row page.
enum LiveTVChannelStepper {
    @MainActor
    static func adjacent(to channel: LiveTVChannel, step: Int,
                         source: any LiveTVChannelPageSource) async -> LiveTVChannel? {
        guard step != 0, let providerID = source.selectedProviderID,
              channel.id.hasPrefix(providerID.uuidString) else { return nil }
        async let offset = source.channelOffset(providerID: providerID, channelID: channel.id, query: "",
                                                category: channel.category, favoritesOnly: false)
        async let count = source.channelCount(providerID: providerID, query: "",
                                              category: channel.category, favoritesOnly: false)
        guard let index = await offset else { return nil }
        let total = await count
        guard total > 1, !Task.isCancelled else { return nil }
        let target = ((index + step) % total + total) % total
        let page = await source.channelPage(providerID: providerID, query: "", category: channel.category,
                                            favoritesOnly: false, offset: target, limit: 1)
        guard !Task.isCancelled, let next = page.first, next.id != channel.id else { return nil }
        return next
    }
}
#endif
