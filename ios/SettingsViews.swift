import SwiftUI
import AVFoundation

struct SettingsView: View {
    @EnvironmentObject var engine: SIPEngine
    @EnvironmentObject var contacts: ContactsStore
    @EnvironmentObject var settings: AppSettings
    @State private var confirmRemove = false
    @State private var applying = false

    @State private var recordingCount = 0                 // read when the page appears (also on coming back from the recordings), not on every redraw

    var body: some View {
        AppNavStack {
            List {
                Section {
                    Picker("Appearance", selection: $settings.appearance) {
                        ForEach(AppSettings.Appearance.allCases) { Text($0.label).tag($0) }
                    }
                } header: { Text("Look") }
                .listRowBackground(Theme.surface)

                Section("Calls") {
                    Toggle("Automatically start recording calls", isOn: $settings.autoRecord)
                    Toggle("Show calls in the Phone app", isOn: $settings.callsInPhoneApp)
                    NavigationLink("Advanced calls settings") { AdvancedCallsView() }
                    NavigationLink { RecordingsView() } label: {
                        ValueRow("Recordings", value: recordingCount == 0 ? "None" : "\(recordingCount)")
                    }
                }
                .listRowBackground(Theme.surface)

                Section {
                    Toggle("Use only Wi-Fi networks", isOn: $settings.wifiOnly)
                        .onChangeCompat(of: settings.wifiOnly) { _, _ in engine.reregisterAll() }
                    Toggle("Allow IPv6", isOn: $settings.allowIPv6)
                } header: { Text("Network") } footer: {
                    Text("IPv6 changes apply the next time L1ne starts.")
                }
                .listRowBackground(Theme.surface)

                Section {
                    TextField("Remote provisioning URL", text: $settings.provisioningURL)
                        .plainInput(.URL)
                    Button("Download & apply") { applying = true }
                        .disabled(Provisioning.configURL(from: settings.provisioningURL) == nil)
                } header: { Text("Advanced") } footer: {
                    Text("Fetches a Linphone-style configuration file once, shows you what it contains, and adds the accounts you confirm.")
                }
                .listRowBackground(Theme.surface)

                Section {
                    Toggle("Show status of contacts", isOn: $settings.presenceContacts)
                    Toggle("Show status in Recents", isOn: $settings.presenceRecents)
                } header: { Text("Presence") } footer: {
                    Text("Whether people are free or on a call, as your PBX reports it. It needs your PBX to share it, and it only covers people with a user@domain address.")
                }
                .listRowBackground(Theme.surface)

                Section {
                    Toggle("Push", isOn: $settings.pushEnabled)
                } header: { Text("Push") } footer: {
                    Text("Push wakes a locked iPhone for a call. It is on for the app but off for each account until you switch it on (the account's own settings, or a PBX setup code that carries it). Switching this off removes every account from the relay.")
                }
                .listRowBackground(Theme.surface)

                Section {
                    Toggle("Voicemail tab", isOn: $settings.showVoicemailTab)
                    Toggle("Voicemail button on keypad", isOn: $settings.showKeypadVoicemail)
                    Toggle("Notify me of new voicemail", isOn: $settings.voicemailNotify).disabled(true)
                } header: { Text("Voicemail") } footer: {
                    Text("Notifications for new voicemail are planned for later. Push today wakes the phone for calls; voicemail notifications are not wired to it yet.")
                }
                .listRowBackground(Theme.surface)

                Section("Contacts") {
                    NavigationLink("Contacts sync") { DirectorySourcesView() }
                    ValueRow("In L1ne", value: "\(contacts.contacts.count)")
                    Button("Remove all contacts from L1ne", role: .destructive) { confirmRemove = true }
                        .disabled(contacts.contacts.isEmpty)
                }
                .listRowBackground(Theme.surface)

                Section("Privacy") {
                    Label("L1ne has no access to your phone's contacts. Contacts arrive only through the imports and syncs you set up.", systemImage: "lock.shield")
                        .font(.footnote).foregroundStyle(Theme.muted)
                }
                .listRowBackground(Theme.surface)

                Section {
                    NavigationLink("SIP log") { SipLogView() }
                } header: { Text("Help") } footer: {
                    Text("What L1ne's phone engine sent and received recently, to find out why a call or sign-in didn't work. Passwords and encryption keys are removed.")
                }
                .listRowBackground(Theme.surface)

                Section("About") {
                    ValueRow("Version", value: VersionLabel.pretty(Bundle.main.infoDictionary?["L1neVersionLabel"] as? String ?? Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1"))
                    ValueRow("SIP engine", value: "PJSIP \(SIPEngine.version)")
                }
                .listRowBackground(Theme.surface)
            }
            .sheetPage("Settings", close: .doneBold)
            .onAppear { recordingCount = RecordingsView.files().count }
            .sheet(isPresented: $applying) { ProvisionSheet(initialLink: settings.provisioningURL) }
            .confirmationDialog("Remove all contacts from L1ne?", isPresented: $confirmRemove, titleVisibility: .visible) {
                Button("Remove all", role: .destructive) { contacts.removeAll() }
            } message: { Text("This only affects L1ne's own list, not your phone's contacts.") }
        }
    }
}

struct AdvancedCallsView: View {
    @EnvironmentObject var engine: SIPEngine
    @EnvironmentObject var settings: AppSettings
    @State private var codecs: [SIPEngine.Codec] = []

    var body: some View {
        List {
            Section {
                Toggle("Accept early media", isOn: $settings.acceptEarlyMedia)
                Toggle("Allow outgoing early media", isOn: $settings.allowOutgoingEarlyMedia)
            } header: { Text("Early media") } footer: {
                Text("Early media is audio the other side sends before the call is answered, such as a ringback tone or an announcement.")
            }
            .listRowBackground(Theme.surface)

            Section {
                ForEach(RingbackTone.allCases) { t in
                    Button {
                        settings.ringbackTone = t
                        RingbackPlayer.shared.preview(t)
                    } label: {
                        HStack {
                            Text(t.label).foregroundStyle(Theme.text)
                            Spacer()
                            if settings.ringbackTone == t { Image(systemName: "checkmark").foregroundStyle(Theme.brand) }
                        }
                    }
                }
            } header: { Text("Ringback tone") } footer: {
                Text("What you hear while the other phone is ringing. Most PBXes send no sound for that, so L1ne plays its own. Tap one to hear it.")
            }
            .listRowBackground(Theme.surface)

            Section {
                ForEach(codecs) { c in
                    Toggle(isOn: Binding(get: { !settings.codecsOff.contains(c.id) }, set: { on in
                        settings.codecsOff.removeAll { $0 == c.id }
                        if !on { settings.codecsOff.append(c.id) }
                        engine.applyCodecs()
                    })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(c.name).font(.headline)
                            Text(c.detail).font(.footnote).foregroundStyle(Theme.muted)
                        }
                    }
                }
                .onMove { from, to in
                    codecs.move(fromOffsets: from, toOffset: to)
                    settings.codecOrder = codecs.map(\.id)
                    engine.applyCodecs()
                }
            } header: { Text("Audio codecs") } footer: {
                Text("Drag to reorder: the codec at the top is offered first. Switch off any you don't want. Wideband G722 sounds best on most PBXes.")
            }
            .listRowBackground(Theme.surface)
        }
        .environment(\.editMode, .constant(.active))
        .l1nePage("Advanced calls settings")
        .onAppear { codecs = engine.availableCodecs() }
    }
}

struct RecordingsView: View {
    @State private var files = Self.files()
    @State private var player: AVAudioPlayer?
    @State private var playing: URL?

