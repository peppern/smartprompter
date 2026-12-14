import AVKit
import SmartPrompterCore
import SwiftUI

/// The finished video, ready to post, with how the take went and what was said.
struct ReviewView: View {
    let session: SessionController
    @State private var player: AVPlayer?
    @State private var showOriginal = false

    private var words: Int { session.transcript.split(whereSeparator: \.isWhitespace).count }
    /// The finished video unless the speaker switched to the original.
    private var shownEdit: URL? { showOriginal ? nil : session.editedURL }
    private var shownURL: URL? { shownEdit ?? session.takeURL }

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
                    if session.editedURL != nil {
                        Picker("Version", selection: $showOriginal) {
                            Text("Finished").tag(false)
                            Text("Original").tag(true)
                        }
                        .pickerStyle(.segmented)
                    }
                    switch session.editing {
                    case .idle:
                        EmptyView()
                    case .working:
                        Label {
                            Text("Polishing your video…")
                        } icon: {
                            ProgressView().controlSize(.small)
                        }
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    case .done:
                        if let summary = session.editSummary {
                            Label {
                                Text(summary).foregroundStyle(.secondary)
                            } icon: {
                                Image(systemName: "scissors").foregroundStyle(Color.cue)
                            }
                            .font(.subheadline)
                        }
                        if !session.editTitle.isEmpty || !session.editDescription.isEmpty {
                            VStack(alignment: .leading, spacing: 14) {
                                if !session.editTitle.isEmpty { copyable("Title", session.editTitle, font: .headline) }
                                if !session.editDescription.isEmpty { copyable("Description", session.editDescription, font: .subheadline) }
                            }
                            .padding(14)
                            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
                        }
                        Button(session.savedToPhotos ? "Saved to Photos" : "Save to Photos",
                               systemImage: session.savedToPhotos ? "checkmark" : "square.and.arrow.down") {
                            Task { await session.saveToPhotos() }
                        }
                        .font(.subheadline.weight(.medium))
                        .disabled(session.savedToPhotos)
                    case .failed:
                        Text("Couldn't polish this take, so here's the original.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    if let message = session.message {
                        Label(message, systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.orange)
                    }
                    HStack(spacing: 10) {
                        if shownEdit != nil {
                            stat(clock(session.editedLength), "\(clock(session.removedLength.rounded())) removed")
                        } else {
                            stat(clock(session.elapsed), "of \(session.brief.targetMinutes):00")
                        }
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
                        if session.kept.isEmpty {
                            Text(session.transcript.isEmpty ? "Nothing was transcribed." : session.transcript)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Tap a passage to cut it or put it back.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            Text(editableTranscript)
                                .environment(\.openURL, OpenURLAction { url in
                                    if let index = Int(url.absoluteString.dropFirst("passage:".count)), passages.indices.contains(index) {
                                        session.toggle(passages[index])
                                    }
                                    return .handled
                                })
                                .disabled(session.editing != .done)
                            if session.hasChanges {
                                Button("Update video", systemImage: "arrow.triangle.2.circlepath") { session.applyChanges() }
                                    .buttonStyle(.borderedProminent)
                                    .foregroundStyle(.black)
                                    .disabled(session.editing != .done || !session.kept.contains(true))
                            }
                        }
                    }
                }
                .padding(20)
            }
            .navigationTitle("Your take")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("New video") { session.reset() }
                }
                if let url = shownURL {
                    ToolbarItem(placement: .primaryAction) {
                        ShareLink(item: url)
                    }
                }
            }
            .task(id: "\(shownURL?.path ?? "") \(session.editVersion)") {
                player = shownURL.map { AVPlayer(url: $0) }
            }
        }
    }

    private var passages: [Passage] { Cuts.passages(session.words, kept: session.kept) }

    /// The transcript with each passage a link that toggles it; cut passages are struck through.
    private var editableTranscript: AttributedString {
        var text = AttributedString()
        for (index, passage) in passages.enumerated() {
            var piece = AttributedString(session.words[passage.words].map(\.text).joined(separator: " ") + " ")
            piece.link = URL(string: "passage:\(index)")
            piece.foregroundColor = passage.kept ? .primary : .secondary
            if !passage.kept { piece.strikethroughStyle = .single }
            text += piece
        }
        return text
    }

        private func clock(_ seconds: Double) -> String {
        String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60)
    }

    /// Text to paste into a post, selectable, with a button that copies it.
    private func copyable(_ label: String, _ text: String, font: Font) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(label).font(.caption).foregroundStyle(.secondary)
                Text(text).font(font).textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Copy \(label.lowercased())", systemImage: "doc.on.doc") { UIPasteboard.general.string = text }
                .labelStyle(.iconOnly)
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
