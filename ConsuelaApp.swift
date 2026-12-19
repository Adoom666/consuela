import Cocoa
import AVFoundation
import Speech
import Carbon

// MARK: - Main Controller
final class ConsuelaAppDelegate: NSObject, NSApplicationDelegate, AVAudioPlayerDelegate, NSMenuDelegate {
    let backendURL = "http://127.0.0.1:5077"

    // Persisted placement, character & size settings (UserDefaults)
    private let udScreenKey = "consuela.screenKey"
    private let udSideKey = "consuela.entrySide"
    private let udSizeKey = "consuela.heightPercent"
    let udCharKey = "consuela.defaultCharacter"

    private var selectedScreenKey: String = "" // "" = Active Screen (follows cursor)
    private var entrySide: String = "right"    // "left" | "right"
    private var heightPercent: Double = 22.0   // 1...100 (% of chosen screen visible height)
    var defaultCharacter: String = "consuela"  // built-in or modular plugin id
    var activeCharacter: String = "consuela"   // dynamically switches on wake word / MCP / menu

    // Modular character plugins loaded dynamically from backend GET /characters (see ConsuelaPlugins.swift)
    var pluginCharacters: [String: CharacterPlugin] = [:]
    var pluginOrder: [String] = []
    var settingsController: ConsuelaSettingsWindowController?

    private var window: NSWindow!
    var spriteView: SpriteView!
    private var bubbleWindow: NSWindow!
    private var bubbleView: SpeechBubbleView!
    private var sseClient: ConsuelaSSEClient?
    private var statusItem: NSStatusItem!
    private var statusMenuItem: NSMenuItem!
    private var hideMenuItem: NSMenuItem!
    var charSubmenu: NSMenu!
    private var screenSubmenu: NSMenu!
    private var sideLeftItem: NSMenuItem!
    private var sideRightItem: NSMenuItem!
    private var sizeSliderView: SizeSliderMenuView!
    private var previewHideTimer: Timer?
    private var activeScreen: NSScreen?

    private var walkFrames: [NSImage] = []
    private var idleFrame: NSImage!
    private var talkFrames: [NSImage] = []
    private var cleanFrames: [NSImage] = []
    private var actionFrames: [String: [NSImage]] = [:]

    private var kerryWalkFrames: [NSImage] = []
    private var kerryIdleFrame: NSImage?
    private var kerryTalkFrames: [NSImage] = []
    private var kerryShredFrames: [NSImage] = []

    private var psychonautWalkFrames: [NSImage] = []
    private var psychonautIdleFrame: NSImage?
    private var psychonautTalkFrames: [NSImage] = []
    private var psychonautThinkFrames: [NSImage] = []

    func normalizeCharacter(_ raw: String?) -> String {
        let s = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if s == "kerry" || s == "carrie" || s == "kerry_king" { return "kerry" }
        if s == "psychonaut" || s == "psycho" || s == "psychonaught" || s == "psychoknot" || s == "astronaut" || s == "spaceman" {
            return "psychonaut"
        }
        if !s.isEmpty, pluginCharacters[s] != nil {
            return s
        }
        return "consuela"
    }

    private var currentWalkFrames: [NSImage] {
        if let p = activePlugin(), !p.walkFrames.isEmpty { return p.walkFrames }
        if activeCharacter == "psychonaut", !psychonautWalkFrames.isEmpty { return psychonautWalkFrames }
        if activeCharacter == "kerry", !kerryWalkFrames.isEmpty { return kerryWalkFrames }
        return walkFrames
    }
    var currentIdleFrame: NSImage {
        if let p = activePlugin(), let pi = p.idleFrame { return pi }
        if activeCharacter == "psychonaut", let pi = psychonautIdleFrame { return pi }
        if activeCharacter == "kerry", let ki = kerryIdleFrame { return ki }
        return idleFrame
    }
    private var currentTalkFrames: [NSImage] {
        if let p = activePlugin(), !p.talkFrames.isEmpty { return p.talkFrames }
        if activeCharacter == "psychonaut", !psychonautTalkFrames.isEmpty { return psychonautTalkFrames }
        if activeCharacter == "kerry", !kerryTalkFrames.isEmpty { return kerryTalkFrames }
        return talkFrames
    }
    private var speakTick: Int = 0
    private var cleanTick: Int = 0
    private var smoothDb: Float = -45.0
    private var mouthOpenStreak: Int = 0
    private var mouthClosedCooldown: Int = 0

    enum State { case offscreen, walkingIn, listening, thinking, speaking, walkingOut }
    var state: State = .offscreen

    private var animTimer: Timer?
    private var walkStep: Int = 0
    private var walkTargetX: CGFloat = 0
    private var walkInCompletions: [() -> Void] = []
    var idleLeaveTimer: Timer?
    private var thinkPhase: CGFloat = 0

    // Audio playback + lip sync
    private var player: AVAudioPlayer?
    private var ackPlayer: AVAudioPlayer?
    private var coughPlayer: AVAudioPlayer?
    private let streamPlayer = ConsuelaStreamPlayer()
    private var lipTimer: Timer?

    // Lifecycle generation guards (prevent stale async timers/callbacks from reviving offscreen STT/Flux)
    var wakeGeneration: Int = 0
    var speakGeneration: Int = 0
    var askGeneration: Int = 0

    // Speech recognition (wake word + Deepgram Flux active EOT — implementation in ConsuelaSTT.swift)
    let audioQueue = DispatchQueue(label: "com.adam.consuela.audio", qos: .userInitiated)
    var audioEngine = AVAudioEngine()
    let speechRecognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    let fluxClient = DeepgramFluxClient()
    let sttLock = NSLock()
    var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    var recognitionTask: SFSpeechRecognitionTask?
    var sttGeneration: Int = 0
    var audioTapInstalled: Bool = false
    var micMuted: Bool = false
    var alwaysListenWakeWord: Bool = true
    var preferOnDeviceSTT: Bool = true
    var sttErrorCount: Int = 0
    private var wakeMenuItem: NSMenuItem!
    var silenceTimer: Timer?
    var restartTimer: Timer?
    var currentCommandText: String = ""
    var sttAlreadyAwake: Bool = false
    var expectFollowUp: Bool = false

    let consuelaWakeWords = ["consuela", "consuelo", "conswela", "consweela", "consuala", "consuella"]
    let kerryWakeWords = ["hey kerry", "hey carrie", "hey carey", "hey keri", "hey carry", "hey gary", "hey terry", "kerry shred", "carrie shred"]
    let psychonautWakeWords = ["spaceman", "hey spaceman", "space man", "hey space man", "psychonaut", "hey psychonaut", "psycho knot", "psycho not", "psycho naught", "psycho nut", "saiko knot", "cyco knot", "hey psycho knot", "hey psycho not", "hey psycho naught"]

    func appLog(_ msg: String) {
        let line = "[\(ISO8601DateFormatter().string(from: Date()))] \(msg)\n"
        if let data = line.data(using: .utf8) {
            let path = "/tmp/consuela-app.log"
            if FileManager.default.fileExists(atPath: path),
               let fh = FileHandle(forWritingAtPath: path) {
                fh.seekToEndOfFile()
                fh.write(data)
                fh.closeFile()
            } else {
                FileManager.default.createFile(atPath: path, contents: data)
            }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory) // No Dock icon, menubar + floating sprite only
        setupMainMenu()
        loadPreferences()
        loadSprites()
        setupOverlayWindow()
        setupBubbleWindow()
        setupMenuBar()
        setupGlobalHotkey()
        ensureBackendRunning()
        setupSSEListener()
        requestPermissionsAndStartListening()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            self?.refreshCharactersFromBackend()
        }
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(NSMenuItem(title: "Quit Consuela", action: #selector(menuQuit), keyEquivalent: "q"))
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let fileMenuItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"))
        let redoItem = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(.separator())
        editMenu.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
    }

    /// Auto-starts the local Python TTS/HA backend when Consuela.app is launched directly from /Applications!
    private func ensureBackendRunning() {
        guard let url = URL(string: backendURL + "/health") else { return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 1.5
        URLSession.shared.dataTask(with: req) { [weak self] _, resp, err in
            if err == nil, let http = resp as? HTTPURLResponse, http.statusCode == 200 {
                return
            }
            let dir = (Bundle.main.object(forInfoDictionaryKey: "ConsuelaRepoDir") as? String)
                ?? ProcessInfo.processInfo.environment["CONSUELA_DIR"]
                ?? FileManager.default.currentDirectoryPath
            let py = dir + "/.venv/bin/python"
            let srv = dir + "/server.py"
            guard FileManager.default.isExecutableFile(atPath: py),
                  FileManager.default.fileExists(atPath: srv) else { return }
            self?.appLog("Backend not listening on 5077 — auto-starting server.py")
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/nohup")
            proc.arguments = [py, srv, "--host", "0.0.0.0", "--port", "5077", "--tts", "qwen3"]
            proc.currentDirectoryURL = URL(fileURLWithPath: dir)
            let logURL = URL(fileURLWithPath: "/tmp/consuela-server.log")
            if !FileManager.default.fileExists(atPath: logURL.path) {
                FileManager.default.createFile(atPath: logURL.path, contents: nil)
            }
            if let fh = try? FileHandle(forWritingTo: logURL) {
                fh.seekToEndOfFile()
                proc.standardOutput = fh
                proc.standardError = fh
            }
            proc.standardInput = FileHandle.nullDevice
            try? proc.run()
        }.resume()
    }

    // MARK: - Placement & Size Preferences
    private func loadPreferences() {
        let ud = UserDefaults.standard
        selectedScreenKey = ud.string(forKey: udScreenKey) ?? ""
        let savedSide = ud.string(forKey: udSideKey) ?? "right"
        entrySide = (savedSide == "left") ? "left" : "right"
        let savedPct = ud.double(forKey: udSizeKey)
        heightPercent = (savedPct >= 1.0 && savedPct <= 100.0) ? savedPct : 22.0
        let savedChar = (ud.string(forKey: udCharKey) ?? "consuela")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let knownBuiltInAliases: Set<String> = [
            "consuela", "kerry", "carrie", "kerry_king",
            "psychonaut", "psycho", "psychonaught", "psychoknot", "astronaut", "spaceman",
        ]
        if savedChar.isEmpty || knownBuiltInAliases.contains(savedChar) || pluginCharacters[savedChar] != nil {
            defaultCharacter = normalizeCharacter(savedChar)
        } else {
            // Preserve custom plugin id until refreshCharactersFromBackend() finishes loading plugins
            defaultCharacter = savedChar
        }
        activeCharacter = defaultCharacter
    }

    private func screenKey(for screen: NSScreen, index: Int) -> String {
        if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
            return "id:\(num.uint32Value)"
        }
        return "idx:\(index):\(screen.localizedName)"
    }

    private func resolveTargetScreen() -> NSScreen {
        let screens = NSScreen.screens
        if !selectedScreenKey.isEmpty {
            for (idx, s) in screens.enumerated() {
                if screenKey(for: s, index: idx) == selectedScreenKey || s.localizedName == selectedScreenKey {
                    return s
                }
            }
        }
        // Default: screen containing mouse cursor, fallback to main/first
        let mouse = NSEvent.mouseLocation
        if let hit = screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) {
            return hit
        }
        return NSScreen.main ?? screens[0]
    }

