import SwiftUI
import UniformTypeIdentifiers
import StoryboardKit

/// The inspector's sound for the current board: record from the microphone (with desktop's
/// 3-2-1 countdown), add a file, play it, replace or remove it; its waveform against the
/// board's duration.
struct BoardAudioSection: View {
    @Environment(ProjectSession.self) private var session
    @State private var confirmRemove = false

    static let types: [UTType] = Playback.allowedExtensions.compactMap { UTType(filenameExtension: $0) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("AUDIO")
                    .font(Theme.mono(10, weight: .semibold))
                    .tracking(2)
                    .opacity(0.5)
                Spacer()
                Toggle(isOn: Binding(get: { session.screening.audition }, set: { session.screening.audition = $0 })) {
                    Text("Audition").font(.caption.weight(.semibold))
                }
                .toggleStyle(.button)
                .buttonStyle(.plain)
                .foregroundStyle(session.screening.audition ? Theme.tally : .secondary)
                .help("Play a board’s sound when you step onto it (⌥,)")
            }
            content
        }
        .confirmationDialog("Remove audio from this board?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove Audio", role: .destructive) { session.removeAudio() }
        } message: {
            Text("The file stays in the project’s images folder. You can undo this.")
        }
        .alert("Audio", isPresented: Binding(get: { session.audioError != nil }, set: { if !$0 { session.audioError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(session.audioError ?? "")
        }
    }

    @ViewBuilder private var content: some View {
        let recorder = session.recorder
        switch recorder.state {
        case .countdown(let n):
            HStack {
                Text("\(n)")
                    .font(.system(size: 34, weight: .bold, design: .monospaced))
                    .foregroundStyle(Theme.tally)
                    .contentTransition(.numericText(countsDown: true))
                    .animation(.snappy, value: n)
                Text("Get ready…").foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { recorder.cancel() }
            }
            .frame(height: 56)
        case .recording:
            VStack(alignment: .leading, spacing: 8) {
                LevelBars(levels: recorder.levels)
                    .frame(height: 44)
                HStack {
                    Circle().fill(.red).frame(width: 10, height: 10)
                    Text(String(format: "%.1fs", recorder.elapsed))
                        .font(Theme.mono(13, weight: .semibold))
                        .monospacedDigit()
                    Spacer()
                    Button {
                        Task { await session.stopRecording() }
                    } label: {
                        Label("Stop", systemImage: "stop.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                }
            }
        case .idle:
            if let board = session.currentBoard, let audio = board.audio {
                attached(audio, board: board)
            } else {
                HStack(spacing: 10) {
                    Button {
                        Task { await session.startRecording() }
                    } label: {
                        Label("Record", systemImage: "mic.fill").frame(maxWidth: .infinity)
                    }
                    Button {
                        session.audioImportRequested = true
                    } label: {
                        Label("Add File…", systemImage: "waveform.badge.plus").frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.glass)
                .controlSize(.large)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            }
        }
    }

    private func attached(_ audio: BoardAudio, board: Board) -> some View {
        let sounds = session.sounds
        let missing = sounds.failed.contains(audio.filename)
        let boardMs = session.file.duration(of: board)
        return VStack(alignment: .leading, spacing: 8) {
            if missing {
                Label("Can’t open \(audio.filename)", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            } else {
                WaveformView(peaks: sounds.waveforms[audio.filename] ?? [],
                             soundMs: audio.duration ?? 0, boardMs: boardMs)
                    .frame(height: 44)
                    .task(id: audio.filename) { sounds.loadWaveform(audio.filename, store: session.store) }
            }
            HStack(spacing: 10) {
                Button {
                    if sounds.previewing == audio.filename { sounds.stopAll() } else { sounds.preview(audio.filename) }
                } label: {
                    Image(systemName: sounds.previewing == audio.filename ? "stop.fill" : "play.fill")
                        .frame(width: 28, height: 28)
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.glass)
                .disabled(missing)
                .accessibilityLabel(sounds.previewing == audio.filename ? "Stop" : "Play Audio")
                VStack(alignment: .leading, spacing: 1) {
                    Text(audio.filename)
                        .font(.caption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let ms = audio.duration {
                        Text(String(format: "%.2fs", ms / 1000) + (ms > boardMs + 1 ? " · runs past the board" : ""))
                            .font(Theme.mono(10))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                Menu {
                    Button { Task { await session.startRecording() } } label: { Label("Record Again", systemImage: "mic") }
                    Button { session.audioImportRequested = true } label: { Label("Replace with File…", systemImage: "waveform.badge.plus") }
                    Divider()
                    Button(role: .destructive) { confirmRemove = true } label: { Label("Remove Audio", systemImage: "trash") }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title3)
                }
                .accessibilityLabel("Audio Options")
            }
        }
    }
}

/// The sound's peaks, drawn to scale against the board's duration (a marker where the board ends).
struct WaveformView: View {
    var peaks: [Float]
    var soundMs: Double
    var boardMs: Double

    var body: some View {
        Canvas { ctx, size in
            let span = max(soundMs, boardMs, 1)
            let soundW = size.width * soundMs / span
            let mid = size.height / 2
            if !peaks.isEmpty, soundW > 0 {
                let step = soundW / CGFloat(peaks.count)
                var path = Path()
                for (i, p) in peaks.enumerated() {
                    let h = max(1, CGFloat(p) * size.height)
                    path.addRect(CGRect(x: CGFloat(i) * step, y: mid - h / 2, width: max(1, step * 0.7), height: h))
                }
                ctx.fill(path, with: .color(Theme.tally))
            } else {
                ctx.fill(Path(CGRect(x: 0, y: mid - 0.5, width: soundW, height: 1)), with: .color(Theme.tally.opacity(0.5)))
            }
            let boardX = size.width * boardMs / span
            ctx.fill(Path(CGRect(x: boardX - 0.75, y: 0, width: 1.5, height: size.height)),
                     with: .color(.primary.opacity(0.45)))
        }
        .background(RoundedRectangle(cornerRadius: 10).fill(.primary.opacity(0.04)))
        .accessibilityHidden(true)
    }
}

/// Live input level while recording, scrolling right to left.
struct LevelBars: View {
    var levels: [Float]

    var body: some View {
        Canvas { ctx, size in
            let count = 120
            let step = size.width / CGFloat(count)
            let mid = size.height / 2
            for (i, level) in levels.suffix(count).reversed().enumerated() {
                let h = max(1, CGFloat(level) * size.height)
                let x = size.width - CGFloat(i + 1) * step
                ctx.fill(Path(CGRect(x: x, y: mid - h / 2, width: max(1, step * 0.7), height: h)), with: .color(.red))
            }
        }
        .background(RoundedRectangle(cornerRadius: 10).fill(.primary.opacity(0.04)))
        .accessibilityHidden(true)
    }
}
