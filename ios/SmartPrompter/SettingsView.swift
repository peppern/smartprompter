import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(Settings.visualKey) private var visualFeedback = true
    @AppStorage(Settings.captionsKey) private var captions = true
    @AppStorage(Settings.voiceKey) private var voiceControl = true
    @State private var server = Settings.serverURL
    @State private var token = Settings.token

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("http://your-mac:8788", text: $server)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Access token", text: $token)
                } header: {
                    Text("Server")
                } footer: {
                    Text("The SmartPrompter server plans your outline and coaches you while you record. Without it you get a basic outline and advance by tapping.")
                }
                Section {
                    Toggle("Visual feedback", isOn: $visualFeedback)
                } footer: {
                    Text("Sends a small camera frame with each coaching update so the coach can comment on framing and eye contact.")
                }
                Section {
                    Toggle("Voice control", isOn: $voiceControl)
                } footer: {
                    Text("Say “start recording” and “stop recording” instead of touching the phone, and “redo that” to take a line again.")
                }
                Section {
                    Toggle("Captions", isOn: $captions)
                } footer: {
                    Text("Shows what you say as text in the finished video.")
                }
            }
            .navigationTitle("Settings")
            .toolbar {
                Button("Done") {
                    UserDefaults.standard.set(server.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Settings.serverKey)
                    Settings.setToken(token.trimmingCharacters(in: .whitespacesAndNewlines))
                    dismiss()
                }
            }
        }
    }
}
