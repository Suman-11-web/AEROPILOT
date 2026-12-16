import Foundation

/// Connection target for the AeroPilot Brain (AWS EC2 Cloud over HTTPS/WSS or Localhost).
enum BrainBackendMode: String {
    case cloudEC2 = "ec2"
    case local = "local"
}

/// Manages authenticated HTTPS + WSS communication with the AeroPilot Brain (AWS EC2 or Local),
/// including per-device Bearer credentials, WebSocket heartbeat, and automatic reconnection.
@MainActor
final class CloudBrainClient {
    private(set) var isConnected: Bool = false
    private(set) var statusText: String = "Checking Brain..."
    private(set) var lastLatencyMs: Int?

    var backendMode: BrainBackendMode = .local
    var cloudBaseURL: String = ""
    var localPort: Int = 8765
    var deviceID: String = Host.current().localizedName ?? "mac-device"
    var deviceToken: String = ""

    var onConnectionChanged: ((Bool, String) -> Void)?
    var onWebSocketMessage: (([String: Any]) -> Void)?

    private var webSocketTask: URLSessionWebSocketTask?
    private var heartbeatTimer: Timer?
    private var reconnectDelay: TimeInterval = 2.0

    func resolvedHTTPBaseURL() -> String {
        if backendMode == .cloudEC2 {
            let trimmed = cloudBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let clean = trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
                if clean.contains("://") { return clean }
                return "https://" + clean
            }
        }
        var comps = URLComponents()
        comps.scheme = "http"
        comps.host = "127.0.0.1"
        comps.port = localPort
        return comps.string ?? ""
    }

    func resolvedWebSocketURL() -> URL? {
        let base = resolvedHTTPBaseURL()
        guard var comps = URLComponents(string: base) else { return nil }
        comps.scheme = (comps.scheme == "https") ? "wss" : "ws"
        comps.path = "/ws"
        if !deviceToken.isEmpty {
            comps.queryItems = [
                URLQueryItem(name: "token", value: deviceToken),
                URLQueryItem(name: "device_id", value: deviceID)
            ]
        }
        return comps.url
    }

    func authorizedRequest(path: String, method: String = "GET", jsonBody: [String: Any]? = nil) -> URLRequest? {
        guard let url = URL(string: resolvedHTTPBaseURL() + path) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 30
        if !deviceToken.isEmpty {
            req.setValue("Bearer \(deviceToken)", forHTTPHeaderField: "Authorization")
        }
        req.setValue(deviceID, forHTTPHeaderField: "X-AeroPilot-Device-ID")
        if let jsonBody {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: jsonBody)
        }
        return req
    }

    func checkHealth() async -> Bool {
        let path = "/health"
        guard let req = authorizedRequest(path: path, method: "GET") else {
            updateConnection(false, "Invalid backend URL")
            return false
        }
        let start = Date()
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            if (200...299).contains(code) {
                lastLatencyMs = ms
                let label = backendMode == .cloudEC2 ? "EC2 Cloud (\(ms)ms)" : "Local Brain (\(ms)ms)"
                updateConnection(true, label)
                return true
            }
            updateConnection(false, "HTTP \(code)")
            return false
        } catch {
            updateConnection(false, "Offline")
            return false
        }
    }

    func connectWebSocket() {
        disconnectWebSocket()
        guard backendMode == .cloudEC2, let url = resolvedWebSocketURL() else {
            Task { _ = await checkHealth() }
            return
        }
        let task = URLSession.shared.webSocketTask(with: url)
        webSocketTask = task
        task.resume()
        reconnectDelay = 2.0
        updateConnection(true, "WSS Connected (EC2)")
        startHeartbeat()
        receiveLoop()
    }

    func disconnectWebSocket() {
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        webSocketTask = nil
    }

    private func startHeartbeat() {
        heartbeatTimer?.invalidate()
        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 15.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let ws = self.webSocketTask else { return }
                ws.send(.string("{\"type\":\"ping\"}")) { [weak self] err in
                    if err != nil {
                        Task { @MainActor [weak self] in
                            self?.scheduleReconnect()
                        }
                    }
                }
            }
        }
    }

    private func receiveLoop() {
        webSocketTask?.receive { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch result {
                case .success(let message):
                    if case .string(let text) = message,
                       let data = text.data(using: .utf8),
                       let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                        self.onWebSocketMessage?(json)
                    }
                    self.receiveLoop()
                case .failure:
                    self.scheduleReconnect()
                }
            }
        }
    }

    private func scheduleReconnect() {
        disconnectWebSocket()
        updateConnection(false, "Reconnecting to EC2...")
        let delay = reconnectDelay
        reconnectDelay = min(30.0, reconnectDelay * 2.0)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.backendMode == .cloudEC2 else { return }
            self.connectWebSocket()
        }
    }

    private func updateConnection(_ connected: Bool, _ text: String) {
        isConnected = connected
        statusText = text
        onConnectionChanged?(connected, text)
    }
}
