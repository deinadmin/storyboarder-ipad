import AVFoundation
import StoryboardKit

/// One player per board sound file in the scene (desktop `AudioPlayback`'s `Tone.Players`).
@Observable
final class SoundBank {
    /// Loaded file lengths in seconds, by filename.
    private(set) var durations: [String: Double] = [:]
    /// Files that are referenced but couldn't be opened.
    private(set) var failed: Set<String> = []
    /// Downsampled peaks for drawing, by filename.
    private(set) var waveforms: [String: [Float]] = [:]
    /// The filename being previewed from the inspector, if any.
    private(set) var previewing: String?

    @ObservationIgnored private var players: [String: AVAudioPlayer] = [:]
    @ObservationIgnored private var loadingWaveforms: Set<String> = []
    @ObservationIgnored private var previewTask: Task<Void, Never>?

    /// Loads players for sounds the scene references and drops ones it no longer does.
    /// Returns true if anything new was loaded (so durations may have changed).
    @discardableResult
    func sync(_ file: ProjectFile, store: ProjectStore) -> Bool {
        let wanted = Set(file.boards.compactMap { $0.audio?.filename })
        for name in Array(players.keys) where !wanted.contains(name) {
            players[name]?.stop()
            players[name] = nil
            durations[name] = nil
        }
        failed.formIntersection(wanted)
        var loaded = false
        for name in wanted where players[name] == nil && !failed.contains(name) {
            guard let player = try? AVAudioPlayer(contentsOf: store.imageURL(name)) else {
                failed.insert(name)
                continue
            }
            player.prepareToPlay()
            players[name] = player
            durations[name] = player.duration
            loaded = true
        }
        return loaded
    }

    /// Forgets a file so the next sync reads it again (it was replaced on disk).
    func forget(_ name: String) {
        players[name]?.stop()
        players[name] = nil
        durations[name] = nil
        waveforms[name] = nil
        failed.remove(name)
    }

    /// Starts sounds as desktop `playBoard` does: the board's own sound restarts from the top,
    /// earlier sounds still running join at their offset unless already playing.
    func play(_ cues: [Playback.Cue]) {
        guard !cues.isEmpty else { return }
        Self.activatePlayback()
        for cue in cues {
            guard let player = players[cue.filename] else { continue }
            if cue.isCurrent || !player.isPlaying {
                player.stop()
                player.volume = 1
                player.currentTime = cue.offset
                player.play()
            }
        }
    }

    /// Fades out everything that's playing (desktop `stopAll` with the players' 0.35 s fade).
    func stopAll() {
        previewTask?.cancel()
        previewing = nil
        for player in players.values where player.isPlaying {
            player.setVolume(0, fadeDuration: Playback.fadeOut)
            Task {
                try? await Task.sleep(for: .seconds(Playback.fadeOut))
                if player.volume == 0 { player.stop() }
            }
        }
    }

    var isPlayingAnything: Bool { players.values.contains { $0.isPlaying } }

    /// Plays one file on its own from the top, for the inspector's play button.
    func preview(_ name: String) {
        stopAll()
        guard let player = players[name] else { return }
        Self.activatePlayback()
        player.volume = 1
        player.currentTime = 0
        player.play()
        previewing = name
        previewTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(player.duration))
            guard !Task.isCancelled else { return }
            self?.previewing = nil
        }
    }

    /// Reads the file's peaks in the background the first time it's asked for.
    func loadWaveform(_ name: String, store: ProjectStore) {
        guard waveforms[name] == nil, !loadingWaveforms.contains(name) else { return }
        loadingWaveforms.insert(name)
        let url = store.imageURL(name)
        Task {
            let peaks = await Task.detached(priority: .utility) { Waveform.peaks(of: url, count: 240) }.value
            loadingWaveforms.remove(name)
            waveforms[name] = peaks
        }
    }

    static func activatePlayback() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        if session.category != .playback {
            try? session.setCategory(.playback, mode: .default)
        }
        try? session.setActive(true)
        #endif
    }
}

enum Waveform {
    /// The loudest sample in each of `count` equal slices of the file, 0...1.
    nonisolated static func peaks(of url: URL, count: Int) -> [Float] {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: buffer)) != nil,
              let channels = buffer.floatChannelData else { return [] }
        let frames = Int(buffer.frameLength)
        let channelCount = Int(buffer.format.channelCount)
        let per = max(1, frames / max(count, 1))
        var out: [Float] = []
        out.reserveCapacity(count)
        var start = 0
        while start < frames {
            let end = min(frames, start + per)
            var peak: Float = 0
            for c in 0..<channelCount {
                let samples = channels[c]
                for i in start..<end { peak = max(peak, abs(samples[i])) }
            }
            out.append(min(peak, 1))
            start = end
        }
        return out
    }
}
