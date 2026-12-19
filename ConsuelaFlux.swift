import Foundation
import AVFoundation
import Security

// MARK: - Deepgram Flux Streaming STT (~260ms Semantic End-of-Turn)
final class DeepgramFluxClient {
    private let stateLock = NSLock()
    private var _apiKey: String?
    private let wsQueue = DispatchQueue(label: "com.adam.consuela.flux", qos: .userInitiated)
    private let targetFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
    private let chunkBytes = 2560 // 80ms of 16kHz s16le mono (Flux recommended frame size)

    private var converter: AVAudioConverter?
    private var converterSrcFormat: AVAudioFormat?
    private var session: URLSession!
    private var wsTask: URLSessionWebSocketTask?
    private var pcmAccumulator = Data()
    private var _active = false
    private var _generation = 0
    private var latestTranscript = ""

    private var onPartial: ((String) -> Void)?
    private var onEndOfTurn: ((String) -> Void)?
    private var onError: ((String) -> Void)?

    var isConfigured: Bool {
        stateLock.lock()
        let ok = _apiKey != nil && !(_apiKey?.isEmpty ?? true)
        stateLock.unlock()
        return ok
    }

    var isActive: Bool {
        stateLock.lock()
        let act = _active
        stateLock.unlock()
        return act
    }

    private func currentGeneration() -> Int {
        stateLock.lock()
        let g = _generation
        stateLock.unlock()
        return g
    }

    private func setActive(_ val: Bool) {
        stateLock.lock()
        _active = val
        stateLock.unlock()
    }

