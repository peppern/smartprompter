import SmartPrompterCore
import SwiftUI

/// Where the speaker says what the video is about.
struct SetupView: View {
    @Bindable var session: SessionController
    @State private var showingSettings = false
    @State private var hasCoach = Settings.coach != nil
    @FocusState private var editing: Bool

    private var isPlanning: Bool { session.phase == .planning }
    private var canPlan: Bool {
        !isPlanning && !session.brief.context.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("What's this video about?")
                        .font(.title2.weight(.semibold))
                    briefEditor
                    lengthPicker
                    if let message = session.message {
                        Label(message, systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.orange)
                    }
                }
                .padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom) { planButton }
            .navigationTitle("SmartPrompter")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Settings", systemImage: "gearshape") { showingSettings = true }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { editing = false }
                }
            }
            .sheet(isPresented: $showingSettings, onDismiss: { hasCoach = Settings.coach != nil }) {
                SettingsView()
            }
        }
    }

    private var briefEditor: some View {
        TextEditor(text: $session.brief.context)
            .focused($editing)
            .font(.body)
            .scrollContentBackground(.hidden)
            .padding(12)
            .frame(minHeight: 200)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
            .overlay(alignment: .topLeading) {
                if session.brief.context.isEmpty {
                    Text("Who it's for, the points you want to hit, the tone. Rough notes are fine.")
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 17)
                        .padding(.vertical, 20)
                        .allowsHitTesting(false)
                }
            }
    }

    private var lengthPicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("How long?")
                .font(.headline)
            HStack(spacing: 8) {
                ForEach([1, 2, 3, 5, 10], id: \.self) { minutes in
                    let selected = session.brief.targetMinutes == minutes
                    Button("\(minutes) min") { session.brief.targetMinutes = minutes }
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(selected ? Color.cue : Color(.secondarySystemBackground), in: Capsule())
                        .foregroundStyle(selected ? .black : .primary)
                }
            }
        }
    }

    private var planButton: some View {
        VStack(spacing: 10) {
            if !hasCoach {
                Text("No API key yet, so you'll get a basic outline and no live coaching. Add one in Settings.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            Button {
                editing = false
                Task { await session.plan() }
            } label: {
                HStack(spacing: 8) {
                    if isPlanning { ProgressView().tint(.black) }
                    Text(isPlanning ? "Planning…" : "Plan my video")
                }
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 54)
                .background(canPlan || isPlanning ? Color.cue : Color(.secondarySystemBackground), in: Capsule())
                .foregroundStyle(canPlan || isPlanning ? Color.black : Color.secondary)
            }
            .disabled(!canPlan)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.bar)
    }
}