    static func files() -> [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: SIPEngine.recordingsFolder, includingPropertiesForKeys: [.fileSizeKey, .creationDateKey])) ?? []
        return all.filter { $0.pathExtension == "wav" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    var body: some View {
        List {
            ForEach(files, id: \.self) { url in
                HStack {
                    Button { toggle(url) } label: {
                        Image(systemName: playing == url ? "pause.circle.fill" : "play.circle.fill").font(.title2).foregroundStyle(Theme.brand)
                    }.buttonStyle(.plain)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title(url)).foregroundStyle(Theme.text)
                        Text(size(url)).font(.footnote).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    ShareFileButton(url: url) { Image(systemName: "square.and.arrow.up").foregroundStyle(Theme.brand) }
                }
                .listRowBackground(Theme.surface)
            }
            .onDelete { idx in
                for i in idx { try? FileManager.default.removeItem(at: files[i]) }
                files = Self.files()
            }
        }
        .overlay {
            if files.isEmpty {
                EmptyState("No recordings", systemImage: "waveform",
                                       description: Text("Record a call with the Record button while you're on it, or turn on automatic recording in Settings. Check your local laws about telling people you record."))
            }
        }
        .l1nePage("Recordings")
        .onDisappear { player?.stop() }
    }

    private static let fileDate: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"; return f }()

    private func title(_ url: URL) -> String {
        let n = url.deletingPathExtension().lastPathComponent.split(separator: "-", maxSplits: 2).map(String.init)
        guard n.count == 3 else { return url.lastPathComponent }
        let when = Self.fileDate.date(from: n[0] + "-" + n[1]).map { $0.formatted(date: .abbreviated, time: .shortened) } ?? n[0]
        return "\(n[2]) · \(when)"
    }

    private func size(_ url: URL) -> String {
        let b = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(b), countStyle: .file)
    }

    private func toggle(_ url: URL) {
        if playing == url { player?.stop(); playing = nil; return }
        player = try? AVAudioPlayer(contentsOf: url)
        player?.play()
        playing = player == nil ? nil : url
    }
}
