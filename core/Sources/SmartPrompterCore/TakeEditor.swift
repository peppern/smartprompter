import AVFoundation

/// Applies a cut list to a recorded take.
public enum TakeEditor {
    struct EditorError: LocalizedError {
        var errorDescription: String?
    }

    /// Writes a new movie made of the `ranges` of `source`, back to back, at source quality. The source is left untouched.
    public static func export(_ source: URL, keeping ranges: [TimeSpan], to destination: URL) async throws {
        let asset = AVURLAsset(url: source)
        let composition = AVMutableComposition()
        for type in [AVMediaType.video, .audio] {
            for track in try await asset.loadTracks(withMediaType: type) {
                guard let part = composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                    throw EditorError(errorDescription: "Can't build the edited video.")
                }
                let (transform, available) = try await track.load(.preferredTransform, .timeRange)
                part.preferredTransform = transform
                var cursor = CMTime.zero
                for range in ranges {
                    let wanted = CMTimeRange(
                        start: CMTime(seconds: range.start, preferredTimescale: 600),
                        end: CMTime(seconds: range.end, preferredTimescale: 600)
                    )
                    // Tracks can be a little shorter than the file; keep every track's cuts on the same clock.
                    let present = wanted.intersection(available)
                    if !present.isEmpty {
                        try part.insertTimeRange(present, of: track, at: cursor + present.start - wanted.start)
                    }
                    cursor = cursor + wanted.duration
                }
            }
        }
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw EditorError(errorDescription: "Can't export the edited video.")
        }
        try? FileManager.default.removeItem(at: destination)
        try await session.export(to: destination, as: .mov)
    }
}
