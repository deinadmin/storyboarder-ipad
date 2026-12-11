import SwiftUI
import StoryboardKit

/// Board sound: adding a file, recording, removing, and keeping players and durations in step.
extension ProjectSession {
    /// Copies a chosen file into `images/` as `<uid>-<name>` and puts it on the current board.
    func addAudioFile(_ source: URL) async {
        guard let board = currentBoard, !recorder.isBusy else { return }
        let uid = board.uid
        let name = Playback.addedFilename(uid: uid, original: source.lastPathComponent)
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        do {
            try await store.copyIntoImages(from: source, as: name)
        } catch {
            audioError = "Couldn’t add “\(source.lastPathComponent)”: \(error.localizedDescription)"
            return
        }
        setAudio(name, onBoard: uid)
    }

    func startRecording() async {
        guard let board = currentBoard else { return }
        screening.stop()
        sounds.stopAll()
        await recorder.start(boardUID: board.uid)
        if let message = recorder.error { audioError = message; recorder.error = nil }
    }

    /// Saves the take as `<uid>-audio-<ms>.wav`, the name desktop gives recordings.
    func stopRecording() async {
        guard let take = recorder.stop() else { return }
        let name = Filenames.audio(uid: take.boardUID)
        do {
            try await store.copyIntoImages(from: take.url, as: name)
        } catch {
            audioError = "Couldn’t save the recording: \(error.localizedDescription)"
            return
        }
        setAudio(name, onBoard: take.boardUID)
    }

    /// Takes the sound off the current board. The file stays in `images/`, as on desktop.
    func removeAudio() {
        sounds.stopAll()
        recordBoards { file.boards[currentIndex].audio = nil }
    }

    private func setAudio(_ name: String, onBoard uid: String) {
        guard let i = index(of: uid) else { return }
        sounds.forget(name)
        sounds.stopAll()
        recordBoards { file.boards[i].audio = BoardAudio(filename: name) }
    }

    /// Loads newly referenced sounds and writes their lengths into `board.audio.duration`
    /// (desktop `updateAudioDurations`), which playback and the PDF's scene time use.
    func refreshSounds() {
        sounds.sync(file, store: store)
        var changed = false
        for i in file.boards.indices {
            guard var audio = file.boards[i].audio, let seconds = sounds.durations[audio.filename] else { continue }
            let ms = seconds * 1000
            if audio.duration.map({ abs($0 - ms) > 0.5 }) ?? true {
                audio.duration = ms
                file.boards[i].audio = audio
                changed = true
            }
        }
        if changed { metadataChanged() }
    }

    /// Space and the Play menu item: start or pause, entering the screening room first.
    func togglePlayback() {
        if mode == .screening { screening.toggle() } else { mode = .screening }
    }

    /// Leaves Play for the mode it was opened from.
    func leavePlay() {
        guard mode == .screening else { return }
        mode = modeBeforePlay
    }

    /// Leaving the screening room stops playback; entering it starts.
    func modeChanged(from old: WorkspaceMode) {
        if mode == .screening, old != .screening {
            modeBeforePlay = old
            screening.play()
        }
        if mode == .shotGenerator {
            if selecting { setSelecting(false) }
            if let uid = currentBoard?.uid { shotGenerator?.follow(uid) }
        }
        if mode != .screening, old == .screening {
            screening.stop()
            catchUpCanvas()
        }
    }
}
