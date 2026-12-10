import Foundation

/// Timing rules for screening a scene, ported from desktop `playbackAdvance` and
/// `AudioPlayback.playBoard` so the iPad cuts and plays sound at the same moments.
public enum Playback {
    /// Desktop fades each board's sound out over this long when it is stopped (`FADE_OUT_IN_SECONDS`).
    public static let fadeOut: Double = 0.35

    /// The scene ends after the last board's duration or its sound, whichever is longer.
    public static func end(of file: ProjectFile) -> Double {
        guard let last = file.boards.last else { return 0 }
        return last.time + file.playbackDuration(of: last)
    }

    /// The board on screen at `ms` into the scene: the last one that has started.
    /// Boards are in time order, so this is a binary search: it runs every frame while playing
    /// and on every move of a scrub, in scenes of any length.
    public static func boardIndex(at ms: Double, in file: ProjectFile) -> Int? {
        let boards = file.boards
        guard let first = boards.first, first.time <= ms else { return nil }
        var lo = 0, hi = boards.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if boards[mid].time <= ms { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    /// One sound to start when a board comes up.
    public struct Cue: Equatable, Sendable {
        public var filename: String
        /// Seconds into the file to start from.
        public var offset: Double
        /// The cue belongs to the board coming up (restart it even if it's playing).
        public var isCurrent: Bool

        public init(filename: String, offset: Double, isCurrent: Bool) {
            self.filename = filename
            self.offset = offset
            self.isCurrent = isCurrent
        }
    }

    /// The sounds to start when board `index` comes up.
    ///
    /// Its own sound plays from the top. While screening (not when auditioning one board by
    /// stepping through), sounds of earlier boards still running at this board's start time
    /// join at the matching offset. `durations` gives loaded file lengths in seconds (desktop
    /// reads them from the decoded buffers); files missing from it haven't loaded and are skipped.
    public static func cues(forBoard index: Int, in file: ProjectFile, durations: [String: Double], auditioning: Bool) -> [Cue] {
        guard file.boards.indices.contains(index) else { return [] }
        let playing = file.boards[index]
        var cues: [Cue] = []
        for (i, board) in file.boards.enumerated() {
            guard let audio = board.audio, let seconds = durations[audio.filename] else { continue }
            if i == index {
                cues.append(Cue(filename: audio.filename, offset: 0, isCurrent: true))
            } else if !auditioning, board.time < playing.time, board.time + seconds * 1000 > playing.time {
                cues.append(Cue(filename: audio.filename, offset: (playing.time - board.time) / 1000, isCurrent: false))
            }
        }
        return cues
    }

    /// The sounds to start when playback resumes at `ms`, mid-board (after scrubbing): every
    /// sound still running at that moment, from the matching point. The board on screen's own
    /// sound counts as current. (Desktop can only start playback at a board's start.)
    public static func cues(at ms: Double, in file: ProjectFile, durations: [String: Double]) -> [Cue] {
        let current = boardIndex(at: ms, in: file)
        var cues: [Cue] = []
        for (i, board) in file.boards.enumerated() {
            guard let audio = board.audio, let seconds = durations[audio.filename],
                  board.time <= ms, ms < board.time + seconds * 1000 else { continue }
            cues.append(Cue(filename: audio.filename, offset: (ms - board.time) / 1000, isCurrent: i == current))
        }
        return cues
    }

    /// Desktop's file name for an added sound file: `<uid>-<original name>`.
    public static func addedFilename(uid: String, original: String) -> String { "\(uid)-\(original)" }

    /// The audio file types desktop lets you add.
    public static let allowedExtensions = ["wav", "mp3", "m4a", "mp4"]
}
