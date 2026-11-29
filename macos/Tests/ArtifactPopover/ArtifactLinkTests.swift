import Foundation
import Testing
@testable import Ghostty

private let prod: Set<String> = ["ghostty-phil"]
private let test: Set<String> = ["ghostty-phil", "ghostty-phil-test"]
private let id = "0123456789abcdef01234567"

struct ArtifactLinkTests {
    /// ag gates card links on these; widget links only reach sandboxed builds.
    @Test func surfacesAdvertiseArtifactAndWidgetCards() {
        #expect(ArtifactLink.surfaceEnvironment == ["GHOSTTY_PHIL_ARTIFACT": "1", "GHOSTTY_PHIL_ARTIFACT_WIDGET": "1"])
    }

    @Test func opensValidLinks() {
        #expect(ArtifactLink.classify("ghostty-phil://artifact/\(id)", schemes: prod) == .open(id: id))
        #expect(ArtifactLink.classify("ghostty-phil-test://artifact/\(id)", schemes: test) == .open(id: id))
        #expect(ArtifactLink.classify("Ghostty-Phil://artifact/\(id)", schemes: prod) == .open(id: id))
    }

    @Test func otherBuildsSchemeIsClaimedButRejected() {
        #expect(ArtifactLink.classify("ghostty-phil-test://artifact/\(id)", schemes: prod) == .rejected)
    }

    @Test(arguments: [
        "ghostty-phil://artifact/",
        "ghostty-phil://artifact",
        "ghostty-phil://artifact/0123456789ABCDEF01234567",
        "ghostty-phil://artifact/0123456789abcdef0123456",
        "ghostty-phil://artifact/0123456789abcdef012345678",
        "ghostty-phil://artifact/0123456789abcdef0123456g",
        "ghostty-phil://artifact/\(id)/",
        "ghostty-phil://artifact/\(id)?x=1",
        "ghostty-phil://artifact/\(id)#frag",
        "ghostty-phil://artifact/../\(id)",
        "ghostty-phil://artifact/%30123456789abcdef01234567",
        "ghostty-phil://Artifact/\(id)",
        "ghostty-phil://artifact:80/\(id)",
        "ghostty-phil://user@artifact/\(id)",
        "ghostty-phil://%61rtifact/\(id)",
        "ghostty-phil://artifact\(id)",
        "ghostty-phil:artifact/\(id)",
        "ghostty-phil:///artifact/\(id)",
        "ghostty-phil-test:artifact/\(id)",
    ])
    func malformedLinksAreClaimed(_ url: String) {
        #expect(ArtifactLink.classify(url, schemes: prod) == .rejected)
    }

    @Test(arguments: [
        "https://artifact/\(id)",
        "ghostty-phil://copy?pid=1&gen=2&block=3",
        "ghostty-phil://focus?tty=/dev/ttys001",
        "/tmp/artifact/\(id)",
        "richblock-local://app/artifacts/\(id)/index.html",
    ])
    func otherLinksFallThrough(_ url: String) {
        #expect(ArtifactLink.classify(url, schemes: prod) == .notOurs)
    }

    @Test func idAndVersionValidation() {
        #expect(ArtifactLink.isValidID(id))
        #expect(!ArtifactLink.isValidID(String(id.dropLast()) + "G"))
        #expect(!ArtifactLink.isValidID(""))
        #expect(ArtifactLink.isValidVersion("1.2.3-rc_1"))
        #expect(!ArtifactLink.isValidVersion(".."))
        #expect(!ArtifactLink.isValidVersion("a/b"))
        #expect(!ArtifactLink.isValidVersion(String(repeating: "a", count: 65)))
    }
}

@MainActor
struct ArtifactLinkRouterTests {
    @Test func onlyOSC8ClicksFromASurfaceOpen() {
        let url = "ghostty-phil://artifact/\(id)"
        #expect(ArtifactLinkRouter.decide(url, isOSC8: true, hasView: true, schemes: prod) == .open(id: id))
        #expect(ArtifactLinkRouter.decide(url, isOSC8: false, hasView: true, schemes: prod) == .drop)
        #expect(ArtifactLinkRouter.decide(url, isOSC8: true, hasView: false, schemes: prod) == .drop)
        #expect(ArtifactLinkRouter.decide("ghostty-phil://artifact/x", isOSC8: true, hasView: true, schemes: prod) == .drop)
        #expect(ArtifactLinkRouter.decide("https://example.com", isOSC8: true, hasView: true, schemes: prod) == .notOurs)
    }

    @Test func externalOpensAreAlwaysDropped() {
        #expect(ArtifactLinkRouter.handleExternal("ghostty-phil://artifact/\(id)"))
        #expect(ArtifactLinkRouter.handleExternal("ghostty-phil-test://artifact/\(id)"))
        #expect(ArtifactLinkRouter.handleExternal("ghostty-phil://artifact/bogus"))
        #expect(!ArtifactLinkRouter.handleExternal("ghostty-phil://focus?tty=ttys001"))
    }

    @Test func nonOSC8ClickIsClaimedWithoutOpening() {
        // No view: nothing to open, but the link must still be claimed.
        #expect(ArtifactLinkRouter.handleClick("ghostty-phil://artifact/\(id)", isOSC8: false, view: nil))
        #expect(ArtifactLinkRouter.handleClick("ghostty-phil://artifact/\(id)", isOSC8: true, view: nil))
        #expect(!ArtifactLinkRouter.handleClick("https://example.com", isOSC8: true, view: nil))
    }
}
