import AVKit
import SwiftUI

/// Playback of the take with how it went and what was said.
struct ReviewView: View {
    let session: SessionController
    @State private var player: AVPlayer?

    private var words: Int { session.transcript.split(whereSeparator: \.isWhitespace).count }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if let player {
                        VideoPlayer(player: player)
                            .aspectRatio(9 / 16, contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 16))
                            .frame(maxWidth: .infinity, maxHeight: 420)
                    }
                    if let message = session.message {
                        Label(message, systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.orange)
                    }
                    HStack(spacing: 10) {
                        stat(String(format: "%d:%02d", Int(session.elapsed) / 60, Int(session.elapsed) % 60), "of \(session.brief.targetMinutes):00")
                        stat("\(words)", "words")
                        stat(session.elapsed > 0 ? "\(Int(Double(words) / session.elapsed * 60))" : "0", "per minute")
                    }
                    section("Outline") {
                        ForEach(Array(session.outline.beats.enumerated()), id: \.offset) { index, beat in
                            let reached = index <= session.beatIndex
                            Label(beat.title, systemImage: reached ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(reached ? .primary : .secondary)
                        }
                    }
                    section("Transcript") {
                        Text(session.transcript.isEmpty ? "Nothing was transcribed." : session.transcript)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(20)
            }
            .navigationTitle("Your take")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("New video") { session.reset() }
                }
                if let url = session.takeURL {
                    ToolbarItem(placement: .primaryAction) {
                        ShareLink(item: url)
                    }
                }
            }
            .onAppear {
                if let url = session.takeURL { player = AVPlayer(url: url) }
            }
        }
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.title2.weight(.semibold).monospacedDigit())
            Text(label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            content()
        }
    }
}
