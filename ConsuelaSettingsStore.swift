import Cocoa
import SwiftUI
import AVFoundation

// MARK: - Navigation & Domain Models
enum SettingsTab: String, CaseIterable, Identifiable {
    case connections = "connections"
    case characters = "characters"
    case agents = "carnivore_agents"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .connections: return "Connections"
        case .characters: return "Characters"
        case .agents: return "Agent Links"
        }
    }

    var icon: String {
        switch self {
        case .connections: return "bolt.horizontal.circle.fill"
        case .characters: return "person.2.crop.square.stack.fill"
        case .agents: return "cpu.fill"
        }
    }
}

enum ConnectionCheckState: Equatable {
    case idle
    case testing
    case connected(String)
    case failed(String)
}

struct CharacterItem: Identifiable, Equatable {
    let id: String
    let name: String
    let subtitle: String
    let builtin: Bool
    let wakeWords: [String]
    let wakeHint: String
    let defaultSay: String
    let glowColorHex: String
    let hasVoiceRef: Bool
    let idlePath: String
    let refAudioPath: String
    let wakeAckPath: String
    let spriteCount: Int

    var accentColor: Color {
        Color(hex: glowColorHex) ?? Color(red: 0.45, green: 0.72, blue: 1.0)
    }

    var primaryWakePhrase: String {
        if let first = wakeWords.first, !first.isEmpty { return first }
        return name.lowercased()
    }

    static func fromDict(_ d: [String: Any]) -> CharacterItem? {
        guard let id = d["id"] as? String, !id.isEmpty else { return nil }
        let walkCount = ((d["walk_paths"] as? [String]) ?? []).count
        let talkCount = ((d["talk_paths"] as? [String]) ?? []).count
        let thinkCount = ((d["think_paths"] as? [String]) ?? []).count
        return CharacterItem(
            id: id,
            name: (d["name"] as? String) ?? id.capitalized,
            subtitle: (d["subtitle"] as? String) ?? "",
            builtin: (d["builtin"] as? Bool) ?? false,
            wakeWords: (d["wake_words"] as? [String]) ?? [id],
            wakeHint: (d["wake_hint"] as? String) ?? "say '\(id)'",
            defaultSay: (d["default_say"] as? String) ?? "Hello there.",
            glowColorHex: (d["glow_color_hex"] as? String) ?? "#7CC6FE",
            hasVoiceRef: (d["has_voice_ref"] as? Bool) ?? false,
            idlePath: (d["idle_path"] as? String) ?? "",
            refAudioPath: (d["ref_audio_path"] as? String) ?? "",
            wakeAckPath: (d["wake_ack_path"] as? String) ?? "",
            spriteCount: walkCount + talkCount + thinkCount + (((d["idle_path"] as? String)?.isEmpty == false) ? 1 : 0)
        )
    }
}

struct PinnedAgentInfo: Equatable {
    let sessionId: String
    let label: String
    let project: String
    let company: String
    let agentType: String
    let tmuxSession: String

    var scopeBreadcrumb: String {
        let parts = [company, project].filter { !$0.isEmpty }
        return parts.isEmpty ? sessionId : parts.joined(separator: " › ")
    }

    func toDict() -> [String: Any] {
        [
            "session_id": sessionId,
            "label": label,
            "project": project,
            "company": company,
            "agent_type": agentType,
            "tmux_session": tmuxSession,
        ]
    }

