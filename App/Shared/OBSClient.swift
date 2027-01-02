import Foundation
import StreamingCore

/// obs-websocket v5 client. OBS 28 and later speak this on 127.0.0.1:4455.
/// Reconnects back off from 1 second to 15 so a quit OBS does not spin.
@MainActor
final class OBSSyncClient: NSObject, URLSessionWebSocketDelegate {
    var onStatus: ((OBSConnectionStatus) -> Void)?
    var onCommand: ((OBSLinkCommand) -> Void)?
    var onLog: ((String) -> Void)?

    private var settings = OBSSyncSettings.default
    private var password = ""
    private var link = OBSLinkController()
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var wantRunning = false
    private var identified = false
    private var sentAuthentication = false
    private var failures = 0
    private var loggedAuthFailure = false
    private var loggedDisconnect = false
    private var socketGeneration = 0
    private var generationByTask: [ObjectIdentifier: Int] = [:]
    private var retryTask: Task<Void, Never>?
    private var status: OBSConnectionStatus = .disabled
    /// nil until Butter's Connect/Disconnect asks OBS to move, while the socket is still down.
    private var pendingControl: Bool?
    private var nextRequestNumber = 0
    private var pendingRequests: [String: PendingRequest] = [:]

    private struct PendingRequest {
        var continuation: CheckedContinuation<OBSResponse, Error>
        var timeout: Task<Void, Never>
    }

    var isConnected: Bool { identified && task != nil }

    var followedOutputIsActive: Bool { link.followedIsActive }

    func apply(settings: OBSSyncSettings, password: String) {
        let endpointChanged = settings.host != self.settings.host
            || settings.port != self.settings.port
            || settings.enabled != self.settings.enabled
            || password != self.password
        self.settings = settings
        self.password = password
        if let command = link.setFollow(settings.follow) {
            onCommand?(command)
        }
        guard settings.enabled else {
            if status != .disabled || task != nil || wantRunning {
                stop()
            }
            return
        }
        if endpointChanged || task == nil {
            failures = 0
            loggedAuthFailure = false
            loggedDisconnect = false
            openSocket()
        }
    }

    func noteSilenceDisconnect() {
        link.noteSilenceDisconnect()
    }

    func noteUserDisconnect() {
        link.noteUserDisconnect()
    }

    func noteUserConnect() {
        link.noteUserConnect()
    }

    func startOutput() {
        pendingControl = true
        guard settings.enabled, identified else { return }
        send(OBSMessages.controlRequest(follow: settings.follow, start: true))
    }

    func stopOutput() {
        pendingControl = false
        guard settings.enabled, identified else { return }
        send(OBSMessages.controlRequest(follow: settings.follow, start: false))
    }

    func stop() {
        wantRunning = false
        pendingControl = nil
        cancelRetry()
        invalidateSocket()
        sentAuthentication = false
        setStatus(.disabled)
    }

    private func openSocket() {
        cancelRetry()
        invalidateSocket()
        guard let url = OBSEndpoint.webSocketURL(host: settings.host, port: settings.port) else {
            wantRunning = false
            setStatus(.disconnected)
            onLog?("OBS address \(settings.host):\(settings.port) is not a websocket URL.")
            return
        }
        wantRunning = true
        identified = false
        sentAuthentication = false
        setStatus(.connecting)
        let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
        let task = session.webSocketTask(with: url)
        self.session = session
        self.task = task
        generationByTask[ObjectIdentifier(task)] = socketGeneration
        task.resume()
        receive(generation: socketGeneration)
    }