    private func spriteDimensions(for screen: NSScreen) -> (width: CGFloat, height: CGFloat) {
        let vf = screen.visibleFrame
        let h = max(24.0, floor(vf.height * CGFloat(heightPercent / 100.0)))
        let w = ceil(h * 1.04)
        return (w, h)
    }

    private func standingOrigin(for screen: NSScreen, size: (width: CGFloat, height: CGFloat)) -> NSPoint {
        let vf = screen.visibleFrame
        let margin: CGFloat = min(36.0, max(8.0, vf.width * 0.018))
        let x = (entrySide == "left") ? (vf.minX + margin) : (vf.maxX - size.width - margin)
        return NSPoint(x: x, y: vf.minY)
    }

    private func offscreenOrigin(for screen: NSScreen, size: (width: CGFloat, height: CGFloat)) -> NSPoint {
        let vf = screen.visibleFrame
        let x = (entrySide == "left") ? (vf.minX - size.width - 16) : (vf.maxX + 16)
        return NSPoint(x: x, y: vf.minY)
    }

    private var inwardFlipX: Bool {
        // Sprites natively face 3/4 right: flip left when standing on right edge, keep right on left edge
        return entrySide == "right"
    }

    // MARK: - Sprites
    private func loadSprites() {
        let baseDir: String
        if let resPath = Bundle.main.resourcePath,
           FileManager.default.fileExists(atPath: resPath + "/sprites/idle.png") {
            baseDir = resPath + "/sprites"
        } else {
            let repoDir = (Bundle.main.object(forInfoDictionaryKey: "ConsuelaRepoDir") as? String)
                ?? FileManager.default.currentDirectoryPath
            baseDir = repoDir + "/assets/sprites"
        }

        func load(_ name: String) -> NSImage {
            let p = baseDir + "/" + name
            guard let img = NSImage(contentsOfFile: p) else {
                fatalError("Missing sprite: \(p)")
            }
            return img
        }

        walkFrames = [load("walk_0.png"), load("walk_1.png"), load("walk_2.png"), load("walk_3.png")]
        idleFrame = load("idle.png")
        talkFrames = [idleFrame, load("talk_1.png"), load("talk_2.png"), load("talk_3.png")]
        cleanFrames = (0..<4).compactMap { NSImage(contentsOfFile: baseDir + "/clean_\($0).png") }

        // Action-specific talking sprite pairs (<action>_0.png closed, <action>_1.png open)
        let actionKeys = [
            "lights_on", "lights_on_pre",
            "lights_off", "lights_off_pre",
            "all_off",
            "climate", "climate_heat", "climate_cool",
            "lookup", "media", "no_no",
        ]
        for key in actionKeys {
            let p0 = baseDir + "/\(key)_0.png"
            let p1 = baseDir + "/\(key)_1.png"
            if let i0 = NSImage(contentsOfFile: p0), let i1 = NSImage(contentsOfFile: p1) {
                actionFrames[key] = [i0, i1]
            }
        }

        // Kerry Shred sprites
        let kDir = baseDir + "/kerry"
        kerryWalkFrames = (0..<4).compactMap { NSImage(contentsOfFile: kDir + "/walk_\($0).png") }
        kerryIdleFrame = NSImage(contentsOfFile: kDir + "/idle.png")
        if let ki = kerryIdleFrame,
           let t1 = NSImage(contentsOfFile: kDir + "/talk_1.png"),
           let t2 = NSImage(contentsOfFile: kDir + "/talk_2.png"),
           let t3 = NSImage(contentsOfFile: kDir + "/talk_3.png") {
            kerryTalkFrames = [ki, t1, t2, t3]
        }
        kerryShredFrames = (0..<4).compactMap { NSImage(contentsOfFile: kDir + "/shred_\($0).png") }

        // Psychonaut (Stoned Astronaut) sprites
        let pDir = baseDir + "/psychonaut"
        psychonautWalkFrames = (0..<4).compactMap { NSImage(contentsOfFile: pDir + "/walk_\($0).png") }
        psychonautIdleFrame = NSImage(contentsOfFile: pDir + "/idle.png")
        if let pi = psychonautIdleFrame,
           let pt1 = NSImage(contentsOfFile: pDir + "/talk_1.png"),
           let pt2 = NSImage(contentsOfFile: pDir + "/talk_2.png"),
           let pt3 = NSImage(contentsOfFile: pDir + "/talk_3.png") {
            psychonautTalkFrames = [pi, pt1, pt2, pt3]
        }
        psychonautThinkFrames = (0..<4).compactMap { NSImage(contentsOfFile: pDir + "/think_\($0).png") }
    }

    // MARK: - Frameless Transparent Overlay Window
    private func setupOverlayWindow() {
        let screen = resolveTargetScreen()
        let sz = spriteDimensions(for: screen)
        let startPt = offscreenOrigin(for: screen, size: sz)

        window = NSWindow(
            contentRect: NSRect(x: startPt.x, y: startPt.y, width: sz.width, height: sz.height + 6),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.ignoresMouseEvents = false

        spriteView = SpriteView(frame: window.contentView!.bounds)
        spriteView.autoresizingMask = [.width, .height]
        spriteView.image = idleFrame
        window.contentView?.addSubview(spriteView)

        // Click Consuela to wake/listen immediately
        let click = NSClickGestureRecognizer(target: self, action: #selector(handleSpriteClick))
        spriteView.addGestureRecognizer(click)

        window.alphaValue = 0
        window.orderFrontRegardless()
    }

    private func setupBubbleWindow() {
        bubbleWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 220, height: 64),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        bubbleWindow.isOpaque = false
        bubbleWindow.backgroundColor = .clear
        bubbleWindow.hasShadow = false
        bubbleWindow.level = .floating
        bubbleWindow.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        bubbleWindow.ignoresMouseEvents = true

        bubbleView = SpeechBubbleView(frame: bubbleWindow.contentView!.bounds)
        bubbleView.autoresizingMask = [.width, .height]
        bubbleWindow.contentView?.addSubview(bubbleView)
        bubbleWindow.alphaValue = 0
    }

    func showSpeechBubble(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            hideSpeechBubble()
            return
        }
        DispatchQueue.main.async {
            let screen = self.activeScreen ?? self.resolveTargetScreen()
            let vf = screen.visibleFrame
            let bSize = SpeechBubbleView.preferredSize(for: trimmed, maxWidth: min(280, vf.width * 0.45))
            let onRight = (self.entrySide == "right")
            self.bubbleView.tailOnRight = onRight
            self.bubbleView.text = trimmed

            let winF = self.window.frame
            // Anchor the comic tail tip right beside Consuela's mouth (~31% from left when facing left, ~69% when facing right; ~71% up from feet)
            let mouthTipX = onRight ? (winF.minX + winF.width * 0.31) : (winF.minX + winF.width * 0.69)
            let mouthTipY = winF.minY + winF.height * 0.71
            var bx = onRight ? (mouthTipX - bSize.width) : mouthTipX
            bx = max(vf.minX + 10, min(vf.maxX - bSize.width - 10, bx))
            // Tail tip inside SpeechBubbleView is ~18pt above bottom of bubble
            var by = mouthTipY - 18.0
            by = max(vf.minY + 12, min(vf.maxY - bSize.height - 12, by))

            self.bubbleWindow.setFrame(NSRect(x: bx, y: by, width: bSize.width, height: bSize.height), display: true)
            self.bubbleWindow.alphaValue = 1.0
            self.bubbleWindow.orderFrontRegardless()
        }
    }

