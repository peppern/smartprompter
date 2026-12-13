import SwiftUI

@main
struct SmartPrompterApp: App {
    @State private var session = SessionController()

    var body: some Scene {
        WindowGroup {
            Group {
                switch session.phase {
                case .setup, .planning:
                    SetupView(session: session)
                case .ready, .starting, .recording, .finishing:
                    RecordingView(session: session)
                case .review:
                    ReviewView(session: session)
                }
            }
            .preferredColorScheme(.dark)
            .tint(Color.cue)
        }
    }
}

extension Color {
    /// The app's one accent: the selected state, progress, and the coach's notes.
    static let cue = Color.yellow
}