    /// Sends one obs-websocket request and waits for the response with the same request ID.
    func request(_ type: String, data: [String: Any] = [:], timeout: TimeInterval = 5) async throws -> OBSResponse {
        guard isConnected else { throw OBSRequestError.notConnected }
        nextRequestNumber += 1
        let id = "butter-\(nextRequestNumber)"
        let text = OBSMessages.request(type: type, id: id, data: data)
        let response: OBSResponse = try await withCheckedThrowingContinuation { continuation in
            let timeoutNanos = UInt64(max(0.1, timeout) * 1_000_000_000)
            let timeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: timeoutNanos)
                guard !Task.isCancelled, let self, let pending = self.pendingRequests.removeValue(forKey: id) else { return }
                pending.continuation.resume(throwing: OBSRequestError.timedOut(type))
            }
            pendingRequests[id] = PendingRequest(continuation: continuation, timeout: timeoutTask)
            send(text)
        }
        guard response.result else {
            throw OBSRequestError.failed(type: type, code: response.code, comment: response.comment)
        }
        return response
    }

    private func finishPending(_ response: OBSResponse) -> Bool {
        guard let pending = pendingRequests.removeValue(forKey: response.requestId) else { return false }
        pending.timeout.cancel()
        pending.continuation.resume(returning: response)
        return true
    }

    private func failAllPending(_ error: OBSRequestError) {
        let pending = pendingRequests
        pendingRequests = [:]
        for (_, item) in pending {
            item.timeout.cancel()
            item.continuation.resume(throwing: error)
        }
    }

    private func invalidateSocket() {
        failAllPending(.disconnected)
        socketGeneration &+= 1
        let old = task
        task = nil
        if let old {
            generationByTask[ObjectIdentifier(old)] = nil
            old.cancel(with: .goingAway, reason: nil)
        }
        session?.invalidateAndCancel()
        session = nil
        identified = false
    }

    private func receive(generation: Int) {
        task?.receive { [weak self] result in
            let text: String?
            let failed: Bool
            switch result {
            case .success(let message):
                failed = false
                switch message {
                case .string(let value):
                    text = value
                case .data(let data):
                    text = String(data: data, encoding: .utf8)
                @unknown default:
                    text = nil
                }
            case .failure:
                failed = true
                text = nil
            }
            Task { @MainActor [weak self] in
                guard let self, generation == self.socketGeneration else { return }
                if failed {
                    self.handleClose(generation: generation)
                    return
                }
                if let text, let inbound = OBSParser.parse(text: text) {
                    self.handle(inbound)
                }
                if generation == self.socketGeneration {
                    self.receive(generation: generation)
                }
            }
        }
    }

    private func handle(_ message: OBSInbound) {
        switch message {
        case .hello(let hello):
            let authentication: String?
            if let challenge = hello.authentication {
                sentAuthentication = true
                authentication = OBSAuthentication.string(password: password, salt: challenge.salt, challenge: challenge.challenge)
            } else {
                sentAuthentication = false
                authentication = nil
            }
            send(OBSMessages.identify(authentication: authentication, rpcVersion: hello.rpcVersion))
        case .identified:
            identified = true
            failures = 0
            loggedAuthFailure = false
            loggedDisconnect = false
            setStatus(.connected)
            send(OBSMessages.request(type: "GetStreamStatus", id: "stream-status"))
            send(OBSMessages.request(type: "GetRecordStatus", id: "record-status"))
            if let pendingControl {
                send(OBSMessages.controlRequest(follow: settings.follow, start: pendingControl))
                self.pendingControl = nil
            }
        case .event(let event):
            guard event.output == .stream || event.output == .record else { return }
            let active = OBSOutputState.resolvedActive(state: event.outputState, reported: event.outputActive)
            emit(link.observe(OBSOutputObservation(output: event.output, active: active, state: event.outputState, origin: .event)))
        case .response(let response):
            if finishPending(response) { return }
            guard response.result else { return }
            let output = OBSOutputKind(requestType: response.requestType)
            guard output == .stream || output == .record, let reported = response.outputActive else { return }
            emit(link.observe(OBSOutputObservation(output: output, active: reported, state: nil, origin: .snapshot)))
        case .other:
            break
        }
    }

    private func emit(_ command: OBSLinkCommand?) {
        if let command {
            onCommand?(command)
        }
    }

    private func handleClose(generation: Int) {
        guard generation == socketGeneration, wantRunning else { return }
        let authProblem = sentAuthentication && !identified
        invalidateSocket()
        guard wantRunning else { return }
        if authProblem {
            setStatus(.authFailed)
            if !loggedAuthFailure {
                loggedAuthFailure = true
                onLog?("OBS authentication failed. Check the password under Tools → WebSocket Server Settings. Butter will retry every 15 seconds.")
            }
            schedule(OBSReconnectSchedule.authFailureDelay)
        } else {
            failures += 1
            setStatus(.disconnected)
            if !loggedDisconnect {
                loggedDisconnect = true
                onLog?("OBS websocket closed. Butter will retry, backing off from 1 second up to 15.")
            }
            schedule(OBSReconnectSchedule.delay(afterFailures: failures))
        }
    }

    private func schedule(_ delay: TimeInterval) {
        cancelRetry()
        let delayNanos = UInt64(max(0.1, delay) * 1_000_000_000)
        retryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delayNanos)
            guard !Task.isCancelled, let self, self.wantRunning else { return }
            self.openSocket()
        }
    }

    private func cancelRetry() {
        retryTask?.cancel()
        retryTask = nil
    }

    private func send(_ text: String) {
        task?.send(.string(text)) { _ in }
    }

    private func setStatus(_ status: OBSConnectionStatus) {
        guard status != self.status else { return }
        self.status = status
        onStatus?(status)
    }

    nonisolated func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        let id = ObjectIdentifier(webSocketTask)
        Task { @MainActor [weak self] in
            guard let self, let generation = self.generationByTask[id] else { return }
            self.generationByTask[id] = nil
            self.handleClose(generation: generation)
        }
    }
}

enum OBSRequestError: Error, LocalizedError, Equatable {
    case notConnected
    case disconnected
    case timedOut(String)
    case failed(type: String, code: Int, comment: String?)

    var errorDescription: String? {
        switch self {
        case .notConnected:
            return "OBS is not connected."
        case .disconnected:
            return "The OBS connection closed before OBS answered."
        case .timedOut(let type):
            return "OBS did not answer \(type) in time."
        case .failed(let type, let code, let comment):
            if let comment, !comment.isEmpty {
                return "OBS refused \(type): \(comment) (code \(code))."
            }
            return "OBS refused \(type) (code \(code))."
        }
    }
}
