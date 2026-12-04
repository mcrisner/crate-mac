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

    func testPromoRemovedVersionsKept() {
        for (a, b) in [("X (Letch Hard Edit) [FREE DL]", "X (Letch Hard Edit)"), ("X (Y Remix) Free DL", "X (Y Remix)"), ("[PREMIERE] A - B", "A - B"),
                       ("X (OFFICIAL MUSIC VIDEO)", "X"), ("X (Y Remix) [SUPPORTED BY Z]", "X (Y Remix)"), ("X (Out Now)", "X"),
                       ("X (feat. A) [VIP]", "X (feat. A) [VIP]"), ("Free Download", "Free Download"), ("Out Now", "Out Now"),
                       ("II. Zealots of Stockholm [Free Information]", "II. Zealots of Stockholm [Free Information]")] {
            XCTAssertEqual(Normalizer.withoutPromo(a), b)
        }
    }

    func testSetLinksAndMissingNote() {
        let p = LinkDetector.parse("https://soundcloud.com/a/sets/b/s-XyZ?si=1")!
        XCTAssertEqual(p.kind, .set); XCTAssertEqual(p.url.absoluteString, "https://soundcloud.com/a/sets/b/s-XyZ")
        XCTAssertEqual(LinkDetector.parse("https://soundcloud.com/a/sets/b")!.url.path, "/a/sets/b")
        XCTAssertNil(SoundCloudResolver.missingNote(total: 5, read: 5))
        XCTAssertTrue(SoundCloudResolver.missingNote(total: 5, read: 3)!.contains("2 couldn't"))
    }

    func testSanitize() {
        XCTAssertEqual(LibraryMover.sanitize("AC/DC - What?: \"Live\""), "AC-DC - What-- -Live-")
    }
}

final class RekordboxXMLTests: XCTestCase {
    func testLocationEncoding() {
        XCTAssertEqual(RekordboxXML.location(for: "/Users/m/Music/library/$uicideboy$ - Avalon (Remix) #1 & Co.mp3"),
                       "file://localhost/Users/m/Music/library/%24uicideboy%24%20-%20Avalon%20%28Remix%29%20%231%20%26%20Co.mp3")
        XCTAssertEqual(RekordboxXML.location(for: "/a/Café.m4a"), "file://localhost/a/Caf%C3%A9.m4a")
    }

    func testEscape() {
        XCTAssertEqual(RekordboxXML.escape("A & \"B\" <C>"), "A &amp; &quot;B&quot; &lt;C&gt;")
    }
}
