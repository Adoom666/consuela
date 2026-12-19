import Cocoa
import AVFoundation
import Speech

// MARK: - Wake Word + On-Device Apple Speech Recognition (All AVAudioEngine work runs off main thread!)
extension ConsuelaAppDelegate {
    func requestPermissionsAndStartListening() {
        appLog("Auth check: speech=\(SFSpeechRecognizer.authorizationStatus().rawValue) mic=\(AVCaptureDevice.authorizationStatus(for: .audio).rawValue)")
        SFSpeechRecognizer.requestAuthorization { [weak self] authStatus in
            guard let self = self else { return }
            self.appLog("Speech auth callback: \(authStatus.rawValue)")
            if authStatus != .authorized {
                self.setStatusText("Grant Speech Recognition in Settings")
                return
            }
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                self.appLog("Mic auth callback: granted=\(granted)")
                if !granted {
                    self.setStatusText("Grant Microphone in Settings")
                    return
                }
                DispatchQueue.main.async {
                    self.setStatusText("Listening ('Consuela' / 'Hey Kerry' / 'Spaceman')...")
                    self.startSTT()
                }
            }
        }
    }

    func matchWakeWord(in raw: String, words: [String]) -> Range<String.Index>? {
        var best: Range<String.Index>? = nil
        for w in words {
            let pattern = "\\b" + NSRegularExpression.escapedPattern(for: w) + "\\b"
            if let r = raw.range(of: pattern, options: [.regularExpression, .caseInsensitive, .backwards]) {
                if best == nil || r.upperBound > best!.upperBound {
                    best = r
                }
            }
        }
        return best
    }

    func triggerWake(initialCommand: String) {
        idleLeaveTimer?.invalidate()
        wakeGeneration += 1
        let wGen = wakeGeneration
        expectFollowUp = true
        currentCommandText = initialCommand
        if initialCommand.isEmpty {
            // Say character wake ack right away when called, then open mic for command (guarded by wakeGeneration!)
            playWakeSiAck(wakeGen: wGen) {
                guard wGen == self.wakeGeneration,
                      self.state == .listening || self.state == .walkingIn else { return }
                self.restartSTTForCommand(wakeGen: wGen)
            }
        }
        walkIn {
            guard wGen == self.wakeGeneration else { return }
            self.state = .listening
            self.setStatusText("Listening for command...")
            self.startSpacemanWaitingLoop()
            self.scheduleWalkOut(after: 7.5)
            if !initialCommand.isEmpty {
                self.resetSilenceTimer()
            } else if SystemAudio.isMuted() {
                let ackBubble: String
                if let p = self.activePlugin() {
                    ackBubble = p.ackText
                } else if self.activeCharacter == "psychonaut" {
                    ackBubble = "Whoa... yeah man?"
                } else if self.activeCharacter == "kerry" {
                    ackBubble = "Yeah?"
                } else {
                    ackBubble = "Sí?"
                }
                self.showSpeechBubble(ackBubble)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    if self.state == .listening {
                        self.hideSpeechBubble()
                    }
                }
            }
        }
    }

    func restartSTTForCommand(wakeGen: Int) {
        stopSTT()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            guard wakeGen == self.wakeGeneration,
                  self.state == .listening || self.state == .walkingIn else { return }
            self.startSTT(alreadyAwake: true)
        }
    }

    func resetSilenceTimer() {
        DispatchQueue.main.async {
            self.silenceTimer?.invalidate()
            // Tightened fallback timer for one-breath Apple STT wake+command (Deepgram Flux handles ~260ms EOT when awake)
            self.silenceTimer = Timer.scheduledTimer(withTimeInterval: 0.85, repeats: false) { [weak self] _ in
                guard let self = self else { return }
                guard self.state == .listening || self.state == .walkingIn else { return }
                let cmd = self.currentCommandText.trimmingCharacters(in: .whitespacesAndNewlines)
                self.currentCommandText = ""
                if cmd.count >= 3 {
                    self.sendToBackend(text: cmd)
                } else {
                    self.scheduleWalkOut(after: 4.0)
                }
            }
        }
    }

    /// Runs strictly on `audioQueue` — never blocks the main UI / menubar thread!
    private func ensureAudioEngineRunningOnAudioQueue() -> Bool {
        if audioEngine.isRunning && audioTapInstalled {
            return true
        }
        // Use a fresh AVAudioEngine if previously stopped to avoid macOS AVAudioIOUnit GetIOUnit deadlocks
        if !audioEngine.isRunning && !audioTapInstalled {
            audioEngine = AVAudioEngine()
        }
        let inputNode = audioEngine.inputNode
        if audioTapInstalled {
            inputNode.removeTap(onBus: 0)
            audioTapInstalled = false
        }
        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0 && format.channelCount > 0 else {
            appLog("Audio input format invalid (sr=\(format.sampleRate), ch=\(format.channelCount))")
            return false
        }
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            guard let self = self else { return }
            self.sttLock.lock()
            let muted = self.micMuted
            let req = self.recognitionRequest
            self.sttLock.unlock()
            if !muted {
                if self.fluxClient.isActive {
                    self.fluxClient.appendAudioBuffer(buffer)
                } else {
                    req?.append(buffer)
                }
            }
        }
        audioTapInstalled = true
        audioEngine.prepare()
        do {
            try audioEngine.start()
            appLog("AVAudioEngine started cleanly (sr=\(Int(format.sampleRate)))")
            return true
        } catch {
            appLog("AVAudioEngine start failed: \(error)")
            inputNode.removeTap(onBus: 0)
            audioTapInstalled = false
            return false
        }
    }

    func stopSTT(stopAudioEngine: Bool = false) {
        // Bump generation FIRST so any async cancellation callback from the old task is ignored!
        sttGeneration += 1
        silenceTimer?.invalidate()
        silenceTimer = nil
        restartTimer?.invalidate()
        restartTimer = nil

        sttLock.lock()
        micMuted = true
        let oldReq = recognitionRequest
        recognitionRequest = nil
        sttLock.unlock()

        oldReq?.endAudio()
        recognitionTask?.cancel()
        recognitionTask = nil
        fluxClient.stop()

        if stopAudioEngine {
            audioQueue.async { [weak self] in
                guard let self = self else { return }
                if self.audioEngine.isRunning {
                    self.audioEngine.stop()
                }
                if self.audioTapInstalled {
                    self.audioEngine.inputNode.removeTap(onBus: 0)
                    self.audioTapInstalled = false
                }
                self.audioEngine.reset()
                self.appLog("AVAudioEngine stopped")
            }
        }
    }

    func startSTT(alreadyAwake: Bool = false, forceApple: Bool = false) {
        // Hard guard: NEVER start active command listening (Deepgram Flux or awake STT) while offscreen or walking out!
        if alreadyAwake && !(self.state == .listening || self.state == .walkingIn) {
            appLog("Blocked startSTT(alreadyAwake: true) in state=\(self.state)")
            stopSTT(stopAudioEngine: false)
            return
        }
        // Cancel old recognition task synchronously (fast), then start/verify audio engine off main thread!
        stopSTT(stopAudioEngine: false)
        let gen = sttGeneration
        self.sttAlreadyAwake = alreadyAwake
        self.currentCommandText = ""

        // Active command mode: use Deepgram Flux (~260ms semantic End-of-Turn) when configured!
        if alreadyAwake && !forceApple && fluxClient.isConfigured {
            audioQueue.async { [weak self] in
                guard let self = self else { return }
                guard self.ensureAudioEngineRunningOnAudioQueue() else {
                    DispatchQueue.main.async { self.setStatusText("Mic unavailable") }
                    return
                }
                DispatchQueue.main.async {
                    guard gen == self.sttGeneration,
                          self.state == .listening || self.state == .walkingIn else { return }
                    self.sttLock.lock()
                    self.micMuted = false
                    self.sttLock.unlock()
                    self.appLog("Deepgram Flux active turn started (gen=\(gen))")
                    self.fluxClient.startTurn(
                        onPartial: { [weak self] partial in
                            guard let self = self, gen == self.sttGeneration else { return }
                            guard self.state == .listening || self.state == .walkingIn else {
                                self.fluxClient.stop()
                                return
                            }
                            if !partial.isEmpty {
                                self.currentCommandText = partial
                                // Refresh safety walkout timer so a stalled Flux turn can never stay open forever!
                                self.scheduleWalkOut(after: 10.0)
                            }
                        },
                        onEndOfTurn: { [weak self] transcript in
                            guard let self = self, gen == self.sttGeneration else { return }
                            guard self.state == .listening || self.state == .walkingIn else {
                                self.fluxClient.stop()
                                return
                            }
                            let cleaned = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                            self.appLog("Deepgram Flux EndOfTurn: '\(cleaned)'")
                            if cleaned.count >= 3 {
                                self.sendToBackend(text: cleaned)
                            } else {
                                self.scheduleWalkOut(after: 4.0)
                            }
                        },
                        onError: { [weak self] errMsg in
                            guard let self = self, gen == self.sttGeneration else { return }
                            self.appLog("Deepgram Flux fallback to Apple STT: \(errMsg)")
                            if self.state == .listening || self.state == .walkingIn {
                                self.startSTT(alreadyAwake: true, forceApple: true)
                            }
                        }
                    )
                }
            }
            return
        }

        guard let recognizer = speechRecognizer, recognizer.isAvailable else {
            setStatusText("Speech unavailable")
            appLog("Speech recognizer unavailable")
            return
        }

        audioQueue.async { [weak self] in
            guard let self = self else { return }
            guard self.ensureAudioEngineRunningOnAudioQueue() else {
                DispatchQueue.main.async {
                    self.setStatusText("Mic unavailable — click to retry")
                }
                return
            }

            DispatchQueue.main.async {
                // If another stopSTT/startSTT happened while CoreAudio was initializing, bail cleanly
                guard gen == self.sttGeneration else { return }

                let req = SFSpeechAudioBufferRecognitionRequest()
                req.shouldReportPartialResults = true
                if self.preferOnDeviceSTT && recognizer.supportsOnDeviceRecognition {
                    req.requiresOnDeviceRecognition = true
                }

                self.sttLock.lock()
                self.recognitionRequest = req
                self.micMuted = false
                self.sttLock.unlock()

                // Apple STT sessions cap at ~55s; quietly swap request every 45s while offscreen (engine stays steady)
                self.restartTimer = Timer.scheduledTimer(withTimeInterval: 45.0, repeats: false) { [weak self] _ in
                    guard let self = self, gen == self.sttGeneration else { return }
                    if self.state == .offscreen && self.alwaysListenWakeWord {
                        self.startSTT(alreadyAwake: false)
                    }
                }

                self.recognitionTask = recognizer.recognitionTask(with: req) { [weak self] result, error in
                    guard let self = self else { return }
                    DispatchQueue.main.async {
                        // CRITICAL: ignore late/cancel callbacks from superseded recognition tasks!
                        guard gen == self.sttGeneration else { return }

                        if let result = result {
                            self.sttErrorCount = 0
                            let raw = result.bestTranscription.formattedString

                            if self.state == .offscreen {
                                // Match built-ins + all imported character plugin wake words using strict word boundaries (\b)!
                                var matchedChar: String? = nil
                                var matchedRange: Range<String.Index>? = nil
                                for (chName, words) in self.allWakeWordGroups() {
                                    if let r = self.matchWakeWord(in: raw, words: words) {
                                        if matchedRange == nil || r.upperBound > matchedRange!.upperBound {
                                            matchedRange = r
                                            matchedChar = chName
                                        }
                                    }
                                }
                                if let ch = matchedChar, let range = matchedRange {
                                    let after = String(raw[range.upperBound...])
                                        .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
                                    self.activeCharacter = ch
                                    self.appLog("Wake matched '\(ch)' after='\(after)'")
                                    self.triggerWake(initialCommand: after)
                                    return
                                }
                            } else if self.state == .listening || self.state == .walkingIn {
                                var cmd = raw
                                var foundWake = false
                                let activeWakeList: [String]
                                if let p = self.activePlugin(), !p.wakeWords.isEmpty {
                                    activeWakeList = p.wakeWords
                                } else if self.activeCharacter == "psychonaut" {
                                    activeWakeList = self.psychonautWakeWords
                                } else if self.activeCharacter == "kerry" {
                                    activeWakeList = self.kerryWakeWords
                                } else {
                                    activeWakeList = self.consuelaWakeWords
                                }
                                if let r = self.matchWakeWord(in: raw, words: activeWakeList) {
                                    cmd = String(raw[r.upperBound...])
                                    foundWake = true
                                }
                                cmd = cmd.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
                                if !foundWake && !self.sttAlreadyAwake {
                                    return
                                }
                                if cmd.count >= 3 && cmd != self.currentCommandText {
                                    self.currentCommandText = cmd
                                    self.scheduleWalkOut(after: 7.5)
                                    self.resetSilenceTimer()
                                }
                            }
                        }

                        if let error = error {
                            let nsErr = error as NSError
                            self.appLog("STT error (gen=\(gen), domain=\(nsErr.domain), code=\(nsErr.code)): \(error.localizedDescription)")
                            if self.preferOnDeviceSTT && nsErr.code != 1110 {
                                self.preferOnDeviceSTT = false
                                self.appLog("Falling back to non-on-device STT")
                            }
                            if self.state == .offscreen && self.alwaysListenWakeWord {
                                self.sttErrorCount += 1
                                let delay = nsErr.code == 1110 ? 0.4 : min(pow(2.0, Double(self.sttErrorCount - 1)), 15.0)
                                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                                    guard gen == self.sttGeneration, self.state == .offscreen, self.alwaysListenWakeWord else { return }
                                    self.startSTT(alreadyAwake: false)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
