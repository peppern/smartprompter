import SmartPrompterCore
import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(Settings.providerKey) private var provider = Provider.anthropic.rawValue
    @AppStorage(Settings.modelKey) private var model = ""
    @AppStorage(Settings.visualKey) private var visualFeedback = true
    @State private var apiKey = ""

    private var selected: Provider { Provider(rawValue: provider) ?? .anthropic }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Provider", selection: $provider) {
                        ForEach(Provider.allCases) { Text($0.name).tag($0.rawValue) }
                    }
                    SecureField("API key", text: $apiKey)
                        .autocorrectionDisabled()
                    TextField("Model (\(selected.defaultModel))", text: $model)
                        .autocorrectionDisabled()
                } header: {
                    Text("Coach")
                } footer: {
                    Text("The key is stored in this phone's Keychain and sent only to \(selected.name).")
                }
                Section {
                    Toggle("Visual feedback", isOn: $visualFeedback)
                } footer: {
                    Text("Sends a small camera frame with each coaching update so the coach can comment on framing and eye contact.")
                }
            }
            .navigationTitle("Settings")
            .toolbar {
                Button("Done") {
                    Settings.setAPIKey(apiKey.trimmingCharacters(in: .whitespacesAndNewlines), for: selected)
                    dismiss()
                }
            }
            .onAppear { apiKey = Settings.apiKey(for: selected) }
            .onChange(of: provider) { old, _ in
                // Each provider keeps its own key and model.
                Settings.setAPIKey(apiKey.trimmingCharacters(in: .whitespacesAndNewlines), for: Provider(rawValue: old) ?? .anthropic)
                apiKey = Settings.apiKey(for: selected)
                model = ""
            }
        }
    }
}