    func hideSpeechBubble() {
        DispatchQueue.main.async {
            self.bubbleWindow?.alphaValue = 0.0
            self.bubbleView?.text = ""
        }
    }

    private func setupSSEListener() {
        let client = ConsuelaSSEClient(
            urlString: backendURL + "/events",
            onConnected: { [weak self] in
                self?.refreshCharactersFromBackend()
            },
            onEvent: { [weak self] ev in
                self?.handleSSEEvent(ev)
            }
        )
        self.sseClient = client
        client.start()
    }

    private func handleSSEEvent(_ ev: [String: Any]) {
        DispatchQueue.main.async {
            guard let kind = ev["type"] as? String else { return }
            if kind == "characters_changed" {
                self.refreshCharactersFromBackend()
                return
            }
            if kind == "config_changed" {
                self.fluxClient.reloadApiKey()
                return
            }
            self.expectFollowUp = false
            self.wakeGeneration += 1
            self.stopSTT(stopAudioEngine: !self.alwaysListenWakeWord)
            if let ch = ev["character"] as? String {
                let norm = self.normalizeCharacter(ch)
                if norm != self.activeCharacter {
                    self.activeCharacter = norm
                    self.spriteView.image = self.currentIdleFrame
                }
            }
            if kind == "walk_in" {
                // Immediate pre-walk on MCP /notify so character shuffles out while TTS renders!
                self.walkIn {
                    if self.state == .walkingIn {
                        self.state = .thinking
                    }
                    // Safety walkout fallback if backend fails before sending 'speak'
                    self.idleLeaveTimer?.invalidate()
                    self.idleLeaveTimer = Timer.scheduledTimer(withTimeInterval: 8.0, repeats: false) { [weak self] _ in
                        guard let self = self else { return }
                        if self.state == .thinking || self.state == .listening {
                            self.walkOut()
                        }
                    }
                }
            } else if kind == "thinking" {
                self.walkIn {
                    self.startThinkingBob()
                }
            } else if kind == "speak" {
                let audioPath = (ev["audio_path"] as? String) ?? ""
                let streamURL = (ev["stream_url"] as? String) ?? ""
                let anim = (ev["animation"] as? String) ?? "idle"
                let text = (ev["text"] as? String) ?? ""
                let showBubble = (ev["show_bubble"] as? String) ?? "auto"
                self.walkIn {
                    self.playAudioAndAnimate(path: audioPath, streamURL: streamURL, animation: anim, text: text, showBubble: showBubble)
                }
            } else if kind == "animate" {
                let defaultAnim: String
                if let plugin = self.activePlugin() {
                    defaultAnim = plugin.thinkingMode
                } else if self.activeCharacter == "psychonaut" {
                    defaultAnim = "smoke"
                } else if self.activeCharacter == "kerry" {
                    defaultAnim = "shred"
                } else {
                    defaultAnim = "clean"
                }
                let anim = (ev["animation"] as? String) ?? defaultAnim
                let duration = (ev["duration"] as? Double) ?? 3.5
                let text = (ev["text"] as? String) ?? ""
                self.walkIn {
                    self.runStandaloneAnimation(animation: anim, duration: duration, bubbleText: text)
                }
            }
        }
    }

    @objc private func handleSpriteClick() {
        if state == .speaking {
            player?.stop()
            streamPlayer.stop()
            stopLipSync()
        }
        triggerWake(initialCommand: "")
    }

    // MARK: - Menu Bar
    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "🧹"

        let menu = NSMenu()
        menu.delegate = self
        statusMenuItem = NSMenuItem(title: "Consuela: Starting...", action: nil, keyEquivalent: "")
        statusMenuItem.isEnabled = false
        menu.addItem(statusMenuItem)
        menu.addItem(.separator())

