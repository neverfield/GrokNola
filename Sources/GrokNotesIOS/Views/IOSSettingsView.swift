import GrokNotesCore
import SwiftUI

struct IOSSettingsView: View {
    @EnvironmentObject private var state: IOSAppState
    @EnvironmentObject private var usage: UsageLedger
    @EnvironmentObject private var templateCatalog: TemplateCatalog
    @Environment(\.dismiss) private var dismiss

    @AppStorage("myName") private var myName = ""
    @AppStorage("chatModel") private var chatModel = Prefs.defaultModel
    @AppStorage("language") private var language = "en"
    @AppStorage("liveTranscription") private var liveTranscription = true
    @AppStorage("iosAudioMode") private var iosAudioMode = Prefs.IOSAudioMode.measurement.rawValue
    @AppStorage("keepAudio") private var keepAudio = false
    @AppStorage("consentConfirmation") private var consentConfirmation = true
    @AppStorage("inferNames") private var inferNames = true
    @AppStorage("autoTag") private var autoTag = true
    @AppStorage("defaultTemplate") private var defaultTemplate = SummaryTemplate.generalID
    @AppStorage("calendarSource") private var calendarSource = CalendarChoice.automatic.rawValue

    @State private var apiKeyInput = ""
    @State private var hasStoredKey = false
    @State private var testingConnection = false
    @State private var connectionMessage: String?
    @State private var connectionSucceeded: Bool?
    @State private var knownPeople: [String] = []

    private static let languages: [(code: String, label: String)] = [
        ("en", "English"),
        ("", "Auto-detect"),
        ("es", "Spanish"),
        ("fr", "French"),
        ("de", "German"),
        ("it", "Italian"),
        ("pt", "Portuguese"),
        ("ja", "Japanese"),
        ("ko", "Korean"),
        ("zh", "Chinese"),
    ]

