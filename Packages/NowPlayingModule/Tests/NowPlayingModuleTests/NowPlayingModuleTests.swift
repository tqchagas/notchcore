import Foundation
import NowPlayingModule
import Testing

struct NowPlayingModuleTests {
    @Test func parsesStandardAndMultiTimestampLRCLines() {
        let lrc = """
        [ti:Rooftop Rain]
        [ar:lo.cafe]
        [00:12.50]night unfolds
        [00:18.00][01:02.25]Turn the volume down a little
        [00:24.100]Let the quiet keep us close
        """

        let lines = LRCParser.parse(lrc)
        #expect(lines.count == 4)
        #expect(lines[0].text == "night unfolds")
        #expect(abs(lines[0].time - 12.5) < 0.01)
        #expect(lines[1].text == "Turn the volume down a little")
        #expect(abs(lines[1].time - 18.0) < 0.01)
        #expect(lines[2].text == "Let the quiet keep us close")
        #expect(abs(lines[2].time - 24.1) < 0.01)
        #expect(lines[3].text == "Turn the volume down a little")
        #expect(abs(lines[3].time - 62.25) < 0.01)
    }

    @Test func findsActiveLineIndexForPlaybackPosition() {
        let lines = [
            LyricsLine(time: 10.0, text: "Line 1"),
            LyricsLine(time: 20.0, text: "Line 2"),
            LyricsLine(time: 30.0, text: "Line 3")
        ]

        #expect(LRCParser.activeLineIndex(in: lines, at: 5.0) == nil)
        #expect(LRCParser.activeLineIndex(in: lines, at: 10.0) == 0)
        #expect(LRCParser.activeLineIndex(in: lines, at: 19.9) == 1) // within 0.18s lead offset
        #expect(LRCParser.activeLineIndex(in: lines, at: 25.0) == 1)
        #expect(LRCParser.activeLineIndex(in: lines, at: 40.0) == 2)
    }
}