        let callItem = NSMenuItem(title: "Call Assistant (⌃⌥C)", action: #selector(menuCallConsuela), keyEquivalent: "")
        callItem.target = self
        menu.addItem(callItem)

        hideMenuItem = NSMenuItem(title: "Hide Character", action: #selector(menuHideCharacter), keyEquivalent: "")
        hideMenuItem.target = self
        hideMenuItem.isEnabled = false
        menu.addItem(hideMenuItem)

        let typeItem = NSMenuItem(title: "Type Command...", action: #selector(menuTypeCommand), keyEquivalent: "")
        typeItem.target = self
        menu.addItem(typeItem)

        let demoItem = NSMenuItem(title: "Test Walk & Talk", action: #selector(menuDemo), keyEquivalent: "")
        demoItem.target = self
        menu.addItem(demoItem)

        // Character selector (built-ins + dynamically loaded modular plugins)
        let charRoot = NSMenuItem(title: "Character", action: nil, keyEquivalent: "")
        charSubmenu = NSMenu()
        charRoot.submenu = charSubmenu
        rebuildCharacterMenu()
        menu.addItem(charRoot)

        // Action animation preview submenu (uses /speak only, zero HA side effects)
        let previewRoot = NSMenuItem(title: "Preview Animations", action: nil, keyEquivalent: "")
        let previewMenu = NSMenu()
        let previews: [(String, String)] = [
            ("Lights On (Off → On)", "lights_on"),
            ("Lights Off (On → Off)", "lights_off"),
            ("Turn Everything Off", "all_off"),
            ("Turn Temp Up (Heat / Fire)", "climate_heat"),
            ("Turn Temp Down (Cool / Ice)", "climate_cool"),
            ("Look Up Info", "lookup"),
            ("TV / Music", "media"),
            ("No, No, No", "no_no"),
            ("Consuela: Clean Screen", "clean"),
            ("Kerry: Shred & Fire 🤘", "shred"),
            ("Spaceman: Space Bong & Cough 🛸", "smoke"),
            ("Test Cartoon Speech Bubble", "bubble_test"),
        ]
        for (title, key) in previews {
            let item = NSMenuItem(title: title, action: #selector(menuPreviewAnimation(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = key
            previewMenu.addItem(item)
        }
        previewRoot.submenu = previewMenu
        menu.addItem(previewRoot)

        menu.addItem(.separator())

        // Screen picker (refreshed dynamically on menuWillOpen)
        let screenRoot = NSMenuItem(title: "Screen", action: nil, keyEquivalent: "")
        screenSubmenu = NSMenu()
        screenRoot.submenu = screenSubmenu
        menu.addItem(screenRoot)

        // Side picker (Left / Right)
        let sideRoot = NSMenuItem(title: "Side", action: nil, keyEquivalent: "")
        let sideMenu = NSMenu()
        sideLeftItem = NSMenuItem(title: "Left Edge", action: #selector(menuSelectSide(_:)), keyEquivalent: "")
        sideLeftItem.target = self
        sideLeftItem.representedObject = "left"
        sideMenu.addItem(sideLeftItem)
        sideRightItem = NSMenuItem(title: "Right Edge", action: #selector(menuSelectSide(_:)), keyEquivalent: "")
        sideRightItem.target = self
        sideRightItem.representedObject = "right"
        sideMenu.addItem(sideRightItem)
        sideRoot.submenu = sideMenu
        menu.addItem(sideRoot)

        // Visual size slider (Small Consuela ───●─── Large Consuela, 1-100% screen height, no numbers)
        let sizeItem = NSMenuItem()
        sizeSliderView = SizeSliderMenuView(icon: idleFrame, initialValue: heightPercent) { [weak self] pct in
            self?.handleSizeSliderChanged(pct)
        }
        sizeItem.view = sizeSliderView
        menu.addItem(sizeItem)

        menu.addItem(.separator())

        wakeMenuItem = NSMenuItem(title: "Always-On Wake Words ('Consuela' / 'Hey Kerry' / 'Spaceman')", action: #selector(menuToggleWakeWord), keyEquivalent: "")
        wakeMenuItem.target = self
        wakeMenuItem.state = .on
        menu.addItem(wakeMenuItem)

        menu.addItem(.separator())
        let settingsItem = NSMenuItem(title: "Settings...", action: #selector(menuOpenSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let quitItem = NSMenuItem(title: "Quit Consuela", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
        statusItem.menu = menu
    }

    func menuWillOpen(_ menu: NSMenu) {
        // Refresh connected monitors dynamically
        screenSubmenu.removeAllItems()
        let autoItem = NSMenuItem(title: "Active Screen (Follows Cursor)", action: #selector(menuSelectScreen(_:)), keyEquivalent: "")
        autoItem.target = self
        autoItem.representedObject = ""
        autoItem.state = selectedScreenKey.isEmpty ? .on : .off
        screenSubmenu.addItem(autoItem)
        screenSubmenu.addItem(.separator())

        for (idx, scr) in NSScreen.screens.enumerated() {
            let key = screenKey(for: scr, index: idx)
            let w = Int(scr.frame.width)
            let h = Int(scr.frame.height)
            let item = NSMenuItem(title: "\(scr.localizedName) (\(w)×\(h))", action: #selector(menuSelectScreen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = key
            item.state = (selectedScreenKey == key || selectedScreenKey == scr.localizedName) ? .on : .off
            screenSubmenu.addItem(item)
        }

        hideMenuItem.isEnabled = (state != .offscreen && state != .walkingOut)
        rebuildCharacterMenu()
        sideLeftItem.state = (entrySide == "left") ? .on : .off
        sideRightItem.state = (entrySide == "right") ? .on : .off
        sizeSliderView.slider.doubleValue = heightPercent
    }

    @objc func menuOpenSettings() {
        if settingsController == nil {
            settingsController = ConsuelaSettingsWindowController(backendURL: backendURL) { [weak self] in
                self?.refreshCharactersFromBackend()
            }
        }
        settingsController?.showAndRefresh()
    }

    @objc func menuSelectCharacter(_ sender: NSMenuItem) {
        let raw = (sender.representedObject as? String) ?? "consuela"
        let ch = normalizeCharacter(raw)
        defaultCharacter = ch
        activeCharacter = ch
        UserDefaults.standard.set(ch, forKey: udCharKey)
        previewPlacementOnScreen()
    }

    @objc private func menuSelectScreen(_ sender: NSMenuItem) {
        selectedScreenKey = (sender.representedObject as? String) ?? ""
        UserDefaults.standard.set(selectedScreenKey, forKey: udScreenKey)
        previewPlacementOnScreen()
    }

    @objc private func menuSelectSide(_ sender: NSMenuItem) {
        entrySide = ((sender.representedObject as? String) == "left") ? "left" : "right"
        UserDefaults.standard.set(entrySide, forKey: udSideKey)
        previewPlacementOnScreen()
    }

    private func handleSizeSliderChanged(_ pct: Double) {
        heightPercent = min(100.0, max(1.0, pct))
        UserDefaults.standard.set(heightPercent, forKey: udSizeKey)
        DispatchQueue.main.async {
            let screen = self.resolveTargetScreen()
            self.activeScreen = screen
            let sz = self.spriteDimensions(for: screen)
            let pt = self.standingOrigin(for: screen, size: sz)
            self.animTimer?.invalidate()
            self.idleLeaveTimer?.invalidate()
            self.window.setFrame(NSRect(x: pt.x, y: pt.y, width: sz.width, height: sz.height + 6), display: true)
            self.spriteView.flipX = self.inwardFlipX
            if self.state == .offscreen || self.state == .walkingOut {
                self.spriteView.image = self.currentIdleFrame
                self.spriteView.yOffset = 0
                self.spriteView.xOffset = 0
                self.spriteView.rotationDeg = 0
                self.spriteView.glowAlpha = 0
                self.spriteView.particleMode = ""
                self.state = .listening
            }
            self.window.alphaValue = 1.0
            self.window.orderFrontRegardless()

            self.previewHideTimer?.invalidate()
            self.previewHideTimer = Timer.scheduledTimer(withTimeInterval: 2.2, repeats: false) { [weak self] _ in
                guard let self = self else { return }
                if self.state == .listening {
                    self.walkOut()
                }
            }
        }
    }

    private func previewPlacementOnScreen() {
        // Walk cleanly onto the newly chosen screen & side so Adam sees it immediately
        DispatchQueue.main.async {
            self.previewHideTimer?.invalidate()
            self.idleLeaveTimer?.invalidate()
            self.animTimer?.invalidate()
            self.stopPsychonautCoughLoop()
            self.expectFollowUp = false
            self.wakeGeneration += 1
            self.stopSTT(stopAudioEngine: false)
            self.state = .offscreen
            self.window.alphaValue = 0
            self.walkIn {
                self.state = .listening
                self.scheduleWalkOut(after: 2.5)
            }
        }
    }

    func setStatusText(_ text: String) {
        DispatchQueue.main.async {
            self.statusMenuItem?.title = "Consuela: \(text)"
        }
    }

    @objc private func menuCallConsuela() {
        activeCharacter = defaultCharacter
        triggerWake(initialCommand: "")
    }

    @objc private func menuHideCharacter() {
        walkOut()
    }

    @objc private func menuDemo() {
        activeCharacter = defaultCharacter
        expectFollowUp = false
        let prompt: String
        if activeCharacter == "psychonaut" {
            prompt = "Say hello to Adam like a super stoned astronaut floating in space and ask what lights or tunes he wants."
        } else if activeCharacter == "kerry" {
            prompt = "Say hello to Adam in thrash-metal shredder style and ask what lights or music he wants cranked up."
        } else {
            prompt = "Say hello to Mr. Adam and remind him you need more lemon spray."
        }
        walkIn {
            self.sendToBackend(text: prompt)
        }
    }

    @objc private func menuPreviewAnimation(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        expectFollowUp = false
        if key == "smoke" {
            activeCharacter = "psychonaut"
            walkIn {
                self.runStandaloneAnimation(animation: "smoke", duration: 4.5, bubbleText: "")
            }
            return
        }
        if key == "shred" {
            activeCharacter = "kerry"
            walkIn {
                self.runStandaloneAnimation(animation: "shred", duration: 4.0, bubbleText: "")
            }
            return
        }
        if key == "clean" {
            activeCharacter = "consuela"
            walkIn {
                self.runStandaloneAnimation(animation: "clean", duration: 3.5, bubbleText: "")
            }
            return
        }
        if key == "bubble_test" {
            activeCharacter = defaultCharacter
            let msg: String
            if activeCharacter == "psychonaut" {
                msg = "Whoa... duuude, your audio is muted, man. Far out."
            } else if activeCharacter == "kerry" {
                msg = "Audio is muted, man. Still shredding though."
            } else {
                msg = "No... no... Audio is muted, Mr. Adam. We need more lemon spray."
            }
            walkIn {
                self.sendPreviewSpeak(
                    text: msg,
                    animation: self.activeCharacter == "consuela" ? "no_no" : "idle",
                    showBubble: "always"
                )
            }
            return
        }
        activeCharacter = "consuela"
        let sampleLines: [String: String] = [
            "lights_on": "Okay, I do. Lights on now, Mr. Adam.",
            "lights_off": "Okay, Mr. Adam. Lights off now.",
            "all_off": "Everything off now, Mr. Adam. I clean.",
            "climate": "Okay, thermostat set now, Mr. Adam.",
            "climate_heat": "Okay, Mr. Adam. I turn heat up to seventy two.",
            "climate_cool": "Okay, Mr. Adam. I turn AC down to sixty six.",
            "lookup": "Let me check... upstairs is sixty three, Mr. Adam.",
            "media": "Okay, Mr. Adam. TV and music ready.",
            "no_no": "No... no... No English, Mr. Adam.",
        ]
        let line = sampleLines[key] ?? "No... no... We need more lemon spray."
        walkIn {
            self.sendPreviewSpeak(text: line, animation: key, showBubble: "auto")
        }
    }

    private func sendPreviewSpeak(text: String, animation: String, showBubble: String = "auto") {
        stopSTT(stopAudioEngine: !alwaysListenWakeWord)
        askGeneration += 1
        let aGen = askGeneration
        startThinkingBob()
        guard let url = URL(string: backendURL + "/speak") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 30
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["text": text, "animation": animation, "character": activeCharacter, "stream": true])
        URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
            guard let self = self else { return }
            guard let data = data,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let audioPath = obj["audio_path"] as? String?,
                  let streamURL = obj["stream_url"] as? String?,
                  !((audioPath ?? "").isEmpty && (streamURL ?? "").isEmpty) else {
                DispatchQueue.main.async {
                    guard aGen == self.askGeneration, self.state == .thinking else { return }
                    self.animTimer?.invalidate()
                    self.stopPsychonautCoughLoop()
                    self.state = .listening
                    self.scheduleWalkOut(after: 1.0)
                }
                return
            }
            let anim = (obj["animation"] as? String) ?? animation
            DispatchQueue.main.async {
                guard aGen == self.askGeneration, self.state == .thinking else { return }
                self.playAudioAndAnimate(path: audioPath ?? "", streamURL: streamURL ?? "", animation: anim, text: text, showBubble: showBubble)
            }
        }.resume()
    }

    @objc private func menuTypeCommand() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Ask Assistant"
        alert.informativeText = "Type a Home Assistant command (e.g. 'Turn off the office lights'):"
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        alert.accessoryView = input
        alert.addButton(withTitle: "Ask")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = input
        if alert.runModal() == .alertFirstButtonReturn {
            let txt = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !txt.isEmpty {
                activeCharacter = defaultCharacter
                expectFollowUp = false
                walkIn {
                    self.sendToBackend(text: txt)
                }
            }
        }
    }

    @objc private func menuToggleWakeWord() {
        alwaysListenWakeWord.toggle()
        wakeMenuItem.state = alwaysListenWakeWord ? .on : .off
        if alwaysListenWakeWord {
            setStatusText("Listening ('Consuela' / 'Hey Kerry' / 'Spaceman')...")
            if state == .offscreen {
                startSTT(alreadyAwake: false)
            }
        } else {
            stopSTT(stopAudioEngine: true)
            setStatusText("Wake word off (use ⌃⌥C)")
        }
    }

    @objc private func menuQuit() {
        sseClient?.stop()
        hideSpeechBubble()
        stopSTT(stopAudioEngine: true)
        NSApp.terminate(nil)
    }

    // MARK: - Global Hotkey: Control + Option + C
    private func setupGlobalHotkey() {
        var hotKeyRef: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x434F4E53), id: 1) // 'CONS'
        let modifiers: UInt32 = UInt32(controlKey | optionKey)
        let keyCode: UInt32 = 8 // 'C'
        RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef)

        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, _, userData in
            guard let ptr = userData else { return noErr }
            let delegate = Unmanaged<ConsuelaAppDelegate>.fromOpaque(ptr).takeUnretainedValue()
            DispatchQueue.main.async {
                delegate.activeCharacter = delegate.defaultCharacter
                delegate.triggerWake(initialCommand: "")
            }
            return noErr
        }, 1, &eventType, selfPtr, nil)
    }

    // MARK: - Walk & Idle Animations
    func walkIn(completion: @escaping () -> Void) {
        DispatchQueue.main.async {
            self.idleLeaveTimer?.invalidate()
            self.previewHideTimer?.invalidate()
            let screen = self.resolveTargetScreen()
            let sz = self.spriteDimensions(for: screen)
            if self.state == .walkingIn {
                // Already walking onto screen (e.g. pre-walk during TTS): queue completion smoothly!
                self.walkInCompletions.append(completion)
                return
            }
            if self.state == .listening || self.state == .thinking || self.state == .speaking {
                // Ensure size/position stays synced if settings changed while onscreen
                let curPt = self.standingOrigin(for: screen, size: sz)
                self.window.setFrame(NSRect(x: curPt.x, y: curPt.y, width: sz.width, height: sz.height + 6), display: true)
                self.spriteView.flipX = self.inwardFlipX
                if self.state == .listening {
                    self.spriteView.image = self.currentIdleFrame
                }
                completion()
                return
            }

            self.walkInCompletions = [completion]

            self.activeScreen = screen
            let targetPt = self.standingOrigin(for: screen, size: sz)
            let startPt = self.offscreenOrigin(for: screen, size: sz)
            self.walkTargetX = targetPt.x
            self.window.setFrame(NSRect(x: startPt.x, y: startPt.y, width: sz.width, height: sz.height + 6), display: true)
            self.window.alphaValue = 1.0
            self.window.orderFrontRegardless()

            let fromLeft = (self.entrySide == "left")
            let stepPx: CGFloat = max(4.2, sz.width / 30.0)

            self.state = .walkingIn
            self.spriteView.flipX = !fromLeft // face right walking in from left, face left walking in from right
            self.walkStep = 0
            self.animTimer?.invalidate()

            self.animTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] t in
                guard let self = self else { t.invalidate(); return }
                var origin = self.window.frame.origin
                origin.x += fromLeft ? stepPx : -stepPx
                self.walkStep += 1
                let frames = self.currentWalkFrames
                let frameIdx = (self.walkStep / 5) % frames.count
                self.spriteView.image = frames[frameIdx]
                if self.activeCharacter == "psychonaut" {
                    // Smooth zero-G floating hover + backpack smoke trail!
                    self.spriteView.yOffset = 8.0 + sin(CGFloat(self.walkStep) * 0.22) * 6.0
                    self.spriteView.particleTick = self.walkStep
                    self.spriteView.particleMode = "smoke"
                } else {
                    self.spriteView.yOffset = (frameIdx % 2 == 1) ? 3.0 : 0.0
                    self.spriteView.particleMode = ""
                }

                let arrived = fromLeft ? (origin.x >= self.walkTargetX) : (origin.x <= self.walkTargetX)
                if arrived {
                    origin.x = self.walkTargetX
                    self.window.setFrameOrigin(origin)
                    t.invalidate()
                    self.spriteView.flipX = self.inwardFlipX // face inward toward the screen while talking
                    self.spriteView.yOffset = 0
                    self.spriteView.particleMode = ""
                    self.spriteView.image = self.currentIdleFrame
                    let pending = self.walkInCompletions
                    self.walkInCompletions.removeAll()
                    for cb in pending { cb() }
                } else {
                    self.window.setFrameOrigin(origin)
                }
            }
        }
    }

