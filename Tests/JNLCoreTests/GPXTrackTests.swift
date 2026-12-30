import Foundation
import Testing
@testable import JNLCore

struct GPXTrackTests {
    private func parse(_ text: String) throws -> GPXTrack { try GPXTrack(data: Data(text.utf8)) }

    @Test func namespacesZonesWaypointsAndLiteralText() throws {
        let track = try parse("""
        <?xml version="1.0" encoding="UTF-8"?>
        <g:gpx xmlns:g="http://www.topografix.com/GPX/1/1" version="1.1" xmlns:x="urn:test">
        <g:wpt lat="0.01" lon="-0.02"><g:time>2096-03-01T00:10:55+00:30</g:time><g:name>試験 &amp; «北», %1$@</g:name></g:wpt>
        <g:trk><g:trkseg>
        <g:trkpt lat="0.03" lon="0.04"><g:time>2096-02-29T23:41:03.125Z</g:time><x:name>Ignore</x:name></g:trkpt>
        <g:trkpt lat="0" lon="0"><g:time>2096-02-29T23:41:05Z</g:time></g:trkpt>
        <g:trkpt lat="0" lon="0"><g:time>2096-02-29T19:42:00-04:00</g:time><g:name><![CDATA[<Test>]]></g:name></g:trkpt>
        </g:trkseg></g:trk></g:gpx>
        """)
        #expect(track.skipped == 0)
        #expect(track.match("2096-03-01 05:10", offset: 330)?.place == "試験 & «北», %1$@")
        #expect(track.match("2096-02-29 23:41", offset: 0)?.place == "0.03, 0.04")
        #expect(track.match("2096-02-29 18:42", offset: -300)?.place == "<Test>")
        #expect(track.match("2096-02-29", offset: 0) == nil)
        #expect(track.match("2096-02-29 05:10", offset: 330) == nil)
        #expect(track.match("2096-03-01 05:10", offset: .max) == nil)
    }

    @Test func noGuessesAcrossGapsSegmentsOrDuplicateTimes() throws {
        let track = try parse("""
        <gpx xmlns="http://www.topografix.com/GPX/1/0" version="1.0"><trk><trkseg>
        <trkpt lat="0" lon="0"><time>2096-03-01T01:00:00Z</time></trkpt>
        <trkpt lat="0" lon="1"><time>2096-03-01T01:00:00Z</time></trkpt>
        <trkpt lat="0" lon="2"><time>2096-03-01T01:22:00Z</time></trkpt>
        </trkseg><trkseg>
        <trkpt lat="0" lon="3"><time>2096-03-01T01:22:30Z</time></trkpt>
        <trkpt lat="0" lon="4"><time>2096-03-01T01:31:00Z</time></trkpt>
        </trkseg></trk></gpx>
        """)
        for minute in ["00", "01", "12", "22", "23", "30"] {
            #expect(track.match("2096-03-01 01:" + minute, offset: 0) == nil)
        }
        #expect(track.match("2096-03-01 01:31", offset: 0)?.place == "0, 4")
    }

    @Test func invalidCoordinatesDatesAndUnsupportedItemsAreCounted() throws {
        let track = try parse("""
        <gpx version="1.1"><rte><rtept lat="0" lon="1"/></rte><trk><trkseg>
        <trkpt lat="1" lon="2"/>
        <trkpt lat="-91" lon="2"><time>2096-03-01T01:23:00Z</time></trkpt>
        <trkpt lat="0" lon="NaN"><time>2096-03-01T01:23:00Z</time></trkpt>
        <trkpt lat="0" lon="2"><time>2096-03-01T01:23:00</time></trkpt>
        <trkpt lat="0" lon="2"><time>2096-02-30T01:23:00Z</time></trkpt>
        <trkpt lat="0" lon="2"><time>2096-03-01T01:23:00+14:01</time></trkpt>
        <trkpt lat="0" lon="2"><time>2096-03-01T01:23:00Z</time><time>2096-03-01T01:24:00Z</time></trkpt>
        <trkpt lat="0" lon="2"><time>2096-03-01T01:23:00Z</time></trkpt>
        <trkpt lat="0" lon="1"><time>2096-03-01T01:20:00Z</time></trkpt>
        </trkseg></trk></gpx>
        """)
        #expect(track.skipped == 9)
        #expect(track.match("2096-03-01 01:20", offset: 0) == nil)
        #expect(track.match("2096-03-01 01:23", offset: 0)?.place == "0, 2")
    }

    @Test func rejectsCorruptionDeclarationsAndExcessiveWork() throws {
        for text in [
            "<gpx version=\"1.1\"><trk>",
            "<gpx version=\"2.0\"/>",
            "<gpx version=\"1.0\" xmlns=\"urn:test\"/>",
            "<!DOCTYPE gpx [<!ENTITY a 'ab'><!ENTITY b '&a;&a;'>]><gpx version=\"1.0\">&b;</gpx>",
            "<!DOCTYPE gpx SYSTEM 'urn:test'><gpx version=\"1.1\"/>",
            "<gpx version=\"1.1\">" + String(repeating: "<x>", count: 40) + String(repeating: "</x>", count: 40) + "</gpx>",
            "<gpx version=\"1.1\">" + String(repeating: "<wpt/>", count: 50_001) + "</gpx>"
        ] {
            #expect(throws: Error.self) { try parse(text) }
        }
        #expect(throws: Error.self) { try GPXTrack(data: Data(repeating: 32, count: (8 << 20) + 1)) }
    }
}
