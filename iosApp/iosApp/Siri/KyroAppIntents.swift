#if os(iOS)
import AppIntents

extension KyroShortcutDestination: AppEnum {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Kyro Destination")
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .home: "Home", .movies: "Movies", .series: "Series", .continueWatching: "Continue Watching",
        .sports: "Sports Hub", .liveTV: "Live TV", .guide: "TV Guide", .favorites: "Favorites",
        .podcasts: "Podcasts", .podcastLibrary: "Podcast Library", .newReleases: "New Releases",
        .upNext: "Up Next", .statistics: "Listening Statistics", .radio: "Radio",
        .internetRadio: "Internet Radio", .siriusXM: "SiriusXM", .musicChoice: "Music Choice", .stingray: "Stingray Music",
    ]
}

extension KyroShortcutTransport: AppEnum {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Audio Control")
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .pause: "Pause", .resume: "Resume", .stop: "Stop", .skipForward: "Skip Podcast Forward",
        .skipBack: "Skip Podcast Backward", .previousStation: "Previous Radio Station", .nextStation: "Next Radio Station",
    ]
}

protocol KyroForegroundIntent: AppIntent {
    @MainActor var command: KyroShortcutCommand { get }
}

extension KyroForegroundIntent {
    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        KyroShortcutInbox.shared.submit(command)
        return .result(dialog: "Opening Kyro.")
    }
}

// Declare both policies on every intent. Xcode's metadata exporter does not
// copy protocol-extension defaults, even when Swift uses them at runtime.
struct OpenKyroDestinationIntent: KyroForegroundIntent {
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let title: LocalizedStringResource = "Open Kyro Destination"
    static let description = IntentDescription("Open a page or audio collection in Kyro.", categoryName: "Navigation")
    @Parameter(title: "Destination") var destination: KyroShortcutDestination
    static var parameterSummary: some ParameterSummary { Summary("Open \(\.$destination) in Kyro") }
    var command: KyroShortcutCommand { .open(destination) }
}

struct ResumeKyroPodcastIntent: KyroForegroundIntent {
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let title: LocalizedStringResource = "Resume Podcast"
    static let description = IntentDescription("Open Kyro and continue the current or most recently unfinished episode.", categoryName: "Podcasts")
    var command: KyroShortcutCommand { .resumePodcast }
}

struct PlayLatestKyroPodcastIntent: KyroForegroundIntent {
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let title: LocalizedStringResource = "Play Latest Podcast Episode"
    static let description = IntentDescription("Open Kyro and play the latest unfinished episode available for a subscribed show.", categoryName: "Podcasts")
    @Parameter(title: "Subscribed Podcast") var podcast: KyroSubscribedPodcastEntity
    static var parameterSummary: some ParameterSummary { Summary("Play the latest episode of \(\.$podcast)") }
    var command: KyroShortcutCommand { .latest(podcast.id) }
}

struct PlayKyroPodcastEpisodeIntent: KyroForegroundIntent {
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let title: LocalizedStringResource = "Play Podcast Episode"
    static let description = IntentDescription("Open Kyro and play or resume the selected episode.", categoryName: "Podcasts")
    @Parameter(title: "Episode") var episode: KyroPodcastEpisodeEntity
    static var parameterSummary: some ParameterSummary { Summary("Play \(\.$episode)") }
    var command: KyroShortcutCommand { .episode(episode.id) }
}

struct AddKyroEpisodeToQueueIntent: KyroForegroundIntent {
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let title: LocalizedStringResource = "Add Episode to Up Next"
    static let description = IntentDescription("Append an episode to the manual queue without interrupting playback.", categoryName: "Podcasts")
    @Parameter(title: "Episode") var episode: KyroPodcastEpisodeEntity
    static var parameterSummary: some ParameterSummary { Summary("Add \(\.$episode) to Up Next") }
    var command: KyroShortcutCommand { .enqueue(episode.id) }
}

struct ResumeKyroRadioIntent: KyroForegroundIntent {
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let title: LocalizedStringResource = "Resume Last Radio Station"
    static let description = IntentDescription("Open Kyro and resume the last available Internet Radio or IPTV music station.", categoryName: "Radio")
    var command: KyroShortcutCommand { .resumeRadio }
}

struct PlayKyroStationIntent: KyroForegroundIntent {
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let title: LocalizedStringResource = "Play Radio Station"
    static let description = IntentDescription("Choose a favorite or recently played station. Opens Kyro to play it.", categoryName: "Radio")
    @Parameter(title: "Station") var station: KyroRadioStationEntity
    static var parameterSummary: some ParameterSummary { Summary("Play \(\.$station) in Kyro") }
    var command: KyroShortcutCommand { .station(station.id) }
}

struct PlayKyroFavoriteChannelIntent: KyroForegroundIntent {
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let title: LocalizedStringResource = "Play Favorite Live TV Channel"
    static let description = IntentDescription("Open Kyro’s Live TV player for a visible favorite channel.", categoryName: "Live TV")
    @Parameter(title: "Favorite Channel") var channel: KyroFavoriteChannelEntity
    static var parameterSummary: some ParameterSummary { Summary("Play \(\.$channel) in Kyro") }
    var command: KyroShortcutCommand { .channel(channel.id) }
}

struct ControlKyroAudioIntent: KyroForegroundIntent {
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let title: LocalizedStringResource = "Control Kyro Audio"
    static let description = IntentDescription("Open Kyro and control the current Podcast or Radio session.", categoryName: "Playback")
    @Parameter(title: "Control") var control: KyroShortcutTransport
    static var parameterSummary: some ParameterSummary { Summary("\(\.$control) in Kyro") }
    var command: KyroShortcutCommand { .transport(control) }
}

struct SetKyroSleepTimerIntent: KyroForegroundIntent {
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let title: LocalizedStringResource = "Set Audio Sleep Timer"
    static let description = IntentDescription("Use 15, 30, 45, 60 or 90 minutes, or 0 to clear. Podcasts also accept −1 for end of episode; Radio accepts 120 minutes.", categoryName: "Playback")
    @Parameter(title: "Minutes") var minutes: Int
    static var parameterSummary: some ParameterSummary { Summary("Set sleep timer to \(\.$minutes) minutes") }
    var command: KyroShortcutCommand { .sleep(minutes) }
}

struct OpenKyroSportsIntent: KyroForegroundIntent {
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let title: LocalizedStringResource = "Open Sports Hub"
    var command: KyroShortcutCommand { .open(.sports) }
}

struct OpenKyroNewReleasesIntent: KyroForegroundIntent {
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let title: LocalizedStringResource = "Open Podcast New Releases"
    var command: KyroShortcutCommand { .open(.newReleases) }
}

struct OpenKyroGuideIntent: KyroForegroundIntent {
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let title: LocalizedStringResource = "Open TV Guide"
    var command: KyroShortcutCommand { .open(.guide) }
}
#endif
