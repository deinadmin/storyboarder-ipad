import Foundation
import Testing
@testable import StoryboardKit

@Suite struct PlaybackTests {
    /// Four 1 s boards; board 0 has a 2.5 s sound, board 2 a 0.5 s one.
    private func scene() -> ProjectFile {
        var f = ProjectFile(aspectRatio: 16.0 / 9.0, defaultBoardTiming: 1000)
        f.boards = (0..<4).map { Board.make(index: $0) }
        f.boards[0].audio = BoardAudio(filename: "a.wav", duration: 2500)
        f.boards[2].audio = BoardAudio(filename: "c.wav", duration: 500)
        Timing.renumber(&f)
        return f
    }
    private let durations = ["a.wav": 2.5, "c.wav": 0.5]

    @Test func boardOnScreenIsTheLastStarted() {
        let f = scene()
        #expect(f.boards.map(\.time) == [0, 1000, 2000, 3000])
        #expect(Playback.boardIndex(at: 0, in: f) == 0)
        #expect(Playback.boardIndex(at: 999, in: f) == 0)
        #expect(Playback.boardIndex(at: 1000, in: f) == 1)
        #expect(Playback.boardIndex(at: 99_999, in: f) == 3)
    }

    /// The lookup is a binary search; it must agree with walking the boards in order, in a long
    /// scene with boards of mixed lengths.
    @Test func boardLookupInALongScene() {
        var f = ProjectFile(aspectRatio: 16.0 / 9.0, defaultBoardTiming: 1000)
        f.boards = (0..<1500).map { Board.make(index: $0) }
        for i in f.boards.indices where i % 7 == 0 { f.boards[i].duration = Double(200 + i % 5 * 300) }
        Timing.renumber(&f)
        func walk(_ ms: Double) -> Int? { f.boards.lastIndex { $0.time <= ms } }
        for ms in stride(from: -10.0, through: Playback.end(of: f) + 10, by: 137) {
            #expect(Playback.boardIndex(at: ms, in: f) == walk(ms))
        }
        for board in f.boards { #expect(Playback.boardIndex(at: board.time, in: f) == walk(board.time)) }
    }

    @Test func endsAfterLastBoardOrItsSound() {
        var f = scene()
        #expect(Playback.end(of: f) == 4000)
        f.boards[3].audio = BoardAudio(filename: "d.wav", duration: 3000)
        #expect(Playback.end(of: f) == 6000)
    }

    @Test func overlappingEarlierSoundJoinsAtOffset() {
        let f = scene()
        #expect(Playback.cues(forBoard: 0, in: f, durations: durations, auditioning: false)
                == [.init(filename: "a.wav", offset: 0, isCurrent: true)])
        #expect(Playback.cues(forBoard: 1, in: f, durations: durations, auditioning: false)
                == [.init(filename: "a.wav", offset: 1, isCurrent: false)])
        #expect(Playback.cues(forBoard: 2, in: f, durations: durations, auditioning: false)
                == [.init(filename: "a.wav", offset: 2, isCurrent: false), .init(filename: "c.wav", offset: 0, isCurrent: true)])
        // a.wav has ended by board 3 (2.5 s < 3 s).
        #expect(Playback.cues(forBoard: 3, in: f, durations: durations, auditioning: false).isEmpty)
    }

    @Test func auditioningPlaysOnlyTheBoardsOwnSound() {
        let f = scene()
        #expect(Playback.cues(forBoard: 1, in: f, durations: durations, auditioning: true).isEmpty)
        #expect(Playback.cues(forBoard: 2, in: f, durations: durations, auditioning: true)
                == [.init(filename: "c.wav", offset: 0, isCurrent: true)])
    }

    @Test func resumingMidBoardJoinsEverySoundStillRunning() {
        let f = scene()
        // 2.2 s: board 2 (from 2 s) is on screen; a.wav (0–2.5 s) and c.wav (2–2.5 s) still run.
        let cues = Playback.cues(at: 2200, in: f, durations: durations)
        #expect(cues.count == 2)
        #expect(cues[0].filename == "a.wav" && abs(cues[0].offset - 2.2) < 1e-9 && !cues[0].isCurrent)
        #expect(cues[1].filename == "c.wav" && abs(cues[1].offset - 0.2) < 1e-9 && cues[1].isCurrent)
        // At a board's start it matches the board cue rule.
        #expect(Playback.cues(at: 1000, in: f, durations: durations)
                == Playback.cues(forBoard: 1, in: f, durations: durations, auditioning: false))
        #expect(Playback.cues(at: 2600, in: f, durations: durations).isEmpty)
    }

    @Test func unloadedFilesAreSkipped() {
        let f = scene()
        #expect(Playback.cues(forBoard: 0, in: f, durations: [:], auditioning: false).isEmpty)
    }
}