    private var appleCalendarOn: Binding<Bool> {
        Binding(
            get: { calendarSource != CalendarChoice.none.rawValue },
            set: { enabled in
                calendarSource = enabled ? CalendarChoice.apple.rawValue : CalendarChoice.none.rawValue
                if enabled {
                    Task { _ = await state.requestCalendarAccess() }
                } else {
                    state.refreshCalendar()
                }
            }
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                apiKeySection
                identitySection
                recordingSection
                modelsSection
                calendarAndSpeakersSection
                usageSection
            }
            .scrollContentBackground(.hidden)
            .background(GrokColors.paper)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear {
                let stored = XAIClient.storedAPIKey() ?? ""
                apiKeyInput = stored
                hasStoredKey = !stored.isEmpty
                knownPeople = Prefs.knownPeople
                state.refreshCalendar()
            }
        }
    }

    private var apiKeySection: some View {
        Section {
            SecureField("xai-…", text: $apiKeyInput)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .listRowBackground(GrokColors.paper2)

            HStack {
                Button("Save Key") {
                    let trimmed = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    state.saveAPIKey(trimmed)
                    hasStoredKey = state.hasAPIKey
                    connectionMessage = hasStoredKey ? "Saved to Keychain." : "Cleared from Keychain."
                    connectionSucceeded = true
                }
                .foregroundStyle(GrokColors.amberText)

                Spacer()

                Button {
                    Task { await testConnection() }
                } label: {
                    if testingConnection {
                        ProgressView()
                    } else {
                        Text("Test Connection")
                    }
                }
                .disabled(apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || testingConnection)
            }
            .listRowBackground(GrokColors.paper2)

            if let connectionMessage {
                Label(
                    connectionMessage,
                    systemImage: connectionSucceeded == true ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                )
                .font(GrokTypography.meta)
                .foregroundStyle(connectionSucceeded == true ? GrokColors.success : GrokColors.error)
                .listRowBackground(GrokColors.paper2)
            }
        } header: {
            Text("xAI API Key")
        } footer: {
            Text("Stored only in this iPhone's Keychain. Audio and transcripts are sent directly to api.x.ai.")
        }
    }

    private var identitySection: some View {
        Section {
            TextField("Your full name", text: $myName)
                .textContentType(.name)
                .textInputAutocapitalization(.words)
                .listRowBackground(GrokColors.paper2)
        } header: {
            Text("Your Name")
        } footer: {
            Text("Used to label \"Me\" and match your voice when you introduce yourself in room recordings.")
        }
    }

    private var recordingSection: some View {
        Section {
            Toggle(isOn: $liveTranscription) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Live transcription")
                    Text(liveTranscription
                        ? "Streams live text & intro chips (~$0.30/hr)."
                        : "Batch-only: records locally, transcribes on stop (~$0.10/hr).")
                        .font(GrokTypography.meta)
                        .foregroundStyle(GrokColors.inkMuted)
                }
            }
            .tint(GrokColors.accent)
            .listRowBackground(GrokColors.paper2)

            Picker("Room mic mode", selection: $iosAudioMode) {
                ForEach(Prefs.IOSAudioMode.allCases) { mode in
                    Text(mode.label).tag(mode.rawValue)
                }
            }
            .listRowBackground(GrokColors.paper2)

            Toggle(isOn: $consentConfirmation) {
                Text("Confirm consent before recording")
            }
            .tint(GrokColors.accent)
            .disabled(PilotBuild.isOn)
            .listRowBackground(GrokColors.paper2)

            Toggle(isOn: $keepAudio) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Keep audio after writing notes")
                    Text("When off, local WAV files are deleted once notes finish.")
                        .font(GrokTypography.meta)
                        .foregroundStyle(GrokColors.inkMuted)
                }
            }
            .tint(GrokColors.accent)
            .listRowBackground(GrokColors.paper2)
        } header: {
            Text("Recording")
        } footer: {
            Text("Conference table (Measurement) disables automatic voice suppression so people across a table stay clear. Local WAV audio is always recorded as a safety net.")
        }
    }

    private var modelsSection: some View {
        Section("Models & Notes") {
            Picker("Notes model", selection: $chatModel) {
                ForEach(Prefs.notesModels, id: \.self) { model in
                    Text(model).tag(model)
                }
            }
            .listRowBackground(GrokColors.paper2)

            Picker("Language", selection: $language) {
                ForEach(Self.languages, id: \.code) { item in
                    Text(item.label).tag(item.code)
                }
            }
            .listRowBackground(GrokColors.paper2)

            Picker("Default template", selection: $defaultTemplate) {
                ForEach(templateCatalog.all) { template in
                    Text(template.name).tag(template.id)
                }
            }
            .listRowBackground(GrokColors.paper2)

            Toggle("Auto-tag meetings", isOn: $autoTag)
                .tint(GrokColors.accent)
                .listRowBackground(GrokColors.paper2)
        }
    }

    private var calendarAndSpeakersSection: some View {
        Section {
            Toggle(isOn: appleCalendarOn) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Apple Calendar attendee hints")
                    Text(calendarStatusText)
                        .font(GrokTypography.meta)
                        .foregroundStyle(GrokColors.inkMuted)
                }
            }
            .tint(GrokColors.accent)
            .listRowBackground(GrokColors.paper2)

            Toggle("Infer speaker names from transcript", isOn: $inferNames)
                .tint(GrokColors.accent)
                .listRowBackground(GrokColors.paper2)

            NavigationLink {
                RememberedPeopleView(people: $knownPeople)
            } label: {
                HStack {
                    Text("Remembered people")
                    Spacer()
                    Text("\(knownPeople.count)")
                        .foregroundStyle(GrokColors.inkMuted)
                }
            }
            .listRowBackground(GrokColors.paper2)
        } header: {
            Text("Calendar & Speakers")
        } footer: {
            Text("Apple Calendar reads any Google, Exchange, or iCloud calendars synced to iOS Settings with no extra sign-in.")
        }
    }

    private var usageSection: some View {
        let now = Date()
        let dayStart = Calendar.current.startOfDay(for: now)
        let weekStart = Calendar.current.date(byAdding: .day, value: -7, to: now) ?? dayStart
        let monthStart = Calendar.current.date(byAdding: .day, value: -30, to: now) ?? dayStart
        return Section("Estimated API Usage") {
            usageRow("Today", amount: usage.total(since: dayStart))
            usageRow("Last 7 days", amount: usage.total(since: weekStart))
            usageRow("Last 30 days", amount: usage.total(since: monthStart))
            usageRow("All time", amount: usage.total(since: nil))
        }
    }

    private func usageRow(_ label: String, amount: Double) -> some View {
        HStack {
            Text(label)
                .foregroundStyle(GrokColors.ink)
            Spacer()
            Text(amount.usd)
                .font(.callout.monospacedDigit())
                .foregroundStyle(GrokColors.inkMuted)
        }
        .listRowBackground(GrokColors.paper2)
    }

    private var calendarStatusText: String {
        if !appleCalendarOn.wrappedValue { return "Off" }
        return state.calendarAuthorized ? "Connected — uses invitee names for transcription & speakers" : "Tap to grant Calendar access"
    }

    private func testConnection() async {
        let key = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        state.saveAPIKey(key)
        hasStoredKey = true
        testingConnection = true
        defer { testingConnection = false }
        do {
            let count = try await XAIClient(apiKey: key).listModelCount()
            connectionMessage = "Connected (\(count) models available)."
            connectionSucceeded = true
        } catch {
            connectionMessage = error.localizedDescription
            connectionSucceeded = false
        }
    }
}

private struct RememberedPeopleView: View {
    @Binding var people: [String]

    var body: some View {
        List {
            if people.isEmpty {
                Text("Names you confirm on speakers are remembered here on this device.")
                    .foregroundStyle(GrokColors.inkMuted)
                    .listRowBackground(GrokColors.paper2)
            } else {
                ForEach(people, id: \.self) { name in
                    Text(name)
                        .foregroundStyle(GrokColors.ink)
                        .listRowBackground(GrokColors.paper2)
                }
                .onDelete { offsets in
                    for index in offsets.sorted(by: >) {
                        let name = people[index]
                        people = Prefs.removing(name, from: people)
                    }
                    Prefs.knownPeople = people
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(GrokColors.paper)
        .navigationTitle("Remembered People")
    }
}
