import XCTest
@testable import CrateCore

final class NormalizerTests: XCTestCase {
    func same(_ a: (String, [String], Bool), _ b: (String, [String], Bool)) -> Bool {
        let ka = Normalizer.keys(title: a.0, artists: a.1, trustArtists: a.2)
        let kb = Normalizer.keys(title: b.0, artists: b.1, trustArtists: b.2)
        return ka.contains { x in kb.contains { x.matches($0) } }
    }

    func testFeaturingAndOrderIgnored() {
        XCTAssertTrue(same(("Song (feat. B)", ["A"], true), ("Song", ["B", "A"], false)))
        XCTAssertTrue(same(("Song ft. B", ["A"], true), ("song!", ["A & B"], false)))
        XCTAssertTrue(same(("Café", ["Ä"], true), ("cafe", ["a"], false)))
    }

    func testVersionsAreDistinct() {
        XCTAssertFalse(same(("Song", ["A"], true), ("Song (Extended Mix)", ["A"], false)))
        XCTAssertFalse(same(("Song - VIP", ["A"], true), ("Song", ["A"], false)))
        XCTAssertFalse(same(("Song (Sped Up)", ["A"], true), ("Song (Slowed)", ["A"], false)))
        XCTAssertFalse(same(("Song (X Remix)", ["A"], true), ("Song (Y Remix)", ["A"], false)))
    }

    func testSpotifyDashVersionMatchesParenthesized() {
        XCTAssertTrue(same(("Song - Extended Mix", ["A"], true), ("Song (Extended Mix)", ["A"], false)))
        XCTAssertTrue(same(("Song - Original Mix", ["A"], true), ("Song", ["A"], false)))
    }

    func testSoundCloudArtistDashTitle() {
        XCTAssertTrue(same(("Ipod Touch (Maymung Remix)", ["Ninajirachi"], true),
                           ("Ninajirachi - Ipod Touch (Maymung Remix)", ["Maymung"], false)))
    }

    func testLinkDetection() {
        let text = """
        https://open.spotify.com/intl-de/track/4uLU6hMCjMI75M1A2tKUQC?si=abc
        https://soundcloud.com/maymung/ninajirachiipodtouchmaymungremix?utm_source=x
        https://soundcloud.com/someone/sets/my-set
        https://music.apple.com/us/album/foo/123?i=456
        """
        let links = LinkDetector.detect(in: text)
        XCTAssertEqual(links.map(\.source), [.spotify, .soundcloud, .soundcloud, .appleMusic])
        XCTAssertEqual(links.map(\.kind), [.track, .track, .set, .track])
        XCTAssertEqual(links[0].canonical, "https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC")
        XCTAssertEqual(links[1].canonical, "https://soundcloud.com/maymung/ninajirachiipodtouchmaymungremix")
    }

    func testSanitize() {
        XCTAssertEqual(LibraryMover.sanitize("AC/DC - What?: \"Live\""), "AC-DC - What-- -Live-")
    }
}
