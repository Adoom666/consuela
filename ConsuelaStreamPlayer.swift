import Foundation
import AVFoundation

// MARK: - Live HTTP Chunked PCM Audio Streamer (24kHz s16le mono -> AVAudioPlayerNode)
final class ConsuelaStreamPlayer: NSObject, URLSessionDataDelegate {
    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let pcmFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24000, channels: 1, interleaved: false)!
    private var engineReady = false

    private var session: URLSession!
    private var task: URLSessionDataTask?
    private var carryByte: UInt8? = nil
    private var streamEnded = false
    private var scheduledCount = 0
    private var completedCount = 0
    private var finishedCalled = false
    private var generation = 0
    private let lock = NSLock()

    // Live audio metering updated directly from the mixer tap for 30fps syllable lip-sync
    private var _avgDb: Float = -60.0
    private var _peakDb: Float = -60.0

    var currentAvgDb: Float {
        lock.lock(); defer { lock.unlock() }
        return _avgDb
    }
    var currentPeakDb: Float {
        lock.lock(); defer { lock.unlock() }
        return _peakDb
    }
    var isActive: Bool {
        lock.lock(); defer { lock.unlock() }
        return !finishedCalled && (task != nil || scheduledCount > completedCount)
    }

    private var onComplete: (() -> Void)?

    override init() {
        super.init()
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 30
        self.session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }

    private func ensureEngine() -> Bool {
        if engineReady && engine.isRunning { return true }
        if !engineReady {
            engine.attach(playerNode)
            engine.connect(playerNode, to: engine.mainMixerNode, format: pcmFormat)
            let tapFmt = engine.mainMixerNode.outputFormat(forBus: 0)
            engine.mainMixerNode.installTap(onBus: 0, bufferSize: 512, format: tapFmt) { [weak self] buf, _ in
                guard let self = self, let data = buf.floatChannelData?[0] else { return }
                let n = Int(buf.frameLength)
                guard n > 0 else { return }
                var sumSq: Float = 0
                var peak: Float = 0
                for i in 0..<n {
                    let v = abs(data[i])
                    if v > peak { peak = v }
                    sumSq += v * v
                }
                let rms = sqrt(sumSq / Float(n))
                let avgDb = rms > 1e-6 ? 20.0 * log10(rms) : -60.0
                let pkDb = peak > 1e-6 ? 20.0 * log10(peak) : -60.0
                self.lock.lock()
                self._avgDb = avgDb
                self._peakDb = pkDb
                self.lock.unlock()
            }
            engineReady = true
        }
        do {
            engine.prepare()
            try engine.start()
            return true
        } catch {
            NSLog("[ConsuelaStreamPlayer] engine start failed: \(error)")
            return false
        }
    }

    func play(urlString: String, onComplete: @escaping () -> Void) {
        stop()
        guard let url = URL(string: urlString), ensureEngine() else {
            DispatchQueue.main.async { onComplete() }
            return
        }
        lock.lock()
        generation += 1
        let gen = generation
        carryByte = nil
        streamEnded = false
        scheduledCount = 0
        completedCount = 0
        finishedCalled = false
        _avgDb = -60.0
        _peakDb = -60.0
        self.onComplete = onComplete
        lock.unlock()

        playerNode.play()
        let req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        let t = session.dataTask(with: req)
        lock.lock()
        if generation == gen { task = t }
        lock.unlock()
        t.resume()
    }

    func stop() {
        lock.lock()
        generation += 1
        let t = task
        task = nil
        carryByte = nil
        streamEnded = true
        finishedCalled = true
        onComplete = nil
        _avgDb = -60.0
        _peakDb = -60.0
        lock.unlock()

        t?.cancel()
        if engineReady {
            playerNode.stop()
        }
    }

    private func checkDoneLocked() {
        if !finishedCalled && streamEnded && completedCount >= scheduledCount {
            finishedCalled = true
            let cb = onComplete
            onComplete = nil
            task = nil
            DispatchQueue.main.async {
                cb?()
            }
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        let gen = generation
        guard dataTask === task else { lock.unlock(); return }
        var bytes = Data()
        if let c = carryByte {
            bytes.append(c)
            carryByte = nil
        }
        bytes.append(data)
        if bytes.count % 2 == 1 {
            carryByte = bytes.removeLast()
        }
        let sampleCount = bytes.count / 2
        if sampleCount == 0 {
            lock.unlock()
            return
        }
        scheduledCount += 1
        lock.unlock()

        guard let pcmBuf = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: AVAudioFrameCount(sampleCount)) else {
            lock.lock()
            completedCount += 1
            checkDoneLocked()
            lock.unlock()
            return
        }
        pcmBuf.frameLength = AVAudioFrameCount(sampleCount)
        if let dst = pcmBuf.floatChannelData?[0] {
            bytes.withUnsafeBytes { raw in
                let src = raw.bindMemory(to: Int16.self)
                let scale: Float = 1.0 / 32768.0
                for i in 0..<sampleCount {
                    dst[i] = Float(Int16(littleEndian: src[i])) * scale
                }
            }
        }

        playerNode.scheduleBuffer(pcmBuf, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            guard let self = self else { return }
            self.lock.lock()
            if self.generation == gen {
                self.completedCount += 1
                self.checkDoneLocked()
            }
            self.lock.unlock()
        }
        if !playerNode.isPlaying {
            playerNode.play()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        if task === self.task {
            streamEnded = true
            checkDoneLocked()
        }
        lock.unlock()
    }
}
