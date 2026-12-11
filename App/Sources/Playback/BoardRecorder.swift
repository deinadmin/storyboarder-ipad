import AVFoundation
import StoryboardKit

/// Records a board's sound from the microphone: a 3-2-1 countdown (600 ms a beat, as on
/// desktop), then 16-bit mono WAV until stopped.
@Observable
final class BoardRecorder {
    enum State: Equatable {
        case idle
        case countdown(Int)
        case recording
    }

    private(set) var state: State = .idle
    /// The board the take goes to (fixed when recording starts, like desktop).
    private(set) var boardUID: String?
    /// Recent input levels, 0...1, newest last.
    private(set) var levels: [Float] = []
    private(set) var elapsed: Double = 0
    var error: String?

    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var task: Task<Void, Never>?
    private let url = FileManager.default.temporaryDirectory.appending(path: "board-take.wav")

    var isBusy: Bool { state != .idle }

    func start(boardUID: String) async {
        guard state == .idle else { return }
        guard await AVAudioApplication.requestRecordPermission() else {
            error = "Storyboarder can’t use the microphone. Allow it in Settings › Apps › Storyboarder."
            return
        }
        do {
            #if os(iOS)
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try session.setActive(true)
            #endif
            try? FileManager.default.removeItem(at: url)
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
            ]
            let recorder = try AVAudioRecorder(url: url, settings: settings)
            recorder.isMeteringEnabled = true
            recorder.prepareToRecord()
            self.recorder = recorder
        } catch {
            self.error = "Couldn’t start recording: \(error.localizedDescription)"
            SoundBank.activatePlayback()
            return
        }
        self.boardUID = boardUID
        levels = []
        elapsed = 0
        task = Task { [weak self] in
            for n in [3, 2, 1] {
                self?.state = .countdown(n)
                try? await Task.sleep(for: .milliseconds(600))
                if Task.isCancelled { return }
            }
            guard let self, let recorder = self.recorder else { return }
            recorder.record()
            self.state = .recording
            while !Task.isCancelled, self.state == .recording {
                recorder.updateMeters()
                let power = recorder.averagePower(forChannel: 0)
                self.levels.append(min(1, max(0, pow(10, power / 20) * 1.6)))
                if self.levels.count > 120 { self.levels.removeFirst(self.levels.count - 120) }
                self.elapsed = recorder.currentTime
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    /// Ends the take. Returns the recorded file and its board, or nil if nothing was recorded.
    func stop() -> (url: URL, boardUID: String)? {
        let wasRecording = state == .recording
        let duration = recorder?.currentTime ?? 0
        task?.cancel()
        task = nil
        recorder?.stop()
        recorder = nil
        state = .idle
        SoundBank.activatePlayback()
        defer { boardUID = nil }
        guard wasRecording, duration > 0.05, let uid = boardUID else { return nil }
        return (url, uid)
    }

    func cancel() { _ = stop() }
}