    static func fromDict(_ d: [String: Any]) -> PinnedAgentInfo? {
        let sid = ((d["session_id"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty else { return nil }
        return PinnedAgentInfo(
            sessionId: sid,
            label: ((d["label"] as? String) ?? sid).trimmingCharacters(in: .whitespacesAndNewlines),
            project: ((d["project"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            company: ((d["company"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            agentType: ((d["agent_type"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            tmuxSession: ((d["tmux_session"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }
}

struct CarnivoreCompany: Identifiable, Equatable {
    let id: String
    let name: String
}

struct CarnivoreProject: Identifiable, Equatable {
    let id: String
    let name: String
    let companyId: String
    let companyName: String
    let path: String
}

struct CarnivoreAgentItem: Identifiable, Equatable {
    let id: String
    let label: String
    let project: String
    let companyId: String
    let companyName: String
    let bucket: String
    let status: String
    let agentType: String
    let tmuxSession: String

    var isActive: Bool {
        let b = bucket.lowercased()
        let s = status.lowercased()
        return b == "live" || b == "active" || s == "working" || s == "running" || s == "active" || s == "idle" || s == "waiting"
    }

    var isSleeping: Bool {
        let b = bucket.lowercased()
        let s = status.lowercased()
        return b == "asleep" || b == "closed" || s == "asleep" || s == "sleeping" || s == "stopped" || s == "closed"
    }

    var statusLabel: String {
        if isSleeping { return "Asleep · auto-wakes" }
        let s = status.lowercased()
        if s == "working" || s == "running" { return "Working" }
        if isActive { return "Live" }
        if !status.isEmpty { return status.capitalized }
        if !bucket.isEmpty { return bucket.capitalized }
        return "Ready"
    }
}

struct CarnivoreLaunchProfile: Identifiable, Equatable {
    let id: String
    let label: String
    let model: String
    let isDefault: Bool

    var displayTitle: String {
        model.isEmpty ? label : "\(label) · \(model)"
    }
}

// MARK: - Color Hex Helper
extension Color {
    init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let val = UInt32(s, radix: 16) else { return nil }
        self.init(
            red: Double((val >> 16) & 0xFF) / 255.0,
            green: Double((val >> 8) & 0xFF) / 255.0,
            blue: Double(val & 0xFF) / 255.0
        )
    }
}

// MARK: - Audio Player Delegate Bridge
private final class VoiceDemoAudioDelegate: NSObject, AVAudioPlayerDelegate {
    var onFinish: (() -> Void)?
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async { [weak self] in
            self?.onFinish?()
        }
    }
    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        DispatchQueue.main.async { [weak self] in
            self?.onFinish?()
        }
    }
}

// MARK: - Observable Settings Store
final class ConsuelaSettingsStore: ObservableObject {
    let backendURL: String
    private let onCharactersChanged: () -> Void

    @Published var selectedTab: SettingsTab = .connections
    @Published var backendOnline: Bool = true

    // Home Assistant state
    @Published var haEnabled: Bool = true
    @Published var haUrl: String = ""
    @Published var haTokenInput: String = ""
    @Published var hasHaToken: Bool = false
    @Published var haTokenSource: String = ""
    @Published var haTestState: ConnectionCheckState = .idle

    // Carnivore state
    @Published var cvEnabled: Bool = true
    @Published var cvUrl: String = ""
    @Published var cvTokenInput: String = ""
    @Published var hasCvToken: Bool = false
    @Published var cvTokenSource: String = ""
    @Published var cvProject: String = "Home"
    @Published var cvProfile: String = "antigravity"
    @Published var cvTestState: ConnectionCheckState = .idle

    // AI & Speech keys state
    @Published var orKeyInput: String = ""
    @Published var hasOrKey: Bool = false
    @Published var orKeySource: String = ""
    @Published var orModel: String = "google/gemini-2.5-flash-lite"
    @Published var dgKeyInput: String = ""
    @Published var hasDgKey: Bool = false
    @Published var dgKeySource: String = ""

    // Save bar state
    @Published var isSaving: Bool = false
    @Published var saveMessage: String = ""
    @Published var saveIsError: Bool = false

    // Characters gallery state
    @Published var characters: [CharacterItem] = []
    @Published var pluginsDir: String = ""
    @Published var charBannerMessage: String = ""
    @Published var charBannerIsError: Bool = false
    @Published var playingCharId: String? = nil
    @Published var loadingDemoCharId: String? = nil

    // Carnivore Agent Liaison state
    @Published var characterAgents: [String: PinnedAgentInfo] = [:]
    @Published var cvCompanies: [CarnivoreCompany] = []
    @Published var cvProjects: [CarnivoreProject] = []
    @Published var cvAgents: [CarnivoreAgentItem] = []
    @Published var cvLaunchProfiles: [CarnivoreLaunchProfile] = []
    @Published var selectedCharId: String = "consuela"
    @Published var selectedCompanyId: String = "__all__"
    @Published var selectedProjectName: String = "__all__"
    @Published var agentSearchText: String = ""
    @Published var isLoadingAgents: Bool = false
    @Published var agentStatusMessage: String = ""
    @Published var agentStatusIsError: Bool = false

    // New Agent Sheet state
    @Published var showNewAgentSheet: Bool = false
    @Published var newAgentProject: String = ""
    @Published var newAgentProfileId: String = "antigravity"
    @Published var newAgentName: String = ""
    @Published var isCreatingAgent: Bool = false
    @Published var newAgentError: String = ""

    // Audio playback
    private var audioPlayer: AVAudioPlayer?
    private let audioDelegate = VoiceDemoAudioDelegate()
    private var imageCache: [String: NSImage] = [:]

    init(backendURL: String, onCharactersChanged: @escaping () -> Void) {
        self.backendURL = backendURL
        self.onCharactersChanged = onCharactersChanged
        self.audioDelegate.onFinish = { [weak self] in
            DispatchQueue.main.async {
                self?.playingCharId = nil
                self?.audioPlayer = nil
            }
        }
    }

    // MARK: - Derived Summaries
    var activeConnectionsCount: Int {
        (haEnabled ? 1 : 0) + (cvEnabled ? 1 : 0)
    }

    var pinnedCharactersCount: Int {
        characterAgents.count
    }

    var selectedCharacter: CharacterItem? {
        characters.first(where: { $0.id == selectedCharId }) ?? characters.first
    }

    var selectedPin: PinnedAgentInfo? {
        characterAgents[selectedCharId]
    }

    var filteredProjects: [CarnivoreProject] {
        if selectedCompanyId == "__all__" { return cvProjects }
        return cvProjects.filter { $0.companyId == selectedCompanyId }
    }

    var filteredAgents: [CarnivoreAgentItem] {
        let q = agentSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let result = cvAgents.filter { ag in
            if selectedCompanyId != "__all__" && ag.companyId != selectedCompanyId { return false }
            if selectedProjectName != "__all__" && ag.project.caseInsensitiveCompare(selectedProjectName) != .orderedSame { return false }
            if !q.isEmpty {
                let hay = "\(ag.label) \(ag.project) \(ag.companyName) \(ag.agentType) \(ag.status)".lowercased()
                if !hay.contains(q) { return false }
            }
            return true
        }
        let pinnedSid = characterAgents[selectedCharId]?.sessionId ?? ""
        return result.sorted { a, b in
            let ap = (!pinnedSid.isEmpty && a.id == pinnedSid)
            let bp = (!pinnedSid.isEmpty && b.id == pinnedSid)
            if ap != bp { return ap }
            if a.isActive != b.isActive { return a.isActive }
            if a.isSleeping != b.isSleeping { return !a.isSleeping }
            return a.label.localizedCaseInsensitiveCompare(b.label) == .orderedAscending
        }
    }

    func spriteImage(for path: String) -> NSImage? {
        guard !path.isEmpty else { return nil }
        if let cached = imageCache[path] { return cached }
        guard FileManager.default.fileExists(atPath: path),
              let img = NSImage(contentsOfFile: path) else { return nil }
        imageCache[path] = img
        return img
    }

    // MARK: - HTTP Helper
    private func requestJSON(
        method: String,
        path: String,
        body: [String: Any]? = nil,
        timeoutInterval: TimeInterval = 20,
        completion: @escaping ([String: Any]?) -> Void
    ) {
        guard let url = URL(string: backendURL + path) else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = timeoutInterval
        if let body = body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        URLSession.shared.dataTask(with: req) { data, _, _ in
            let parsed = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            DispatchQueue.main.async { completion(parsed) }
        }.resume()
    }

    private func strVal(_ v: Any?) -> String {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return ""
    }

    // MARK: - Lifecycle Refresh
    func refreshAll() {
        haTestState = .idle
        cvTestState = .idle
        loadConfig(updateStatus: false, fetchAgentsIfEnabled: true)
        reloadCharacters()
    }

    func loadConfig(updateStatus: Bool = true, fetchAgentsIfEnabled: Bool = false) {
        requestJSON(method: "GET", path: "/config") { [weak self] resp in
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard let cfg = resp?["config"] as? [String: Any] else {
                    self.backendOnline = false
                    self.saveIsError = true
                    self.saveMessage = "Backend offline on \(self.backendURL)"
                    return
                }
                self.backendOnline = true
                self.haEnabled = (cfg["ha_enabled"] as? Bool) ?? true
                self.haUrl = (cfg["ha_url"] as? String) ?? ""
                self.haTokenInput = ""
                self.hasHaToken = (cfg["has_ha_token"] as? Bool) ?? false
                self.haTokenSource = (cfg["ha_token_source"] as? String) ?? "Keychain"

                self.cvEnabled = (cfg["carnivore_enabled"] as? Bool) ?? true
                self.cvUrl = (cfg["carnivore_url"] as? String) ?? ""
                self.cvTokenInput = ""
                self.hasCvToken = (cfg["has_carnivore_token"] as? Bool) ?? false
                self.cvTokenSource = (cfg["carnivore_token_source"] as? String) ?? "Keychain"
                self.cvProject = (cfg["carnivore_project"] as? String) ?? "Home"
                self.cvProfile = (cfg["carnivore_profile"] as? String) ?? "antigravity"

                self.orKeyInput = ""
                self.hasOrKey = (cfg["has_openrouter_key"] as? Bool) ?? false
                self.orKeySource = (cfg["openrouter_key_source"] as? String) ?? "Keychain"
                self.orModel = (cfg["openrouter_model"] as? String) ?? "google/gemini-2.5-flash-lite"

                self.dgKeyInput = ""
                self.hasDgKey = (cfg["has_deepgram_key"] as? Bool) ?? false
                self.dgKeySource = (cfg["deepgram_key_source"] as? String) ?? "Keychain"

                var parsedPins: [String: PinnedAgentInfo] = [:]
                if let rawMap = cfg["character_agents"] as? [String: [String: Any]] {
                    for (cid, dict) in rawMap {
                        if let pin = PinnedAgentInfo.fromDict(dict) {
                            parsedPins[cid] = pin
                        }
                    }
                }
                self.characterAgents = parsedPins

                if fetchAgentsIfEnabled && self.cvEnabled && self.hasCvToken {
                    self.fetchCarnivoreAgents(useFormFields: false)
                }
                if updateStatus {
                    self.saveIsError = false
                    self.saveMessage = "Settings synced."
                }
            }
        }
    }

    func saveConfig() {
        var payload: [String: Any] = [
            "ha_enabled": haEnabled,
            "ha_url": haUrl.trimmingCharacters(in: .whitespacesAndNewlines),
            "carnivore_enabled": cvEnabled,
            "carnivore_url": cvUrl.trimmingCharacters(in: .whitespacesAndNewlines),
            "carnivore_project": cvProject.trimmingCharacters(in: .whitespacesAndNewlines),
            "carnivore_profile": cvProfile.trimmingCharacters(in: .whitespacesAndNewlines),
            "openrouter_model": orModel.trimmingCharacters(in: .whitespacesAndNewlines),
        ]
        let haTok = haTokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !haTok.isEmpty { payload["ha_token"] = haTok }
        let cvTok = cvTokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cvTok.isEmpty { payload["carnivore_token"] = cvTok }
        let orKey = orKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !orKey.isEmpty { payload["openrouter_key"] = orKey }
        let dgKey = dgKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !dgKey.isEmpty { payload["deepgram_key"] = dgKey }

        isSaving = true
        saveIsError = false
        saveMessage = "Applying changes..."
        requestJSON(method: "POST", path: "/config", body: payload, timeoutInterval: 40) { [weak self] resp in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isSaving = false
                guard let resp = resp, (resp["ok"] as? Bool) == true else {
                    self.saveIsError = true
                    self.saveMessage = (resp?["error"] as? String) ?? "Failed to save settings"
                    return
                }
                let haOn = (resp["ha_enabled"] as? Bool) ?? self.haEnabled
                let haOk = (resp["ha_ok"] as? Bool) ?? false
                let haCount = (resp["ha_entities"] as? Int) ?? 0
                let cvOn = (resp["carnivore_enabled"] as? Bool) ?? self.cvEnabled
                let cvOk = (resp["carnivore_ok"] as? Bool) ?? false
                let cvTools = (resp["carnivore_tools"] as? Int) ?? 0

                if haOn {
                    self.haTestState = haOk ? .connected("\(haCount) devices") : .failed("Unreachable")
                } else {
                    self.haTestState = .idle
                }
                if cvOn {
                    self.cvTestState = cvOk ? .connected("\(cvTools) tools") : .failed("Unreachable")
                } else {
                    self.cvTestState = .idle
                }
                self.saveIsError = false
                self.saveMessage = "Saved & applied live"
                self.loadConfig(updateStatus: false, fetchAgentsIfEnabled: true)
            }
        }
    }

    func testHA() {
        haTestState = .testing
        var body: [String: Any] = ["ha_url": haUrl.trimmingCharacters(in: .whitespacesAndNewlines)]
        let tok = haTokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tok.isEmpty { body["ha_token"] = tok }
        requestJSON(method: "POST", path: "/config/test-ha", body: body) { [weak self] resp in
            DispatchQueue.main.async {
                guard let self = self else { return }
                let ok = (resp?["ok"] as? Bool) ?? false
                let msg = (resp?["message"] as? String) ?? (resp?["error"] as? String) ?? "Connection failed"
                self.haTestState = ok ? .connected(msg) : .failed(msg)
            }
        }
    }

    func testCarnivore() {
        cvTestState = .testing
        var body: [String: Any] = ["carnivore_url": cvUrl.trimmingCharacters(in: .whitespacesAndNewlines)]
        let tok = cvTokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tok.isEmpty { body["carnivore_token"] = tok }
        requestJSON(method: "POST", path: "/config/test-carnivore", body: body) { [weak self] resp in
            DispatchQueue.main.async {
                guard let self = self else { return }
                let ok = (resp?["ok"] as? Bool) ?? false
                let msg = (resp?["message"] as? String) ?? (resp?["error"] as? String) ?? "Connection failed"
                self.cvTestState = ok ? .connected(msg) : .failed(msg)
                if ok {
                    self.fetchCarnivoreAgents(useFormFields: true)
                }
            }
        }
    }

    // MARK: - Characters & Voice Demo
    func reloadCharacters() {
        requestJSON(method: "GET", path: "/characters") { [weak self] resp in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.pluginsDir = (resp?["plugins_dir"] as? String) ?? ""
                let raw = (resp?["characters"] as? [[String: Any]]) ?? []
                let parsed = raw.compactMap { CharacterItem.fromDict($0) }
                self.imageCache.removeAll()
                self.characters = parsed
                if !parsed.contains(where: { $0.id == self.selectedCharId }), let first = parsed.first {
                    self.selectedCharId = first.id
                }
            }
        }
    }

    func stopVoiceDemo() {
        audioPlayer?.stop()
        audioPlayer = nil
        playingCharId = nil
        loadingDemoCharId = nil
    }

    func toggleVoiceDemo(for char: CharacterItem) {
        if playingCharId == char.id {
            stopVoiceDemo()
            return
        }
        stopVoiceDemo()

        let candidatePaths = [char.refAudioPath, char.wakeAckPath].filter {
            !$0.isEmpty && FileManager.default.fileExists(atPath: $0)
        }
        if let firstPath = candidatePaths.first {
            playAudioFile(path: firstPath, charId: char.id)
            return
        }

        // Custom plugin without local WAV: synthesize a short demo via /speak (no desktop walk-in)
        loadingDemoCharId = char.id
        let sampleLine = char.defaultSay.isEmpty ? "Hello, I am \(char.name)." : char.defaultSay
        requestJSON(
            method: "POST",
            path: "/speak",
            body: ["character": char.id, "text": sampleLine, "stream": false],
            timeoutInterval: 25
        ) { [weak self] resp in
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard self.loadingDemoCharId == char.id else { return }
                self.loadingDemoCharId = nil
                if let audioPath = resp?["audio_path"] as? String,
                   !audioPath.isEmpty,
                   FileManager.default.fileExists(atPath: audioPath) {
                    self.playAudioFile(path: audioPath, charId: char.id)
                } else {
                    self.charBannerIsError = true
                    self.charBannerMessage = "Could not play voice demo for \(char.name)."
                }
            }
        }
    }

    private func playAudioFile(path: String, charId: String) {
        do {
            let player = try AVAudioPlayer(contentsOf: URL(fileURLWithPath: path))
            player.delegate = audioDelegate
            player.prepareToPlay()
            player.play()
            self.audioPlayer = player
            self.playingCharId = charId
        } catch {
            self.playingCharId = nil
            self.charBannerIsError = true
            self.charBannerMessage = "Audio playback failed: \(error.localizedDescription)"
        }
    }

    func importCharacterPanel() {
        let panel = NSOpenPanel()
        panel.title = "Import Character Plugin (.consuelachar)"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        charBannerIsError = false
        charBannerMessage = "Importing \(url.lastPathComponent)..."
        requestJSON(method: "POST", path: "/characters/import", body: ["path": url.path]) { [weak self] resp in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if (resp?["ok"] as? Bool) == true {
                    let name = (resp?["character"] as? [String: Any])?["name"] as? String ?? "character"
                    self.charBannerIsError = false
                    self.charBannerMessage = "Imported \(name) — ready in menubar & wake words."
                    self.reloadCharacters()
                    self.onCharactersChanged()
                } else {
                    self.charBannerIsError = true
                    self.charBannerMessage = (resp?["error"] as? String) ?? "Import failed"
                }
            }
        }
    }

    func exportCharacter(_ char: CharacterItem) {
        let panel = NSSavePanel()
        panel.title = "Export \(char.name)"
        panel.nameFieldStringValue = "\(char.id).consuelachar"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        charBannerIsError = false
        charBannerMessage = "Exporting \(char.name)..."
        requestJSON(method: "POST", path: "/characters/export", body: ["character_id": char.id, "dest_path": url.path]) { [weak self] resp in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if (resp?["ok"] as? Bool) == true {
                    let kb = max(1, ((resp?["bytes"] as? Int) ?? 0) / 1024)
                    self.charBannerIsError = false
                    self.charBannerMessage = "Exported \(url.lastPathComponent) (\(kb) KB)."
                } else {
                    self.charBannerIsError = true
                    self.charBannerMessage = (resp?["error"] as? String) ?? "Export failed"
                }
            }
        }
    }

    func createTemplateDialog() {
        let alert = NSAlert()
        alert.messageText = "New Character Plugin Template"
        alert.informativeText = "Creates a starter folder with character.json + instructions. Drop in PNG sprites and a 5s voice WAV, then export as .consuelachar."
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 58))
        let nameField = NSTextField(frame: NSRect(x: 0, y: 32, width: 320, height: 22))
        nameField.placeholderString = "Character Name (e.g. Bender)"
        let wakeField = NSTextField(frame: NSRect(x: 0, y: 2, width: 320, height: 22))
        wakeField.placeholderString = "Wake Phrase (e.g. hey bender)"
        box.addSubview(nameField)
        box.addSubview(wakeField)
        alert.accessoryView = box
        alert.addButton(withTitle: "Create & Open Folder")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = nameField
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let wake = wakeField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        requestJSON(method: "POST", path: "/characters/template", body: ["name": name, "wake_word": wake]) { [weak self] resp in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if (resp?["ok"] as? Bool) == true {
                    self.charBannerIsError = false
                    self.charBannerMessage = "Created starter template for \(name)."
                    if let dir = resp?["dir"] as? String {
                        NSWorkspace.shared.open(URL(fileURLWithPath: dir))
                    }
                    self.reloadCharacters()
                    self.onCharactersChanged()
                } else {
                    self.charBannerIsError = true
                    self.charBannerMessage = (resp?["error"] as? String) ?? "Failed to create template"
                }
            }
        }
    }

    func deleteCharacter(_ char: CharacterItem) {
        guard !char.builtin else { return }
        let confirm = NSAlert()
        confirm.messageText = "Delete '\(char.name)'?"
        confirm.informativeText = "Removes the plugin folder from Application Support/Consuela/characters."
        confirm.addButton(withTitle: "Delete")
        confirm.addButton(withTitle: "Cancel")
        guard confirm.runModal() == .alertFirstButtonReturn else { return }
        if playingCharId == char.id { stopVoiceDemo() }
        requestJSON(method: "POST", path: "/characters/delete", body: ["character_id": char.id]) { [weak self] resp in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if (resp?["ok"] as? Bool) == true {
                    self.charBannerIsError = false
                    self.charBannerMessage = "Deleted plugin \(char.name)."
                    self.reloadCharacters()
                    self.onCharactersChanged()
                } else {
                    self.charBannerIsError = true
                    self.charBannerMessage = (resp?["error"] as? String) ?? "Delete failed"
                }
            }
        }
    }

    func openPluginsFolder() {
        let dir = pluginsDir.isEmpty
            ? (NSHomeDirectory() + "/Library/Application Support/Consuela/characters")
            : pluginsDir
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(URL(fileURLWithPath: dir))
    }

    func openAgentLinks(for charId: String) {
        selectedCharId = charId
        selectedTab = .agents
        if cvAgents.isEmpty && cvEnabled {
            fetchCarnivoreAgents(useFormFields: !cvUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    // MARK: - Carnivore Agent Liaison
    func fetchCarnivoreAgents(useFormFields: Bool) {
        isLoadingAgents = true
        agentStatusIsError = false
        agentStatusMessage = "Syncing live Carnivore agents..."

        let done: ([String: Any]?) -> Void = { [weak self] resp in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isLoadingAgents = false
                guard let resp = resp, (resp["ok"] as? Bool) == true else {
                    self.agentStatusIsError = true
                    self.agentStatusMessage = (resp?["error"] as? String) ?? "Failed to load Carnivore agents"
                    return
                }

                let rawCompanies = (resp["companies"] as? [[String: Any]]) ?? []
                let companies: [CarnivoreCompany] = rawCompanies.compactMap { c in
                    let cid = self.strVal(c["id"])
                    let cname = ((c["name"] as? String) ?? cid).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !cid.isEmpty else { return nil }
                    return CarnivoreCompany(id: cid, name: cname.isEmpty ? cid : cname)
                }

                let rawProjects = (resp["projects"] as? [[String: Any]]) ?? []
                var projects: [CarnivoreProject] = rawProjects.compactMap { p in
                    let pname = ((p["name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !pname.isEmpty else { return nil }
                    let pid = self.strVal(p["id"]).isEmpty ? pname : self.strVal(p["id"])
                    return CarnivoreProject(
                        id: pid,
                        name: pname,
                        companyId: self.strVal(p["company_id"]),
                        companyName: (p["company"] as? String) ?? "",
                        path: (p["path"] as? String) ?? ""
                    )
                }

                let rawAgents = (resp["agents"] as? [[String: Any]]) ?? []
                var agents: [CarnivoreAgentItem] = rawAgents.compactMap { a in
                    let sidRaw = self.strVal(a["id"])
                    let sid = sidRaw.isEmpty ? self.strVal(a["session_id"]) : sidRaw
                    guard !sid.isEmpty else { return nil }
                    let compA = (a["company_name"] as? String) ?? ""
                    let compB = (a["company"] as? String) ?? ""
                    return CarnivoreAgentItem(
                        id: sid,
                        label: (a["label"] as? String) ?? sid,
                        project: (a["project"] as? String) ?? "",
                        companyId: self.strVal(a["company_id"]),
                        companyName: compA.isEmpty ? compB : compA,
                        bucket: (a["bucket"] as? String) ?? "",
                        status: (a["status"] as? String) ?? "",
                        agentType: (a["agent_type"] as? String) ?? "",
                        tmuxSession: (a["tmux_session"] as? String) ?? ""
                    )
                }

                if projects.isEmpty || agents.isEmpty {
                    var seenIds = Set(agents.map(\.id))
                    for comp in rawCompanies {
                        let cid = self.strVal(comp["id"])
                        let cname = (comp["name"] as? String) ?? ""
                        for proj in (comp["projects"] as? [[String: Any]]) ?? [] {
                            let pname = (proj["name"] as? String) ?? ""
                            if rawProjects.isEmpty, !pname.isEmpty {
                                projects.append(CarnivoreProject(
                                    id: self.strVal(proj["id"]).isEmpty ? pname : self.strVal(proj["id"]),
                                    name: pname,
                                    companyId: cid,
                                    companyName: cname,
                                    path: (proj["path"] as? String) ?? ""
                                ))
                            }
                            if rawAgents.isEmpty {
                                for s in (proj["sessions"] as? [[String: Any]]) ?? [] {
                                    let sidRaw = self.strVal(s["id"])
                                    let sid = sidRaw.isEmpty ? self.strVal(s["session_id"]) : sidRaw
                                    guard !sid.isEmpty, !seenIds.contains(sid) else { continue }
                                    seenIds.insert(sid)
                                    agents.append(CarnivoreAgentItem(
                                        id: sid,
                                        label: (s["label"] as? String) ?? sid,
                                        project: pname,
                                        companyId: cid,
                                        companyName: cname,
                                        bucket: (s["bucket"] as? String) ?? "",
                                        status: (s["status"] as? String) ?? "",
                                        agentType: (s["agent_type"] as? String) ?? "",
                                        tmuxSession: (s["tmux_session"] as? String) ?? ""
                                    ))
                                }
                            }
                        }
                    }
                }

                let rawProfiles = (resp["launch_profiles"] as? [[String: Any]]) ?? []
                var profiles: [CarnivoreLaunchProfile] = rawProfiles.compactMap { p in
                    let pid = (p["id"] as? String) ?? ""
                    guard !pid.isEmpty else { return nil }
                    return CarnivoreLaunchProfile(
                        id: pid,
                        label: (p["label"] as? String) ?? pid,
                        model: (p["model"] as? String) ?? "",
                        isDefault: (p["default"] as? Bool) ?? false
                    )
                }
                if profiles.isEmpty {
                    profiles = [
                        CarnivoreLaunchProfile(id: "antigravity", label: "Antigravity (Neon)", model: "", isDefault: true),
                        CarnivoreLaunchProfile(id: "claude", label: "Claude Code", model: "", isDefault: false),
                        CarnivoreLaunchProfile(id: "codex-yolo", label: "Codex", model: "", isDefault: false),
                    ]
                }

                self.cvCompanies = companies
                self.cvProjects = projects
                self.cvAgents = agents
                self.cvLaunchProfiles = profiles

                if self.selectedCompanyId != "__all__" && !companies.contains(where: { $0.id == self.selectedCompanyId }) {
                    self.selectedCompanyId = "__all__"
                }
                if self.selectedProjectName != "__all__" && !self.filteredProjects.contains(where: { $0.name == self.selectedProjectName }) {
                    self.selectedProjectName = "__all__"
                }

                self.agentStatusIsError = false
                self.agentStatusMessage = "\(companies.count) companies · \(projects.count) projects · \(agents.count) agents"
            }
        }

        if useFormFields {
            var body: [String: Any] = ["carnivore_url": cvUrl.trimmingCharacters(in: .whitespacesAndNewlines)]
            let tok = cvTokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
            if !tok.isEmpty { body["carnivore_token"] = tok }
            requestJSON(method: "POST", path: "/config/carnivore-agents", body: body, timeoutInterval: 25, completion: done)
        } else {
            requestJSON(method: "GET", path: "/carnivore/agents", timeoutInterval: 25, completion: done)
        }
    }

    func pinAgent(_ agent: CarnivoreAgentItem) {
        let charId = selectedCharId
        let charName = selectedCharacter?.name ?? charId.capitalized
        let pin = PinnedAgentInfo(
            sessionId: agent.id,
            label: agent.label,
            project: agent.project,
            company: agent.companyName,
            agentType: agent.agentType,
            tmuxSession: agent.tmuxSession
        )
        agentStatusIsError = false
        agentStatusMessage = "Linking \(agent.label) to \(charName)..."
        requestJSON(
            method: "POST",
            path: "/config",
            body: ["character_agents": [charId: pin.toDict()]],
            timeoutInterval: 35
        ) { [weak self] resp in
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard let resp = resp, (resp["ok"] as? Bool) == true else {
                    self.agentStatusIsError = true
                    self.agentStatusMessage = (resp?["error"] as? String) ?? "Failed to link agent"
                    return
                }
                if let cfg = resp["config"] as? [String: Any],
                   let rawMap = cfg["character_agents"] as? [String: [String: Any]] {
                    var parsed: [String: PinnedAgentInfo] = [:]
                    for (k, v) in rawMap {
                        if let p = PinnedAgentInfo.fromDict(v) { parsed[k] = p }
                    }
                    self.characterAgents = parsed
                } else {
                    self.characterAgents[charId] = pin
                }
                self.agentStatusIsError = false
                self.agentStatusMessage = "Linked \(agent.label) to \(charName)."
            }
        }
    }

    func clearAgentPin() {
        let charId = selectedCharId
        let charName = selectedCharacter?.name ?? charId.capitalized
        agentStatusIsError = false
        agentStatusMessage = "Unlinking \(charName)..."
        requestJSON(
            method: "POST",
            path: "/config",
            body: ["character_agents": [charId: NSNull()]],
            timeoutInterval: 35
        ) { [weak self] resp in
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard let resp = resp, (resp["ok"] as? Bool) == true else {
                    self.agentStatusIsError = true
                    self.agentStatusMessage = (resp?["error"] as? String) ?? "Failed to clear link"
                    return
                }
                self.characterAgents.removeValue(forKey: charId)
                self.agentStatusIsError = false
                self.agentStatusMessage = "\(charName) reverted to auto-managed default."
            }
        }
    }

    func presentNewAgentSheet(preselectedProject: String? = nil) {
        if let proj = preselectedProject, !proj.isEmpty, proj != "__all__" {
            newAgentProject = proj
        } else if selectedProjectName != "__all__" && !selectedProjectName.isEmpty {
            newAgentProject = selectedProjectName
        } else {
            newAgentProject = filteredProjects.first?.name ?? cvProjects.first?.name ?? cvProject
        }
        if let def = cvLaunchProfiles.first(where: \.isDefault) ?? cvLaunchProfiles.first {
            newAgentProfileId = def.id
        } else {
            newAgentProfileId = "antigravity"
        }
        newAgentName = selectedCharacter?.name ?? selectedCharId.capitalized
        newAgentError = ""
        showNewAgentSheet = true
    }

    func createAndPinAgent() {
        let project = newAgentProject.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !project.isEmpty else {
            newAgentError = "Pick a target project first."
            return
        }
        let charId = selectedCharId
        let charName = selectedCharacter?.name ?? charId.capitalized
        let rawName = newAgentName.trimmingCharacters(in: .whitespacesAndNewlines)
        let agentName = rawName.isEmpty ? charName : rawName

        isCreatingAgent = true
        newAgentError = ""
        requestJSON(
            method: "POST",
            path: "/carnivore/agents/create",
            body: [
                "character_id": charId,
                "project": project,
                "name": agentName,
                "launch_profile": newAgentProfileId,
            ],
            timeoutInterval: 45
        ) { [weak self] resp in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isCreatingAgent = false
                guard let resp = resp, (resp["ok"] as? Bool) == true else {
                    self.newAgentError = (resp?["error"] as? String) ?? "Failed to create agent"
                    return
                }
                if (resp["status"] as? String) == "pending_create" {
                    let note = (resp["note"] as? String) ?? "Approve creation in Carnivore."
                    let aid = (resp["approval_id"] as? String) ?? ""
                    self.showNewAgentSheet = false
                    self.agentStatusIsError = false
                    self.agentStatusMessage = aid.isEmpty ? note : "\(note) (\(aid))"
                    return
                }
                if let rawMap = resp["character_agents"] as? [String: [String: Any]] {
                    var parsed: [String: PinnedAgentInfo] = [:]
                    for (k, v) in rawMap {
                        if let p = PinnedAgentInfo.fromDict(v) { parsed[k] = p }
                    }
                    self.characterAgents = parsed
                } else if let pinnedDict = resp["pinned"] as? [String: Any],
                          let pin = PinnedAgentInfo.fromDict(pinnedDict) {
                    self.characterAgents[charId] = pin
                }
                self.showNewAgentSheet = false
                self.agentStatusIsError = false
                self.agentStatusMessage = "Created & linked \(agentName) in \(project)."
                self.fetchCarnivoreAgents(useFormFields: false)
            }
        }
    }
}
