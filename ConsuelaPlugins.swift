import Cocoa

// MARK: - Dynamic Modular Character Plugin Model
struct CharacterPlugin {
    let id: String
    let name: String
    let subtitle: String
    let builtin: Bool
    let wakeWords: [String]
    let wakeHint: String
    let ackText: String
    let thinkingMode: String   // "clean" | "shred" | "smoke" | "custom"
    let particleMode: String   // "" | "inferno" | "smoke" | "heat" | "cool"
    let talkMode: String       // "lipsync" | "calm_poses"
    let glowColor: NSColor?
    let hasVoiceRef: Bool
    let walkFrames: [NSImage]
    let idleFrame: NSImage?
    let talkFrames: [NSImage]
    let thinkFrames: [NSImage]
    let wakeAckPath: String
    let thinkLoopPath: String

    static func parseHexColor(_ hex: String) -> NSColor? {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let val = UInt32(s, radix: 16) else { return nil }
        let r = CGFloat((val >> 16) & 0xFF) / 255.0
        let g = CGFloat((val >> 8) & 0xFF) / 255.0
        let b = CGFloat(val & 0xFF) / 255.0
        return NSColor(calibratedRed: r, green: g, blue: b, alpha: 1.0)
    }

    static func fromDict(_ d: [String: Any]) -> CharacterPlugin? {
        guard let id = d["id"] as? String, !id.isEmpty else { return nil }
        let name = (d["name"] as? String) ?? id.capitalized
        let subtitle = (d["subtitle"] as? String) ?? ""
        let builtin = (d["builtin"] as? Bool) ?? false
        let wakeWords = (d["wake_words"] as? [String]) ?? [id]
        let wakeHint = (d["wake_hint"] as? String) ?? "say '\(name)'"
        let ackText = (d["ack_text"] as? String) ?? "Yes?"
        let thinkingMode = (d["thinking_mode"] as? String) ?? "custom"
        let particleMode = (d["particle_mode"] as? String) ?? ""
        let talkMode = (d["talk_mode"] as? String) ?? "lipsync"
        let glowHex = (d["glow_color_hex"] as? String) ?? ""
        let hasVoiceRef = (d["has_voice_ref"] as? Bool) ?? false

        func loadImgs(_ paths: [String]) -> [NSImage] {
            paths.compactMap { p in
                guard !p.isEmpty, FileManager.default.fileExists(atPath: p) else { return nil }
                return NSImage(contentsOfFile: p)
            }
        }

        let idlePath = (d["idle_path"] as? String) ?? ""
        let idleImg: NSImage? = (!idlePath.isEmpty && FileManager.default.fileExists(atPath: idlePath))
            ? NSImage(contentsOfFile: idlePath)
            : nil
        var walkImgs = loadImgs((d["walk_paths"] as? [String]) ?? [])
        if walkImgs.isEmpty, let i = idleImg { walkImgs = [i] }
        var talkImgs = loadImgs((d["talk_paths"] as? [String]) ?? [])
        if !talkImgs.isEmpty {
            if let i = idleImg {
                talkImgs.insert(i, at: 0)
            }
        } else if let i = idleImg {
            talkImgs = [i]
        }
        let thinkImgs = loadImgs((d["think_paths"] as? [String]) ?? [])

        return CharacterPlugin(
            id: id,
            name: name,
            subtitle: subtitle,
            builtin: builtin,
            wakeWords: wakeWords.map { $0.lowercased() },
            wakeHint: wakeHint,
            ackText: ackText,
            thinkingMode: thinkingMode,
            particleMode: particleMode,
            talkMode: talkMode,
            glowColor: parseHexColor(glowHex),
            hasVoiceRef: hasVoiceRef,
            walkFrames: walkImgs,
            idleFrame: idleImg,
            talkFrames: talkImgs,
            thinkFrames: thinkImgs,
            wakeAckPath: (d["wake_ack_path"] as? String) ?? "",
            thinkLoopPath: (d["think_loop_path"] as? String) ?? ""
        )
    }
}