    init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 15
        self.session = URLSession(configuration: cfg)
        // Load key asynchronously via /usr/bin/security (same ACL owner as add-generic-password -> zero Keychain popup!)
        reloadApiKey()
    }

    func reloadApiKey() {
        wsQueue.async { [weak self] in
            let loaded = DeepgramFluxClient.loadKeyViaSecurityCLI(service: "consuela-deepgram")
            guard let self = self else { return }
            self.stateLock.lock()
            self._apiKey = loaded
            self.stateLock.unlock()
        }
    }

    private static func loadKeyViaSecurityCLI(service: String) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        proc.arguments = ["find-generic-password", "-s", service, "-w"]
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return nil }
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            let key = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return key.isEmpty ? nil : key
        } catch {
            return nil
        }
    }

    func startTurn(
        onPartial: @escaping (String) -> Void,
        onEndOfTurn: @escaping (String) -> Void,
        onError: @escaping (String) -> Void
    ) {
        stateLock.lock()
        let key = _apiKey
        stateLock.unlock()
        guard let key = key, !key.isEmpty else {
            onError("No Deepgram key")
            return
        }
        // Synchronously bump generation and mark active before touching wsQueue so stop() races never win!
        stateLock.lock()
        _generation += 1
        let gen = _generation
        _active = true
        stateLock.unlock()

        wsQueue.async { [weak self] in
            guard let self = self else { return }
            self.wsTask?.cancel(with: .normalClosure, reason: nil)
            self.wsTask = nil
            guard self.currentGeneration() == gen else { return }

            self.latestTranscript = ""
            self.pcmAccumulator.removeAll(keepingCapacity: true)
            self.onPartial = onPartial
            self.onEndOfTurn = onEndOfTurn
            self.onError = onError

            let urlStr = "wss://api.deepgram.com/v2/listen?model=flux-general-en&encoding=linear16&sample_rate=16000&eot_threshold=0.7&mip_opt_out=true"
            guard let url = URL(string: urlStr) else {
                self.setActive(false)
                return
            }
            var req = URLRequest(url: url)
            req.setValue("Token \(key)", forHTTPHeaderField: "Authorization")

            let task = self.session.webSocketTask(with: req)
            self.wsTask = task
            task.resume()
            self.receiveLoop(task: task, gen: gen)
        }
    }

    func appendAudioBuffer(_ buffer: AVAudioPCMBuffer) {
        guard isActive else { return }
        wsQueue.async { [weak self] in
            guard let self = self, self.isActive, let task = self.wsTask else { return }
            guard let pcm16 = self.convertTo16kPCM(buffer) else { return }
            self.pcmAccumulator.append(pcm16)
            while self.pcmAccumulator.count >= self.chunkBytes {
                let frame = self.pcmAccumulator.prefix(self.chunkBytes)
                self.pcmAccumulator.removeFirst(self.chunkBytes)
                task.send(.data(Data(frame))) { _ in }
            }
        }
    }

    func stop() {
        // Synchronously invalidate generation & active flag BEFORE wsQueue async so zero callbacks leak!
        stateLock.lock()
        _generation += 1
        _active = false
        stateLock.unlock()

        wsQueue.async { [weak self] in
            guard let self = self else { return }
            self.pcmAccumulator.removeAll(keepingCapacity: true)
            self.wsTask?.cancel(with: .normalClosure, reason: nil)
            self.wsTask = nil
            self.onPartial = nil
            self.onEndOfTurn = nil
            self.onError = nil
        }
    }

    private func convertTo16kPCM(_ buffer: AVAudioPCMBuffer) -> Data? {
        let srcFmt = buffer.format
        if converter == nil || converterSrcFormat != srcFmt {
            converter = AVAudioConverter(from: srcFmt, to: targetFormat)
            converterSrcFormat = srcFmt
        }
        guard let conv = converter else { return nil }
        let ratio = targetFormat.sampleRate / max(1.0, srcFmt.sampleRate)
        let outCap = AVAudioFrameCount(ceil(Double(buffer.frameLength) * ratio)) + 16
        guard let outBuf = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCap) else { return nil }

        var err: NSError?
        var provided = false
        conv.convert(to: outBuf, error: &err) { _, outStatus in
            if provided {
                outStatus.pointee = .noDataNow
                return nil
            }
            provided = true
            outStatus.pointee = .haveData
            return buffer
        }
        guard err == nil, outBuf.frameLength > 0, let ptr = outBuf.int16ChannelData?[0] else {
            return nil
        }
        return Data(bytes: ptr, count: Int(outBuf.frameLength) * 2)
    }

    private func receiveLoop(task: URLSessionWebSocketTask, gen: Int) {
        task.receive { [weak self] result in
            guard let self = self else { return }
            self.wsQueue.async {
                guard gen == self.currentGeneration(), self.isActive else { return }
                switch result {
                case .failure(let err):
                    let cb = self.onError
                    self.setActive(false)
                    self.wsTask = nil
                    DispatchQueue.main.async {
                        guard gen == self.currentGeneration() else { return }
                        cb?(err.localizedDescription)
                    }
                case .success(let msg):
                    if case .string(let text) = msg,
                       let data = text.data(using: .utf8),
                       let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                        let typ = (obj["type"] as? String) ?? ""
                        if typ == "Error" {
                            let desc = (obj["description"] as? String) ?? "Deepgram Flux error"
                            let cb = self.onError
                            self.setActive(false)
                            self.wsTask?.cancel(with: .normalClosure, reason: nil)
                            self.wsTask = nil
                            DispatchQueue.main.async {
                                guard gen == self.currentGeneration() else { return }
                                cb?(desc)
                            }
                            return
                        }
                        if typ == "TurnInfo" {
                            let ev = (obj["event"] as? String) ?? ""
                            let transcript = ((obj["transcript"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                            if !transcript.isEmpty {
                                self.latestTranscript = transcript
                            }
                            if ev == "Update" || ev == "EagerEndOfTurn" {
                                if !transcript.isEmpty {
                                    let cb = self.onPartial
                                    DispatchQueue.main.async {
                                        guard gen == self.currentGeneration() else { return }
                                        cb?(transcript)
                                    }
                                }
                            } else if ev == "EndOfTurn" {
                                let finalTxt = transcript.isEmpty ? self.latestTranscript : transcript
                                if !finalTxt.isEmpty {
                                    let cb = self.onEndOfTurn
                                    self.setActive(false)
                                    self.wsTask?.cancel(with: .normalClosure, reason: nil)
                                    self.wsTask = nil
                                    DispatchQueue.main.async {
                                        guard gen == self.currentGeneration() else { return }
                                        cb?(finalTxt)
                                    }
                                    return
                                }
                            }
                        }
                    }
                    self.receiveLoop(task: task, gen: gen)
                }
            }
        }
    }
}
