import SmartPrompterCore
import SwiftUI

/// Camera with the outline (before recording) or the prompter (while recording) on top.
/// Both sit at the top edge, next to the front camera, so reading them keeps the speaker's eyes near the lens.
struct RecordingView: View {
    let session: SessionController

    private var beats: [Beat] { session.outline.beats }
    private var beat: Beat? { beats.indices.contains(session.beatIndex) ? beats[session.beatIndex] : nil }
    private var isLastBeat: Bool { session.beatIndex + 1 >= beats.count }
    private var isOverTime: Bool { session.elapsed > Double(session.brief.targetMinutes * 60) }

    var body: some View {
        ZStack {
            CameraPreview(session: session.capture.session)
                .ignoresSafeArea()
            VStack(spacing: 12) {
                if session.phase == .ready {
                    outline
                } else {
                    prompter
                }
                Spacer(minLength: 0)
                if let message = session.message {
                    Text(message)
                        .font(.footnote)
                        .padding(10)
                        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
                }
                if !session.liveText.isEmpty {
                    Text(session.liveText)
                        .font(.callout)
                        .lineLimit(2, reservesSpace: false)
                        .truncationMode(.head)
                        .padding(10)
                        .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
                }
                controls
            }
            .padding()
        }
        .foregroundStyle(.white)
        .onAppear { keepScreenOn(true) }
        .onDisappear { keepScreenOn(false) }
    }

    // MARK: Before recording

    private var outline: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Your outline")
                .font(.title3.weight(.bold))
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(beats.enumerated()), id: \.offset) { index, beat in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text("\(index + 1)")
                                .font(.subheadline.weight(.bold).monospacedDigit())
                                .foregroundStyle(Color.cue)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(beat.title)
                                    .font(.headline)
                                ForEach(beat.points, id: \.self) { point in
                                    Text(point)
                                        .font(.subheadline)
                                        .foregroundStyle(.white.opacity(0.75))
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            Text((session.hearsCommands ? "Say “start recording” when you're ready, and “stop recording” to finish. " : "")
                + (session.isCoached
                    ? "Just talk. The prompter follows along and cues what's next."
                    : "Tap the prompter to move to the next beat."))
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.7))
        }
        .padding(18)
        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 20))
        .frame(maxHeight: 520, alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: While recording

    private var prompter: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 5) {
                ForEach(beats.indices, id: \.self) { index in
                    Capsule()
                        .fill(index <= session.beatIndex ? Color.cue : .white.opacity(0.3))
                        .frame(height: 4)
                }
            }
            HStack(alignment: .firstTextBaseline) {
                if let beat, beat.title != session.cue {
                    Text(beat.title.uppercased())
                        .font(.caption.weight(.bold))
                        .tracking(0.8)
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                }
                Spacer()
                if let note = session.note {
                    Text(note)
                        .font(.subheadline.weight(.bold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(Color.cue, in: Capsule())
                        .foregroundStyle(.black)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            Text(session.cue)
                .font(.system(size: 40, weight: .bold, design: .rounded))
                .minimumScaleFactor(0.5)
                .lineLimit(3)
                .contentTransition(.opacity)
                .id(session.cue)
            if let beat, !beat.points.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(beat.points.enumerated()), id: \.offset) { index, point in
                        let done = session.donePoints.contains(index)
                        Label(point, systemImage: done ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(done ? .white.opacity(0.45) : .white)
                            .strikethrough(done)
                    }
                }
            }
            if !session.isCoached, !isLastBeat {
                Label("Tap for next", systemImage: "hand.tap")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.6))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 20))
        .contentShape(Rectangle())
        .onTapGesture { session.nextBeat() }
        .animation(.snappy, value: session.beatIndex)
        .animation(.snappy, value: session.cue)
        .animation(.snappy, value: session.note)
        .animation(.snappy, value: session.donePoints)
    }

    private var controls: some View {
        HStack {
            Group {
                if session.phase == .ready {
                    Button("Back", systemImage: "chevron.left") { session.reset() }
                        .font(.body.weight(.medium))
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Circle().fill(.red).frame(width: 9, height: 9)
                                .opacity(session.phase == .recording ? 1 : 0)
                            Text(clock(session.elapsed))
                                .font(.title3.weight(.semibold).monospacedDigit())
                                .foregroundStyle(isOverTime ? Color.cue : .white)
                        }
                        Text("of \(session.brief.targetMinutes):00")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.7))
                    }
                }
            }
            .frame(width: 100, alignment: .leading)
            Spacer()
            recordButton
            Spacer()
            Text(session.wordsPerMinute.map { "\($0) wpm" } ?? "")
                .font(.subheadline.monospacedDigit())
                .frame(width: 100, alignment: .trailing)
        }
        .padding(.horizontal, 8)
        .frame(height: 84)
        .shadow(color: .black.opacity(0.5), radius: 4)
    }

    @ViewBuilder private var recordButton: some View {
        let ring = Circle().stroke(.white, lineWidth: 4).frame(width: 76, height: 76)
        switch session.phase {
        case .ready:
            Button {
                Task { await session.startRecording() }
            } label: {
                ring.overlay(Circle().fill(.red).padding(7))
            }
            .accessibilityLabel("Start recording")
        case .recording:
            Button {
                Task { await session.stopRecording() }
            } label: {
                ring.overlay(RoundedRectangle(cornerRadius: 8).fill(.red).frame(width: 32, height: 32))
            }
            .accessibilityLabel("Stop recording")
        default:
            ring.opacity(0.4).overlay(ProgressView().tint(.white))
        }
    }

    private func clock(_ seconds: Double) -> String {
        String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60)
    }

    private func keepScreenOn(_ on: Bool) {
        UIApplication.shared.isIdleTimerDisabled = on
    }
}
