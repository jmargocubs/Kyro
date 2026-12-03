#if KYRO_LABS_RELEASE_HOST_CHECKS
import Foundation

@main
enum KyroLabsReleaseHostChecks {
    static func main() {
        let variant = CommandLine.arguments.dropFirst().first
        let labs = variant == "labs" || variant == "remapped"
        let expectedBundle = variant == "remapped" ? "test.signer.remapped"
            : (labs ? "com.cubbiestream.kyro.labs" : "com.cubbiestream.kyro")
        let expectedNamespace = labs ? "com.cubbiestream.kyrolabs" : "com.cubbiestream.kyro"
        precondition(Bundle.main.bundleIdentifier == expectedBundle)
        precondition(KyroInstallationIdentity.isLabs == labs)
        precondition(KyroInstallationIdentity.isLabsBundle("com.cubbiestream.kyro.labs.Widgets"))
        precondition(!KyroInstallationIdentity.isLabsBundle("com.cubbiestream.kyro.labsother"))
        precondition(KyroInstallationIdentity.keychainService == expectedNamespace)
        precondition(KyroInstallationIdentity.keychainSuffix == expectedNamespace + ".shared")
        precondition(KyroWidgetContainer.canonical == "group." + expectedNamespace)
        precondition(SiloURLScheme.isAppURL(URL(string: "kyrolabs://downloads")!) == labs)
        precondition(SiloURLScheme.isAppURL(URL(string: "kyro://downloads")!) == !labs)
        precondition(SiloURLScheme.isAppURL(URL(string: "silo://downloads")!) == !labs)
        let stableGroup = "group.com.cubbiestream.kyro"
        let labsGroup = "group.com.cubbiestream.kyrolabs"
        if labs {
            precondition(KyroWidgetContainer.candidateGroups(profile: [stableGroup, labsGroup],
                                                             signature: [stableGroup, labsGroup]) == [labsGroup])
        } else {
            precondition(KyroWidgetContainer.candidateGroups(profile: [stableGroup], signature: [stableGroup]) == [stableGroup])
        }
        print("PASS: \(variant ?? "unknown") runtime identity, URL handling and widget container selection")
    }
}
#endif