// MARK: - Runtime Character Plugin Loading & Menubar Sync
extension ConsuelaAppDelegate {
    func refreshCharactersFromBackend(completion: (() -> Void)? = nil) {
        guard let url = URL(string: backendURL + "/characters") else {
            completion?()
            return
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 5.0
        URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
            guard let self = self else { return }
            guard let data = data,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let list = obj["characters"] as? [[String: Any]] else {
                DispatchQueue.main.async { completion?() }
                return
            }
            var loaded: [String: CharacterPlugin] = [:]
            var orderedIds: [String] = []
            for item in list {
                if let p = CharacterPlugin.fromDict(item) {
                    loaded[p.id] = p
                    orderedIds.append(p.id)
                }
            }
            DispatchQueue.main.async {
                self.pluginCharacters = loaded
                self.pluginOrder = orderedIds
                let savedChar = UserDefaults.standard.string(forKey: self.udCharKey)
                let restored = self.normalizeCharacter(savedChar)
                self.defaultCharacter = restored
                if self.state == .offscreen {
                    self.activeCharacter = restored
                    self.spriteView?.image = self.currentIdleFrame
                } else {
                    let isBuiltin = self.activeCharacter == "consuela" || self.activeCharacter == "kerry" || self.activeCharacter == "psychonaut"
                    if !isBuiltin && loaded[self.activeCharacter] == nil {
                        self.activeCharacter = restored
                    }
                }
                self.rebuildCharacterMenu()
                self.settingsController?.reloadCharactersList()
                completion?()
            }
        }.resume()
    }

    func rebuildCharacterMenu() {
        guard let menu = charSubmenu else { return }
        menu.removeAllItems()

        // Built-ins first (always available even if backend is still booting)
        let builtIns: [(String, String)] = [
            ("consuela", "Consuela (say 'Consuela')"),
            ("kerry", "Kerry Shred — Thrash Metal (say 'Hey Kerry')"),
            ("psychonaut", "Spaceman — Stoned Astronaut (say 'Spaceman')"),
        ]
        var added = Set<String>()
        for (cid, title) in builtIns {
            let item = NSMenuItem(title: title, action: #selector(menuSelectCharacter(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = cid
            item.state = (defaultCharacter == cid) ? .on : .off
            menu.addItem(item)
            added.insert(cid)
        }

        // Imported modular character plugins
        let customIds = pluginOrder.filter { !added.contains($0) }
        if !customIds.isEmpty {
            menu.addItem(.separator())
            for cid in customIds {
                guard let p = pluginCharacters[cid] else { continue }
                let label = p.subtitle.isEmpty
                    ? "\(p.name) (\(p.wakeHint))"
                    : "\(p.name) — \(p.subtitle) (\(p.wakeHint))"
                let item = NSMenuItem(title: label, action: #selector(menuSelectCharacter(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = p.id
                item.state = (defaultCharacter == p.id) ? .on : .off
                menu.addItem(item)
            }
        }
    }

    func allWakeWordGroups() -> [(String, [String])] {
        var groups: [(String, [String])] = [
            ("psychonaut", psychonautWakeWords),
            ("kerry", kerryWakeWords),
            ("consuela", consuelaWakeWords),
        ]
        let builtInSet: Set<String> = ["consuela", "kerry", "psychonaut"]
        for cid in pluginOrder where !builtInSet.contains(cid) {
            if let p = pluginCharacters[cid], !p.wakeWords.isEmpty {
                groups.append((p.id, p.wakeWords))
            }
        }
        return groups
    }

    func activePlugin() -> CharacterPlugin? {
        if activeCharacter == "consuela" || activeCharacter == "kerry" || activeCharacter == "psychonaut" {
            return nil
        }
        return pluginCharacters[activeCharacter]
    }
}
