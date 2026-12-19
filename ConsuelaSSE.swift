import Foundation

// MARK: - Persistent SSE Event Listener (connects to http://127.0.0.1:5077/events for MCP / agent pushes)
final class ConsuelaSSEClient: NSObject, URLSessionDataDelegate {
    private let url: URL
    private let onEvent: ([String: Any]) -> Void
    var onConnected: (() -> Void)?
    private var session: URLSession!
    private var task: URLSessionDataTask?
    private var buffer = Data()
    private var stopped = false
    private var didNotifyConnected = false

    init(urlString: String, onConnected: (() -> Void)? = nil, onEvent: @escaping ([String: Any]) -> Void) {
        self.url = URL(string: urlString)!
        self.onConnected = onConnected
        self.onEvent = onEvent
        super.init()
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = TimeInterval(Int.max)
        cfg.timeoutIntervalForResource = TimeInterval(Int.max)
        self.session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }

    func start() {
        stopped = false
        connect()
    }

    func stop() {
        stopped = true
        task?.cancel()
        task = nil
    }

    private func connect() {
        guard !stopped else { return }
        buffer.removeAll(keepingCapacity: true)
        didNotifyConnected = false
        var req = URLRequest(url: url)
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let t = session.dataTask(with: req)
        self.task = t
        t.resume()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        buffer.append(data)
        while let nlRange = buffer.range(of: Data([0x0A])) { // '\n'
            let lineData = buffer.subdata(in: buffer.startIndex..<nlRange.lowerBound)
            buffer.removeSubrange(buffer.startIndex...nlRange.lowerBound)
            guard let line = String(data: lineData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) else {
                continue
            }
            if line == ": connected" || (!didNotifyConnected && !line.isEmpty) {
                if !didNotifyConnected {
                    didNotifyConnected = true
                    DispatchQueue.main.async { [weak self] in
                        self?.onConnected?()
                    }
                }
            }
            if line.hasPrefix("data:") {
                let jsonStr = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                if let jdata = jsonStr.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: jdata) as? [String: Any] {
                    DispatchQueue.main.async { [weak self] in
                        self?.onEvent(obj)
                    }
                }
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !stopped else { return }
        DispatchQueue.global().asyncAfter(deadline: .now() + 2.0) { [weak self] in
            self?.connect()
        }
    }
}
