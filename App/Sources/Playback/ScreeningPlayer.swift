import AVFoundation
import SwiftUI
import StoryboardKit

/// Timed playback of the scene (desktop `startPlaying` / `playbackAdvance`): a clock runs from
/// the current board's start time, cuts to whichever board has started, starts board sounds as
/// each comes up and stops once the last board (or its sound) has finished.
@Observable
final class ScreeningPlayer {
    private(set) var isPlaying = false
    /// A finger is on the scrub bar.
    private(set) var scrubbing = false
    /// Milliseconds into the scene.
    private(set) var playhead: Double = 0
    /// Read each board's dialogue aloud as it comes up (desktop "Toggle speaking").
    var speaking = false
    /// Play a board's sound when you step onto it (desktop "Audition Board Audio").
    var audition = UserDefaults.standard.bool(forKey: ScreeningPlayer.auditionKey) {
        didSet { UserDefaults.standard.set(audition, forKey: Self.auditionKey) }
    }

    static let auditionKey = "enableBoardAudition"

    @ObservationIgnored weak var session: ProjectSession?
    @ObservationIgnored private var from: Double = 0
    @ObservationIgnored private var started = ContinuousClock.now
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var advancing = false
    @ObservationIgnored private var resumeAfterScrub = false
    @ObservationIgnored private let speech = AVSpeechSynthesizer()

    var end: Double { session.map { Playback.end(of: $0.file) } ?? 0 }

    func toggle() { isPlaying ? stop() : play() }

    func play() {
        guard let session, !session.boards.isEmpty, !isPlaying else { return }
        // Played to the end last time: go again from the top.
        if session.currentIndex == session.boards.count - 1, playhead >= end - 1 {
            advancing = true
            session.select(0)
            advancing = false
        }
        isPlaying = true
        // Carry on from the exact spot if the playhead is inside the board on screen (after a
        // pause or a scrub); otherwise from the board's start.
        let board = session.currentBoard
        let resumeAt = Playback.boardIndex(at: playhead, in: session.file) == session.currentIndex
            && playhead > (board?.time ?? 0) && playhead < end
        if resumeAt {
            rebase(at: playhead)
            session.sounds.play(Playback.cues(at: playhead, in: session.file, durations: session.sounds.durations))
        } else {
            rebase()
            startCurrentBoard()
        }
        UIApplication.shared.isIdleTimerDisabled = true
        loop = Task { [weak self] in
            while let self, self.isPlaying, !Task.isCancelled {
                self.tick()
                try? await Task.sleep(for: .milliseconds(15))
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
        guard isPlaying else { return }
        isPlaying = false
        session?.sounds.stopAll()
        speech.stopSpeaking(at: .immediate)
        UIApplication.shared.isIdleTimerDisabled = false
    }

    // MARK: Scrubbing

    func beginScrub() {
        guard !scrubbing else { return }
        scrubbing = true
        resumeAfterScrub = isPlaying
        stop()
    }

    /// Moves the playhead to `ms` and shows the board playing then.
    func scrub(to ms: Double) {
        guard let session else { return }
        let ms = min(max(0, ms), end)
        playhead = ms
        if let i = Playback.boardIndex(at: ms, in: session.file), i != session.currentIndex {
            advancing = true
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { session.select(i) }
            advancing = false
        }
    }

    func endScrub() {
        guard scrubbing else { return }
        scrubbing = false
        session?.updateAmbientTint()      // held back while scrubbing past boards
        if resumeAfterScrub { play() }
    }

    /// Called whenever the current board changes. While playing, a jump the clock didn't make
    /// (arrow keys, the scrub bar) restarts the clock from that board; while stopped, it
    /// auditions the board's sound if that's on.
    func boardChanged() {
        guard let session, let board = session.currentBoard, !advancing else { return }
        if isPlaying {
            rebase()
            session.sounds.stopAll()
            startCurrentBoard()
        } else {
            playhead = board.time
            if audition {
                session.sounds.play(Playback.cues(forBoard: session.currentIndex, in: session.file,
                                                  durations: session.sounds.durations, auditioning: true))
            }
        }
    }

    private func rebase(at ms: Double? = nil) {
        from = ms ?? session?.currentBoard?.time ?? 0
        started = .now
        playhead = from
    }

    private func tick() {
        guard let session else { return stop() }
        let elapsed = ContinuousClock.now - started
        let ms = from + Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
        if ms > end {
            playhead = end
            stop()
            return
        }
        playhead = ms
        if let i = Playback.boardIndex(at: ms, in: session.file), i != session.currentIndex {
            advancing = true
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { session.select(i) }
            advancing = false
            startCurrentBoard()
        }
    }

    private func startCurrentBoard() {
        guard let session else { return }
        session.sounds.play(Playback.cues(forBoard: session.currentIndex, in: session.file,
                                          durations: session.sounds.durations, auditioning: false))
        if speaking, let board = session.currentBoard, !board.dialogue.isEmpty {
            speak(board.dialogue)
        }
    }

    /// Reads the line after the last colon (dropping a "CHARACTER:" prefix), as desktop does.
    private func speak(_ dialogue: String) {
        speech.stopSpeaking(at: .immediate)
        let line = dialogue.split(separator: ":", omittingEmptySubsequences: false).last.map(String.init) ?? dialogue
        let utterance = AVSpeechUtterance(string: line.trimmingCharacters(in: .whitespacesAndNewlines))
        utterance.pitchMultiplier = 0.65
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.1
        speech.speak(utterance)
    }
}
