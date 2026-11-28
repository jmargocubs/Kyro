#if os(iOS) || os(tvOS)
import AppIntents

/// Siri's in-app search. On Apple TV, a short press of the Siri button while
/// Silo is open, or "Search in Silo", routes the spoken term here.
///
/// tvOS has no `.system.search` schema macro, so both platforms conform to
/// `ShowInAppSearchResultsIntent` directly. The protocol already runs the
/// intent in the app's foreground process.
struct SearchInSiloIntent: ShowInAppSearchResultsIntent {
    #if os(iOS)
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    #endif
    static let title: LocalizedStringResource = "shell.searchIntent.title"
    static let description = IntentDescription("shell.searchIntent.description")
    static let searchScopes: [StringSearchScope] = [.general, .movies, .tv]

    @Parameter(title: "shell.searchIntent.term", requestValueDialog: "shell.searchIntent.prompt")
    var criteria: StringSearchCriteria

    @MainActor
    func perform() async throws -> some IntentResult {
        if let url = SiriSearchLink.url(term: criteria.term) {
            SiloDeepLinkCoordinator.shared.receive(url)
        }
        return .result()
    }
}

struct SiloAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: SearchInSiloIntent(),
            phrases: [
                "Search \(.applicationName)",
                "Search in \(.applicationName)",
                "Find something on \(.applicationName)",
            ],
            shortTitle: "shell.searchIntent.shortTitle",
            systemImageName: "magnifyingglass"
        )
        #if os(iOS)
        AppShortcut(intent: ResumeKyroPodcastIntent(), phrases: ["Resume my podcast in \(.applicationName)"],
                    shortTitle: "Resume Podcast", systemImageName: "headphones")
        AppShortcut(intent: ResumeKyroRadioIntent(), phrases: ["Play radio in \(.applicationName)"],
                    shortTitle: "Resume Radio", systemImageName: "radio")
        AppShortcut(intent: OpenKyroSportsIntent(), phrases: ["Open sports in \(.applicationName)"],
                    shortTitle: "Open Sports", systemImageName: "trophy")
        AppShortcut(intent: OpenKyroNewReleasesIntent(), phrases: ["Show new podcasts in \(.applicationName)"],
                    shortTitle: "New Podcasts", systemImageName: "sparkles")
        AppShortcut(intent: OpenKyroGuideIntent(), phrases: ["Open TV guide in \(.applicationName)"],
                    shortTitle: "TV Guide", systemImageName: "calendar")
        #endif
    }
}
#endif