    private func walkOut() {
        DispatchQueue.main.async {
            if self.state == .offscreen || self.state == .walkingOut { return }
            self.idleLeaveTimer?.invalidate()
            self.previewHideTimer?.invalidate()
            self.animTimer?.invalidate()
            self.lipTimer?.invalidate()
            self.lipTimer = nil
            self.player?.stop()
            self.ackPlayer?.stop()
            self.streamPlayer.stop()
            self.stopPsychonautCoughLoop()
            self.hideSpeechBubble()
            self.expectFollowUp = false
            self.wakeGeneration += 1
            self.speakGeneration += 1
            self.askGeneration += 1
            // Kill active Deepgram Flux listening immediately when walking offscreen!
            self.stopSTT(stopAudioEngine: false)
            self.state = .walkingOut
            self.setStatusText("Listening ('Consuela' / 'Hey Kerry' / 'Spaceman')...")
            let screen = self.activeScreen ?? self.resolveTargetScreen()
            let sz = self.spriteDimensions(for: screen)
            let exitPt = self.offscreenOrigin(for: screen, size: sz)
            let toLeft = (self.entrySide == "left")
            let stepPx: CGFloat = max(4.2, sz.width / 30.0)

            self.spriteView.flipX = toLeft // face left walking out left, face right walking out right
            self.walkStep = 0
            self.animTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] t in
                guard let self = self else { t.invalidate(); return }
                var origin = self.window.frame.origin
                origin.x += toLeft ? -stepPx : stepPx
                self.walkStep += 1
                let frames = self.currentWalkFrames
                let frameIdx = (self.walkStep / 5) % frames.count
                self.spriteView.image = frames[frameIdx]
                if self.activeCharacter == "psychonaut" {
                    self.spriteView.yOffset = 8.0 + sin(CGFloat(self.walkStep) * 0.22) * 6.0
                    self.spriteView.particleTick = self.walkStep
                    self.spriteView.particleMode = "smoke"
                } else {
                    self.spriteView.yOffset = (frameIdx % 2 == 1) ? 3.0 : 0.0
                    self.spriteView.particleMode = ""
                }

                let exited = toLeft ? (origin.x <= exitPt.x) : (origin.x >= exitPt.x)
                if exited {
                    origin.x = exitPt.x
                    self.window.setFrameOrigin(origin)
                    self.window.alphaValue = 0.0
                    self.spriteView.yOffset = 0
                    self.spriteView.particleMode = ""
                    self.spriteView.glowAlpha = 0
                    self.state = .offscreen
                    self.sttAlreadyAwake = false
                    t.invalidate()
                    if self.alwaysListenWakeWord {
                        // Return strictly to passive on-device wake-word listening (NEVER leave Deepgram Flux open offscreen!)
                        self.startSTT(alreadyAwake: false)
                    } else {
                        self.stopSTT(stopAudioEngine: true)
                        self.setStatusText("Wake word off (use ⌃⌥C)")
                    }
                } else {
                    self.window.setFrameOrigin(origin)
                }
            }
        }
    }

    private func startPsychonautCoughLoop() {
        stopPsychonautCoughLoop()
        if SystemAudio.isMuted() { return }
        let audioPath: String
        if let res = Bundle.main.resourcePath,
           FileManager.default.fileExists(atPath: res + "/audio/psychonaut_cough.wav") {
            audioPath = res + "/audio/psychonaut_cough.wav"
        } else {
            let repoDir = (Bundle.main.object(forInfoDictionaryKey: "ConsuelaRepoDir") as? String)
                ?? FileManager.default.currentDirectoryPath
            audioPath = repoDir + "/assets/audio/psychonaut_cough.wav"
        }
        guard FileManager.default.fileExists(atPath: audioPath),
              let p = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: audioPath)) else { return }
        p.volume = 0.65
        p.numberOfLoops = -1
        p.prepareToPlay()
        p.play()
        self.coughPlayer = p
    }

    private func stopPsychonautCoughLoop() {
        coughPlayer?.stop()
        coughPlayer = nil
    }

    /// Space-bong waiting loop while Spaceman is onscreen listening/waiting (silent so cough never trips the mic!)
    func startSpacemanWaitingLoop() {
        DispatchQueue.main.async {
            guard self.activeCharacter == "psychonaut",
                  self.state == .listening,
                  self.psychonautThinkFrames.count >= 4 else { return }
            self.animTimer?.invalidate()
            self.cleanTick = 0
            self.spriteView.xOffset = 0
            self.spriteView.yOffset = 0
            self.spriteView.rotationDeg = 0
            self.spriteView.image = self.psychonautThinkFrames[0]
            self.spriteView.particleMode = "smoke"
            self.spriteView.glowColor = NSColor(calibratedRed: 0.14, green: 0.88, blue: 0.72, alpha: 1.0)
            self.animTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] t in
                guard let self = self, self.state == .listening, self.activeCharacter == "psychonaut" else {
                    t.invalidate()
                    return
                }
                self.cleanTick += 1
                // Slow, chill space-bong cycle (~0.95s per pose so it never looks jerky)
                let idx = (self.cleanTick / 28) % self.psychonautThinkFrames.count
                self.spriteView.image = self.psychonautThinkFrames[idx]
                self.spriteView.yOffset = 2.0 + sin(CGFloat(self.cleanTick) * 0.08) * 2.0
                self.spriteView.particleTick = self.cleanTick
                self.spriteView.particleMode = "smoke"
                self.spriteView.glowAlpha = 0.20 + 0.08 * abs(sin(CGFloat(self.cleanTick) * 0.10))
            }
        }
    }

    private func startThinkingBob() {
        DispatchQueue.main.async {
            self.state = .thinking
            self.animTimer?.invalidate()
            self.stopPsychonautCoughLoop()
            self.hideSpeechBubble()
            self.thinkPhase = 0
            self.cleanTick = 0
            self.spriteView.xOffset = 0
            self.spriteView.yOffset = 0
            self.spriteView.rotationDeg = 0
            self.spriteView.glowAlpha = 0
            self.spriteView.particleMode = ""

            if let plugin = self.activePlugin() {
                self.setStatusText("\(plugin.name): Thinking...")
                if !plugin.thinkLoopPath.isEmpty,
                   !SystemAudio.isMuted(),
                   FileManager.default.fileExists(atPath: plugin.thinkLoopPath),
                   let p = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: plugin.thinkLoopPath)) {
                    p.volume = 0.65
                    p.numberOfLoops = -1
                    p.prepareToPlay()
                    p.play()
                    self.coughPlayer = p
                }
                let frames = plugin.thinkFrames.isEmpty ? [self.currentIdleFrame] : plugin.thinkFrames
                self.spriteView.image = frames[0]
                self.spriteView.particleMode = plugin.particleMode
                self.spriteView.glowColor = plugin.glowColor
                self.animTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
                    guard let self = self else { return }
                    self.cleanTick += 1
                    let idx = (self.cleanTick / 12) % frames.count
                    self.spriteView.image = frames[idx]
                    self.spriteView.particleTick = self.cleanTick
                    self.spriteView.particleMode = plugin.particleMode
                    self.spriteView.glowAlpha = plugin.glowColor != nil ? (0.20 + 0.10 * abs(sin(CGFloat(self.cleanTick) * 0.14))) : 0
                }
            } else if self.activeCharacter == "psychonaut", self.psychonautThinkFrames.count >= 4 {
                self.setStatusText("Spaceman: Ripping the space bong... 🛸💨")
                self.spriteView.image = self.psychonautThinkFrames[0]
                self.spriteView.particleMode = "smoke"
                self.spriteView.glowColor = NSColor(calibratedRed: 0.14, green: 0.88, blue: 0.72, alpha: 1.0)
                self.startPsychonautCoughLoop()
                self.animTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
                    guard let self = self else { return }
                    self.cleanTick += 1
                    // Smooth space-bong rip -> puff -> cough burst -> chill look around (~0.85s per pose)
                    let idx = (self.cleanTick / 26) % self.psychonautThinkFrames.count
                    self.spriteView.image = self.psychonautThinkFrames[idx]
                    self.spriteView.yOffset = 2.0 + sin(CGFloat(self.cleanTick) * 0.09) * 2.0
                    self.spriteView.particleTick = self.cleanTick
                    self.spriteView.particleMode = "smoke"
                    self.spriteView.glowAlpha = 0.22 + 0.10 * abs(sin(CGFloat(self.cleanTick) * 0.12))
                }
            } else if self.activeCharacter == "kerry", self.kerryShredFrames.count >= 4 {
                self.setStatusText("Kerry: Shredding! 🤘🔥")
                self.spriteView.image = self.kerryShredFrames[0]
                self.spriteView.particleMode = "inferno"
                self.spriteView.glowColor = NSColor(calibratedRed: 1.0, green: 0.30, blue: 0.05, alpha: 1.0)
                self.animTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
                    guard let self = self else { return }
                    self.cleanTick += 1
                    let idx = (self.cleanTick / 4) % self.kerryShredFrames.count // fast thrash headbanging + guitar shredding!
                    self.spriteView.image = self.kerryShredFrames[idx]
                    self.spriteView.particleTick = self.cleanTick
                    self.spriteView.particleMode = "inferno"
                    self.spriteView.glowAlpha = 0.38 + 0.16 * abs(sin(CGFloat(self.cleanTick) * 0.28))
                }
            } else if self.cleanFrames.count >= 4 {
                self.setStatusText("Consuela: Cleaning...")
                self.spriteView.image = self.cleanFrames[0]
                self.animTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 24.0, repeats: true) { [weak self] _ in
                    guard let self = self else { return }
                    self.cleanTick += 1
                    let idx = (self.cleanTick / 4) % self.cleanFrames.count // ~6fps crisp circular window-wiping loop, feet planted
                    self.spriteView.image = self.cleanFrames[idx]
                }
            } else {
                self.setStatusText("Thinking...")
                self.spriteView.image = self.currentIdleFrame
            }
        }
    }

    func scheduleWalkOut(after seconds: TimeInterval = 5.0) {
        DispatchQueue.main.async {
            self.idleLeaveTimer?.invalidate()
            self.idleLeaveTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
                guard let self = self else { return }
                if self.state == .listening {
                    self.walkOut()
                }
            }
        }
    }

    // MARK: - Audio Playback + 30fps Syllable Lip-Sync & State Transitions (No Body Rocking)
    private func computeAudioMouthLevel(avgDb: Float, peakDb: Float) -> Int {
        // Track rolling voice energy so loud continuous speech still articulates every syllable
        smoothDb = smoothDb * 0.72 + peakDb * 0.28
        if peakDb < -28.0 && avgDb < -34.0 {
            mouthOpenStreak = 0
            mouthClosedCooldown = 0
            return 0 // silence / pause between words -> mouth cleanly closed
        }
        if mouthClosedCooldown > 0 {
            mouthClosedCooldown -= 1
            return 0 // brief consonant closure between syllables
        }
        let rising = (peakDb - smoothDb) > 1.2
        if mouthOpenStreak >= 4 && !rising {
            // Never let the jaw hang stuck open: snap closed for 2-3 frames to articulate next syllable
            mouthOpenStreak = 0
            mouthClosedCooldown = 2
            return 0
        }
        if mouthOpenStreak >= 6 {
            mouthOpenStreak = 0
            mouthClosedCooldown = 2
            return 0
        }
        mouthOpenStreak += 1
        if peakDb > -8.0 || rising {
            return 3 // wide open on stressed vowel
        } else if peakDb > -16.0 {
            return 2 // medium open
        } else {
            return 1 // small open
        }
    }

    private func buildTextMouthTimeline(text: String) -> [Int] {
        // Turn spoken text into a crisp 30fps syllable mouth sequence (0=closed, 1=small, 2=med, 3=wide)
        var frames: [Int] = []
        let vowels = Set("aeiouyAEIOUY")
        let pauses = Set(".,!?;:-")
        let words = text.split(separator: " ")
        for (wi, w) in words.enumerated() {
            var lastWasVowel = false
            for ch in w {
                if pauses.contains(ch) {
                    frames.append(contentsOf: [0, 0, 0, 0, 0])
                    lastWasVowel = false
                } else if vowels.contains(ch) {
                    if !lastWasVowel {
                        frames.append(contentsOf: [2, 3, 2, 1])
                    } else {
                        frames.append(contentsOf: [2, 1])
                    }
                    lastWasVowel = true
                } else {
                    frames.append(0)
                    lastWasVowel = false
                }
            }
            if wi < words.count - 1 {
                frames.append(contentsOf: [0, 0]) // short breath/gap between words
            }
        }
        if frames.isEmpty {
            frames = [0, 2, 3, 1, 0, 2, 3, 0]
        }
        frames.append(contentsOf: [0, 0, 0, 0, 0, 0])
        return frames
    }

    private func renderActionFrame(animation: String, mouthLevel: Int, prePair: [NSImage]?, pair: [NSImage]?, transitionTicks: Int) {
        let phase = CGFloat(self.speakTick) * 0.22
        let inPre = (prePair != nil && self.speakTick <= transitionTicks)
        let justFlipped = (prePair != nil && self.speakTick > transitionTicks && self.speakTick <= transitionTicks + 5)
        let mouthOpen = mouthLevel > 0

        // Feet planted deadpan — zero weird rocking back and forth!
        self.spriteView.xOffset = 0
        self.spriteView.yOffset = 0
        self.spriteView.rotationDeg = 0
        self.spriteView.particleTick = self.speakTick
        self.spriteView.particleMode = ""
        self.spriteView.glowColor = nil
        self.spriteView.glowAlpha = 0

        if let plugin = self.activePlugin() {
            self.spriteView.particleMode = plugin.particleMode
            self.spriteView.glowColor = plugin.glowColor
            if (animation == "custom" || animation == plugin.thinkingMode), !plugin.thinkFrames.isEmpty {
                let idx = (self.speakTick / 12) % plugin.thinkFrames.count
                self.spriteView.image = plugin.thinkFrames[idx]
                if plugin.glowColor != nil {
                    self.spriteView.glowAlpha = 0.20 + 0.10 * abs(sin(CGFloat(self.speakTick) * 0.14))
                }
                return
            }
            let frames = self.currentTalkFrames
            let idx: Int
            if plugin.talkMode == "calm_poses" {
                let calmCycle = [0, 1, 0, 2]
                idx = calmCycle[(self.speakTick / 45) % calmCycle.count]
            } else {
                idx = mouthLevel
            }
            let clamped = max(0, min(frames.count - 1, idx))
            self.spriteView.image = frames[clamped]
            if plugin.glowColor != nil {
                let voiceEnergy = max(0.0, min(1.0, CGFloat((self.smoothDb + 40.0) / 30.0)))
                self.spriteView.glowAlpha = 0.14 + 0.24 * voiceEnergy
            }
            return
        }

        if animation == "smoke" || (self.activeCharacter == "psychonaut" && animation == "clean") {
            if self.psychonautThinkFrames.count >= 4 {
                let idx = (self.speakTick / 26) % self.psychonautThinkFrames.count
                self.spriteView.image = self.psychonautThinkFrames[idx]
                self.spriteView.yOffset = 2.0 + sin(CGFloat(self.speakTick) * 0.09) * 2.0
                self.spriteView.particleMode = "smoke"
                self.spriteView.glowColor = NSColor(calibratedRed: 0.14, green: 0.88, blue: 0.72, alpha: 1.0)
                self.spriteView.glowAlpha = 0.22 + 0.10 * abs(sin(phase * 0.6))
                return
            }
        }

        if animation == "shred" || (self.activeCharacter == "kerry" && animation == "clean") {
            if self.kerryShredFrames.count >= 4 {
                let idx = (self.speakTick / 4) % self.kerryShredFrames.count
                self.spriteView.image = self.kerryShredFrames[idx]
                self.spriteView.particleMode = "inferno"
                self.spriteView.glowColor = NSColor(calibratedRed: 1.0, green: 0.30, blue: 0.05, alpha: 1.0)
                self.spriteView.glowAlpha = 0.38 + 0.16 * abs(sin(phase * 1.4))
                return
            }
        }

        if self.activeCharacter == "psychonaut" {
            // Smooth, laid-back stoner astronaut talking — NEVER rapidly snap full-arm gestures per syllable!
            // Hold calm poses for ~1.5s each (idle -> chill hand -> idle -> chill peace sign) + smooth zero-G float & visor glow synced to voice energy.
            let frames = self.currentTalkFrames
            let calmCycle = [0, 1, 0, 2]
            let poseIdx = calmCycle[(self.speakTick / 45) % calmCycle.count]
            let clamped = max(0, min(frames.count - 1, poseIdx))
            self.spriteView.image = frames[clamped]
            self.spriteView.yOffset = 2.5 + sin(CGFloat(self.speakTick) * 0.09) * 2.5
            let voiceEnergy = max(0.0, min(1.0, CGFloat((self.smoothDb + 40.0) / 30.0)))
            if animation == "climate_heat" {
                self.spriteView.particleMode = "heat"
                self.spriteView.glowColor = NSColor(calibratedRed: 1.0, green: 0.34, blue: 0.08, alpha: 1.0)
                self.spriteView.glowAlpha = 0.24 + 0.18 * voiceEnergy
            } else if animation == "climate_cool" {
                self.spriteView.particleMode = "cool"
                self.spriteView.glowColor = NSColor(calibratedRed: 0.30, green: 0.84, blue: 1.0, alpha: 1.0)
                self.spriteView.glowAlpha = 0.24 + 0.16 * voiceEnergy
            } else {
                self.spriteView.particleMode = "smoke"
                self.spriteView.glowColor = NSColor(calibratedRed: 0.16, green: 0.90, blue: 0.74, alpha: 1.0)
                self.spriteView.glowAlpha = 0.14 + 0.26 * voiceEnergy
            }
            return
        }

        if self.activeCharacter == "kerry" {
            let frames = self.currentTalkFrames
            let clamped = max(0, min(frames.count - 1, mouthLevel))
            self.spriteView.image = frames[clamped]
            if animation == "climate_heat" {
                self.spriteView.particleMode = "inferno"
                self.spriteView.glowColor = NSColor(calibratedRed: 1.0, green: 0.30, blue: 0.05, alpha: 1.0)
                self.spriteView.glowAlpha = 0.34 + 0.14 * abs(sin(phase * 1.6))
            } else if animation == "climate_cool" {
                self.spriteView.particleMode = "cool"
                self.spriteView.glowColor = NSColor(calibratedRed: 0.30, green: 0.84, blue: 1.0, alpha: 1.0)
                self.spriteView.glowAlpha = 0.28 + 0.10 * sin(phase)
            } else if animation == "lights_on" && !inPre {
                self.spriteView.glowColor = NSColor(calibratedRed: 1.0, green: 0.90, blue: 0.35, alpha: 1.0)
                self.spriteView.glowAlpha = 0.28
            }
            return
        }

        if animation == "clean", self.cleanFrames.count >= 4 {
            let idx = (self.speakTick / 5) % self.cleanFrames.count
            self.spriteView.image = self.cleanFrames[idx]
            return
        }

        if let activePair = (inPre ? prePair : pair), activePair.count >= 2 {
            self.spriteView.image = activePair[mouthOpen ? 1 : 0]
            switch animation {
            case "lights_on":
                if !inPre {
                    self.spriteView.glowColor = NSColor(calibratedRed: 1.0, green: 0.92, blue: 0.32, alpha: 1.0)
                    self.spriteView.glowAlpha = justFlipped ? 0.65 : (0.30 + 0.12 * sin(phase * 1.4))
                }
            case "lights_off":
                if inPre {
                    self.spriteView.glowColor = NSColor(calibratedRed: 1.0, green: 0.90, blue: 0.35, alpha: 1.0)
                    self.spriteView.glowAlpha = 0.34
                }
            case "climate_heat":
                if inPre {
                    self.spriteView.glowColor = NSColor(calibratedRed: 1.0, green: 0.45, blue: 0.12, alpha: 1.0)
                    self.spriteView.glowAlpha = 0.12
                } else {
                    self.spriteView.particleMode = "heat"
                    self.spriteView.glowColor = NSColor(calibratedRed: 1.0, green: 0.34, blue: 0.08, alpha: 1.0)
                    self.spriteView.glowAlpha = justFlipped ? 0.55 : (0.30 + 0.14 * abs(sin(phase * 2.2)))
                }
            case "climate_cool":
                if inPre {
                    self.spriteView.glowColor = NSColor(calibratedRed: 0.35, green: 0.80, blue: 1.0, alpha: 1.0)
                    self.spriteView.glowAlpha = 0.12
                } else {
                    self.spriteView.particleMode = "cool"
                    self.spriteView.glowColor = NSColor(calibratedRed: 0.30, green: 0.84, blue: 1.0, alpha: 1.0)
                    self.spriteView.glowAlpha = justFlipped ? 0.52 : (0.28 + 0.12 * sin(phase * 1.4))
                }
            case "climate":
                self.spriteView.glowColor = NSColor(calibratedRed: 0.35, green: 0.78, blue: 1.0, alpha: 1.0)
                self.spriteView.glowAlpha = 0.20 + 0.08 * sin(phase)
            default:
                break
            }
        } else {
            let frames = self.currentTalkFrames
            let clamped = max(0, min(frames.count - 1, mouthLevel))
            self.spriteView.image = frames[clamped]
        }
    }

    private func prePairFor(_ animation: String) -> [NSImage]? {
        switch animation {
        case "lights_on": return self.actionFrames["lights_on_pre"]
        case "lights_off": return self.actionFrames["lights_off_pre"]
        case "climate_heat", "climate_cool": return self.actionFrames["climate"]
        default: return nil
        }
    }

    private func runStandaloneAnimation(animation: String, duration: Double, bubbleText: String) {
        DispatchQueue.main.async {
            self.stopSTT(stopAudioEngine: !self.alwaysListenWakeWord)
            self.animTimer?.invalidate()
            self.lipTimer?.invalidate()
            self.idleLeaveTimer?.invalidate()
            self.previewHideTimer?.invalidate()
            self.stopPsychonautCoughLoop()
            self.wakeGeneration += 1
            self.speakGeneration += 1
            let sGen = self.speakGeneration
            self.state = .speaking
            self.speakTick = 0
            self.setStatusText("Animating (\(animation))...")
            if let plugin = self.activePlugin() {
                if (animation == "custom" || animation == plugin.thinkingMode),
                   !plugin.thinkLoopPath.isEmpty,
                   !SystemAudio.isMuted(),
                   FileManager.default.fileExists(atPath: plugin.thinkLoopPath),
                   let p = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: plugin.thinkLoopPath)) {
                    p.volume = 0.65
                    p.numberOfLoops = -1
                    p.prepareToPlay()
                    p.play()
                    self.coughPlayer = p
                }
            } else if animation == "smoke" {
                self.startPsychonautCoughLoop()
            }
            if !bubbleText.isEmpty {
                self.showSpeechBubble(bubbleText)
            } else {
                self.hideSpeechBubble()
            }

            let pair = self.actionFrames[animation]
            let prePair = self.prePairFor(animation)
            let timeline = bubbleText.isEmpty ? [] : self.buildTextMouthTimeline(text: bubbleText)
            let totalTicks = max(15, max(Int(duration * 30.0), timeline.count))

            self.lipTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] t in
                guard let self = self, sGen == self.speakGeneration, self.state == .speaking else {
                    t.invalidate()
                    return
                }
                self.speakTick += 1
                if self.speakTick >= totalTicks {
                    t.invalidate()
                    self.stopLipSync()
                    self.state = .listening
                    self.scheduleWalkOut(after: 1.2)
                    return
                }
                let lvl = self.speakTick < timeline.count ? timeline[self.speakTick] : 0
                self.renderActionFrame(animation: animation, mouthLevel: lvl, prePair: prePair, pair: pair, transitionTicks: 17)
            }
        }
    }

    private func playAudioAndAnimate(path: String, streamURL: String = "", animation: String = "idle", text: String = "", showBubble: String = "auto") {
        DispatchQueue.main.async {
            self.stopSTT(stopAudioEngine: !self.alwaysListenWakeWord)
            self.animTimer?.invalidate()
            self.lipTimer?.invalidate()
            self.idleLeaveTimer?.invalidate()
            self.previewHideTimer?.invalidate()
            self.player?.stop()
            self.ackPlayer?.stop()
            self.streamPlayer.stop()
            self.stopPsychonautCoughLoop()
            self.speakGeneration += 1
            let sGen = self.speakGeneration
            self.state = .speaking
            self.speakTick = 0
            self.smoothDb = -45.0
            self.mouthOpenStreak = 0
            self.mouthClosedCooldown = 0

            let isMuted = SystemAudio.isMuted()
            let displayBubble = !text.isEmpty && (showBubble == "always" || (showBubble == "auto" && isMuted))
            if displayBubble {
                self.showSpeechBubble(text)
            } else {
                self.hideSpeechBubble()
            }
            self.setStatusText(isMuted ? "Bubble (\(animation))..." : "Talking (\(animation))...")

            let pair = self.actionFrames[animation]
            let prePair = self.prePairFor(animation)
            let transitionTicks = 17

            // When Mac audio is muted (or neither stream nor file provided), drive mouth cleanly from text timeline!
            if isMuted || (path.isEmpty && streamURL.isEmpty) {
                let timeline = self.buildTextMouthTimeline(text: text.isEmpty ? "No no no." : text)
                let wordCount = max(1, text.split(separator: " ").count)
                let durSecs = max(2.6, min(10.0, Double(wordCount) * 0.40 + 0.8))
                let minTicks = Int(durSecs * 30.0)
                let totalTicks = max(minTicks, timeline.count + 12)
                self.lipTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] t in
                    guard let self = self, sGen == self.speakGeneration, self.state == .speaking else {
                        t.invalidate()
                        return
                    }
                    self.speakTick += 1
                    if self.speakTick >= totalTicks {
                        t.invalidate()
                        self.finishSpeaking(speakGen: sGen)
                        return
                    }
                    let lvl = self.speakTick < timeline.count ? timeline[self.speakTick] : 0
                    self.renderActionFrame(animation: animation, mouthLevel: lvl, prePair: prePair, pair: pair, transitionTicks: transitionTicks)
                }
                return
            }

            // Live local Qwen3-TTS streaming path (~0.37s time-to-first-audio!)
            if !streamURL.isEmpty {
                self.streamPlayer.play(urlString: streamURL) { [weak self] in
                    self?.finishSpeaking(speakGen: sGen)
                }
                self.lipTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] t in
                    guard let self = self, sGen == self.speakGeneration, self.streamPlayer.isActive else {
                        t.invalidate()
                        return
                    }
                    self.speakTick += 1
                    let lvl = self.computeAudioMouthLevel(
                        avgDb: self.streamPlayer.currentAvgDb,
                        peakDb: self.streamPlayer.currentPeakDb
                    )
                    self.renderActionFrame(animation: animation, mouthLevel: lvl, prePair: prePair, pair: pair, transitionTicks: transitionTicks)
                }
                return
            }

            let url = URL(fileURLWithPath: path)
            do {
                let p = try AVAudioPlayer(contentsOf: url)
                p.delegate = self
                p.isMeteringEnabled = true
                p.prepareToPlay()
                p.play()
                self.player = p

                self.lipTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] t in
                    guard let self = self, sGen == self.speakGeneration, let pl = self.player, pl.isPlaying else {
                        t.invalidate()
                        return
                    }
                    self.speakTick += 1
                    pl.updateMeters()
                    let avgDb = pl.averagePower(forChannel: 0)
                    let peakDb = pl.peakPower(forChannel: 0)
                    let lvl = self.computeAudioMouthLevel(avgDb: avgDb, peakDb: peakDb)
                    self.renderActionFrame(animation: animation, mouthLevel: lvl, prePair: prePair, pair: pair, transitionTicks: transitionTicks)
                }
            } catch {
                NSLog("[Consuela] Audio play error: \(error)")
                self.finishSpeaking(speakGen: sGen)
            }
        }
    }

    func playWakeSiAck(wakeGen: Int, completion: @escaping () -> Void) {
        DispatchQueue.main.async {
            guard wakeGen == self.wakeGeneration else { return }
            if SystemAudio.isMuted() {
                completion()
                return
            }
            let audioPath: String
            if let plugin = self.activePlugin() {
                audioPath = plugin.wakeAckPath
            } else {
                let fname: String
                if self.activeCharacter == "psychonaut" {
                    fname = "psychonaut_whoa.wav"
                } else if self.activeCharacter == "kerry" {
                    fname = "kerry_yeah.wav"
                } else {
                    fname = "si.wav"
                }
                if let res = Bundle.main.resourcePath,
                   FileManager.default.fileExists(atPath: res + "/audio/" + fname) {
                    audioPath = res + "/audio/" + fname
                } else {
                    let repoDir = (Bundle.main.object(forInfoDictionaryKey: "ConsuelaRepoDir") as? String)
                        ?? FileManager.default.currentDirectoryPath
                    audioPath = repoDir + "/assets/audio/" + fname
                }
            }
            guard !audioPath.isEmpty, FileManager.default.fileExists(atPath: audioPath),
                  let p = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: audioPath)) else {
                completion()
                return
            }
            self.stopSTT(stopAudioEngine: !self.alwaysListenWakeWord)
            self.ackPlayer = p
            p.prepareToPlay()
            p.play()
            let wait = max(0.35, min(2.2, p.duration + 0.05))
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
                guard wakeGen == self.wakeGeneration else { return }
                completion()
            }
        }
    }

    private func stopLipSync() {
        lipTimer?.invalidate()
        lipTimer = nil
        stopPsychonautCoughLoop()
        hideSpeechBubble()
        spriteView.image = currentIdleFrame
        spriteView.yOffset = 0
        spriteView.xOffset = 0
        spriteView.rotationDeg = 0
        spriteView.glowColor = nil
        spriteView.glowAlpha = 0
        spriteView.particleMode = ""
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let sGen = speakGeneration
        finishSpeaking(speakGen: sGen)
    }

    private func finishSpeaking(speakGen: Int) {
        DispatchQueue.main.async {
            guard speakGen == self.speakGeneration, self.state == .speaking else { return }
            self.stopLipSync()
            self.state = .listening
            if self.expectFollowUp {
                self.expectFollowUp = false
                self.setStatusText("Listening...")
                self.startSpacemanWaitingLoop()
                self.startSTT(alreadyAwake: true)
                self.scheduleWalkOut(after: 5.0)
            } else {
                self.setStatusText("Done")
                self.scheduleWalkOut(after: 1.5)
            }
        }
    }

    // MARK: - Backend HTTP Call
    func sendToBackend(text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            scheduleWalkOut(after: 4.0)
            return
        }
        stopSTT(stopAudioEngine: !alwaysListenWakeWord)
        askGeneration += 1
        let aGen = askGeneration
        startThinkingBob()

        guard let url = URL(string: backendURL + "/ask") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 30
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["text": trimmed, "character": activeCharacter, "stream": true])

        URLSession.shared.dataTask(with: req) { [weak self] data, _, err in
            guard let self = self else { return }
            if let err = err {
                NSLog("[Consuela] Backend error: \(err)")
                DispatchQueue.main.async {
                    guard aGen == self.askGeneration, self.state == .thinking else { return }
                    self.animTimer?.invalidate()
                    self.stopPsychonautCoughLoop()
                    self.state = .listening
                    self.setStatusText("Backend offline")
                    self.scheduleWalkOut(after: 1.5)
                }
                return
            }
            guard let data = data,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                DispatchQueue.main.async {
                    guard aGen == self.askGeneration, self.state == .thinking else { return }
                    self.animTimer?.invalidate()
                    self.stopPsychonautCoughLoop()
                    self.state = .listening
                    self.scheduleWalkOut(after: 1.5)
                }
                return
            }
            let audioPath = (obj["audio_path"] as? String) ?? ""
            let streamURL = (obj["stream_url"] as? String) ?? ""
            guard !audioPath.isEmpty || !streamURL.isEmpty else {
                DispatchQueue.main.async {
                    guard aGen == self.askGeneration, self.state == .thinking else { return }
                    self.animTimer?.invalidate()
                    self.stopPsychonautCoughLoop()
                    self.state = .listening
                    self.scheduleWalkOut(after: 1.5)
                }
                return
            }
            let anim = (obj["animation"] as? String) ?? "idle"
            let sayText = (obj["say"] as? String) ?? ""
            DispatchQueue.main.async {
                guard aGen == self.askGeneration, self.state == .thinking else { return }
                self.playAudioAndAnimate(path: audioPath, streamURL: streamURL, animation: anim, text: sayText, showBubble: "auto")
            }
        }.resume()
    }
}

// MARK: - Entry Point
@main
struct ConsuelaMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = ConsuelaAppDelegate()
        app.delegate = delegate
        app.run()
    }
}
