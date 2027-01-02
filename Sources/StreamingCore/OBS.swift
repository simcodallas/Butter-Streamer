import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// What Butter follows in OBS. Streaming is the usual "Start Streaming" button.
public enum OBSFollowTarget: String, Codable, Sendable, CaseIterable {
    case streaming
    case recording
    case either
}

/// obs-websocket v5 connection settings. The password is not stored here;
/// the app keeps it in the Keychain under `passwordAccount`.
public struct OBSSyncSettings: Equatable, Sendable, Codable {
    public var enabled: Bool
    public var host: String
    public var port: Int
    public var follow: OBSFollowTarget
    /// When on, Butter's Connect / Disconnect also starts and stops the OBS output.
    public var controlOBS: Bool

    public init(
        enabled: Bool = false,
        host: String = "127.0.0.1",
        port: Int = 4455,
        follow: OBSFollowTarget = .streaming,
        controlOBS: Bool = false
    ) {
        self.enabled = enabled
        self.host = host
        self.port = port
        self.follow = follow
        self.controlOBS = controlOBS
    }

    /// Follow OBS off. Used for saved files that have no OBS block (written before 0.2.0).
    public static let `default` = OBSSyncSettings()

    /// Fresh installs follow OBS Streaming, so the stream starts and stops with OBS.
    public static let freshInstall = OBSSyncSettings(enabled: true, follow: .streaming)
    /// Keychain account for the obs-websocket password.
    public static let passwordAccount = "obs.websocket"

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        host = try container.decodeIfPresent(String.self, forKey: .host) ?? "127.0.0.1"
        port = try container.decodeIfPresent(Int.self, forKey: .port) ?? 4455
        follow = try container.decodeIfPresent(OBSFollowTarget.self, forKey: .follow) ?? .streaming
        controlOBS = try container.decodeIfPresent(Bool.self, forKey: .controlOBS) ?? false
    }
}

public enum OBSConnectionStatus: Equatable, Sendable {
    case disabled
    case connecting
    case connected
    case disconnected
    case authFailed
}

/// Delay before the next obs-websocket attempt. Grows 1, 2, 4, 8, then 15 seconds
/// so a closed OBS does not spin the socket.
public enum OBSReconnectSchedule {
    public static func delay(afterFailures: Int) -> TimeInterval {
        let step = max(1, afterFailures)
        let seconds = pow(2.0, Double(step - 1))
        return min(15, max(1, seconds))
    }

    /// A rejected password should not retry as fast as a closed port.
    public static let authFailureDelay: TimeInterval = 15
}

public enum OBSEndpoint {
    public static func webSocketURL(host: String, port: Int) -> URL? {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, port > 0, port <= 65535 else { return nil }
        if trimmed.contains("://") {
            return URL(string: trimmed)
        }
        return URL(string: "ws://\(trimmed):\(port)")
    }
}

/// obs-websocket v5 authentication.
/// `Base64(SHA256(Base64(SHA256(password + salt)) + challenge))`.
public enum OBSAuthentication {
    public static func string(password: String, salt: String, challenge: String) -> String {
        let secret = SHA256.digest(Data((password + salt).utf8)).base64EncodedString()
        return SHA256.digest(Data((secret + challenge).utf8)).base64EncodedString()
    }
}

/// Outputs subscription bit (1 << 6). Stream and record events live here.
public enum OBSEventSubscription {
    public static let outputs = 1 << 6
}

public struct OBSAuthenticationChallenge: Equatable, Sendable {
    public var challenge: String
    public var salt: String

    public init(challenge: String, salt: String) {
        self.challenge = challenge
        self.salt = salt
    }
}

public struct OBSHello: Equatable, Sendable {
    public var rpcVersion: Int
    public var obsWebSocketVersion: String
    public var authentication: OBSAuthenticationChallenge?

    public init(rpcVersion: Int, obsWebSocketVersion: String, authentication: OBSAuthenticationChallenge?) {
        self.rpcVersion = rpcVersion
        self.obsWebSocketVersion = obsWebSocketVersion
        self.authentication = authentication
    }
}

public enum OBSOutputKind: Equatable, Sendable {
    case stream
    case record
    case other

    public init(eventType: String) {
        switch eventType {
        case "StreamStateChanged": self = .stream
        case "RecordStateChanged": self = .record
        default: self = .other
        }
    }

    public init(requestType: String) {
        switch requestType {
        case "GetStreamStatus", "StartStream", "StopStream", "ToggleStream":
            self = .stream
        case "GetRecordStatus", "StartRecord", "StopRecord", "ToggleRecord", "PauseRecord", "ResumeRecord":
            self = .record
        default:
            self = .other
        }
    }
}

public struct OBSEvent: Equatable, Sendable {
    public var type: String
    public var output: OBSOutputKind
    public var outputActive: Bool?
    public var outputState: String?

    public init(type: String, output: OBSOutputKind, outputActive: Bool?, outputState: String?) {
        self.type = type
        self.output = output
        self.outputActive = outputActive
        self.outputState = outputState
    }
}

public struct OBSResponse: Equatable, Sendable {
    public var requestType: String
    public var requestId: String
    public var result: Bool
    public var code: Int
    public var comment: String?
    public var outputActive: Bool?
    /// `responseData` re-encoded as JSON, for requests whose reply carries more than a status.
    public var responseData: Data?

    public init(requestType: String, requestId: String, result: Bool, code: Int, comment: String?, outputActive: Bool?, responseData: Data? = nil) {
        self.requestType = requestType
        self.requestId = requestId
        self.result = result
        self.code = code
        self.comment = comment
        self.outputActive = outputActive
        self.responseData = responseData
    }

    /// `responseData` as a dictionary, or empty when there is none.
    public var responseObject: [String: Any] {
        guard let responseData,
              let object = try? JSONSerialization.jsonObject(with: responseData) as? [String: Any] else { return [:] }
        return object
    }
}

public enum OBSInbound: Equatable, Sendable {
    case hello(OBSHello)
    case identified(rpcVersion: Int)
    case event(OBSEvent)
    case response(OBSResponse)
    case other(op: Int)
}

public enum OBSParser {
    public static func parse(text: String) -> OBSInbound? {
        guard let data = text.data(using: .utf8) else { return nil }
        return parse(data: data)
    }

    public static func parse(data: Data) -> OBSInbound? {
        guard let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        guard let op = intValue(raw["op"]) else { return nil }
        let payload = raw["d"] as? [String: Any] ?? [:]
        switch op {
        case 0:
            let version = payload["obsWebSocketVersion"] as? String ?? ""
            let rpc = intValue(payload["rpcVersion"]) ?? 1
            var authentication: OBSAuthenticationChallenge?
            if let block = payload["authentication"] as? [String: Any],
               let challenge = block["challenge"] as? String,
               let salt = block["salt"] as? String {
                authentication = OBSAuthenticationChallenge(challenge: challenge, salt: salt)
            }
            return .hello(OBSHello(rpcVersion: rpc, obsWebSocketVersion: version, authentication: authentication))
        case 2:
            return .identified(rpcVersion: intValue(payload["negotiatedRpcVersion"]) ?? 1)
        case 5:
            let type = payload["eventType"] as? String ?? ""
            let eventData = payload["eventData"] as? [String: Any] ?? [:]
            return .event(OBSEvent(
                type: type,
                output: OBSOutputKind(eventType: type),
                outputActive: boolValue(eventData["outputActive"]),
                outputState: eventData["outputState"] as? String
            ))
        case 7:
            let status = payload["requestStatus"] as? [String: Any] ?? [:]
            let response = payload["responseData"] as? [String: Any] ?? [:]
            return .response(OBSResponse(
                requestType: payload["requestType"] as? String ?? "",
                requestId: payload["requestId"] as? String ?? "",
                result: boolValue(status["result"]) ?? false,
                code: intValue(status["code"]) ?? 0,
                comment: status["comment"] as? String,
                outputActive: boolValue(response["outputActive"]),
                responseData: response.isEmpty ? nil : (try? JSONSerialization.data(withJSONObject: response))
            ))
        default:
            return .other(op: op)
        }
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let value = value as? Int { return value }
        if let number = value as? NSNumber { return number.intValue }
        return nil
    }

    private static func boolValue(_ value: Any?) -> Bool? {
        if let value = value as? Bool { return value }
        if let number = value as? NSNumber { return number.boolValue }
        return nil
    }
}

public enum OBSMessages {
    public static func identify(authentication: String?, rpcVersion: Int = 1, subscriptions: Int = OBSEventSubscription.outputs) -> String {
        var payload: [String: Any] = [
            "rpcVersion": rpcVersion,
            "eventSubscriptions": subscriptions,
        ]
        if let authentication {
            payload["authentication"] = authentication
        }
        return json(["op": 1, "d": payload])
    }

    public static func request(type: String, id: String, data: [String: Any]? = nil) -> String {
        var d: [String: Any] = [
            "requestType": type,
            "requestId": id,
        ]
        if let data, !data.isEmpty {
            d["requestData"] = data
        }
        return json([
            "op": 6,
            "d": d,
        ])
    }

    public static func controlRequest(follow: OBSFollowTarget, start: Bool) -> String {
        let type: String
        switch follow {
        case .recording:
            type = start ? "StartRecord" : "StopRecord"
        case .streaming, .either:
            type = start ? "StartStream" : "StopStream"
        }
        return request(type: type, id: start ? "control-start" : "control-stop")
    }

    private static func json(_ object: [String: Any]) -> String {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }
}

public enum OBSOutputState {
    public static let started = "OBS_WEBSOCKET_OUTPUT_STARTED"
    public static let stopped = "OBS_WEBSOCKET_OUTPUT_STOPPED"
    public static let starting = "OBS_WEBSOCKET_OUTPUT_STARTING"
    public static let stopping = "OBS_WEBSOCKET_OUTPUT_STOPPING"
    public static let reconnecting = "OBS_WEBSOCKET_OUTPUT_RECONNECTING"
    public static let reconnected = "OBS_WEBSOCKET_OUTPUT_RECONNECTED"
    public static let paused = "OBS_WEBSOCKET_OUTPUT_PAUSED"
    public static let resumed = "OBS_WEBSOCKET_OUTPUT_RESUMED"

    /// A user-facing start. Reconnect and "already live" snapshots are not starts,
    /// so a silence disconnect is not undone by OBS staying on the air.
    public static func isStartEdge(state: String?, active: Bool, isEvent: Bool) -> Bool {
        guard isEvent else { return false }
        if state == started || state == resumed { return true }
        if state == nil && active { return true }
        return false
    }

    public static func resolvedActive(state: String?, reported: Bool?) -> Bool {
        switch state {
        case started, resumed, reconnected, reconnecting:
            return true
        case stopped, stopping, starting, paused:
            return false
        default:
            return reported ?? false
        }
    }
}

public struct OBSOutputObservation: Equatable, Sendable {
    public enum Origin: Equatable, Sendable {
        /// GetStreamStatus / GetRecordStatus. This is not a new start.
        case snapshot
        /// StreamStateChanged / RecordStateChanged.
        case event
    }

    public var output: OBSOutputKind
    public var active: Bool
    public var state: String?
    public var origin: Origin

    public init(output: OBSOutputKind, active: Bool, state: String?, origin: Origin) {
        self.output = output
        self.active = active
        self.state = state
        self.origin = origin
    }
}

public enum OBSLinkCommand: Equatable, Sendable {
    case connect
    case disconnect
}

/// Decides when OBS should put Butter on or off the air.
///
/// A silence disconnect (and a manual Disconnect) while the followed output is
/// still active sets `waitingForNextStart`. Snapshots that say "OBS is live"
/// do not clear it. The next start event does. That is what stops Butter from
/// immediately reconnecting after silence while OBS is still streaming.
public struct OBSLinkController: Equatable, Sendable {
    public var follow: OBSFollowTarget
    public private(set) var streamActive: Bool
    public private(set) var recordActive: Bool
    public private(set) var waitingForNextStart: Bool
    public private(set) var butterShouldBeLive: Bool

    public init(follow: OBSFollowTarget = .streaming) {
        self.follow = follow
        self.streamActive = false
        self.recordActive = false
        self.waitingForNextStart = false
        self.butterShouldBeLive = false
    }

    public var followedIsActive: Bool {
        switch follow {
        case .streaming: return streamActive
        case .recording: return recordActive
        case .either: return streamActive || recordActive
        }
    }

    public mutating func noteSilenceDisconnect() {
        waitingForNextStart = true
        butterShouldBeLive = false
    }

    /// Manual Disconnect should not be undone by "OBS is still live".
    public mutating func noteUserDisconnect() {
        waitingForNextStart = true
        butterShouldBeLive = false
    }

    public mutating func noteUserConnect() {
        waitingForNextStart = false
        butterShouldBeLive = true
    }

    public mutating func setFollow(_ follow: OBSFollowTarget) -> OBSLinkCommand? {
        guard follow != self.follow else { return nil }
        self.follow = follow
        return reconcile()
    }

    public mutating func observe(_ observation: OBSOutputObservation) -> OBSLinkCommand? {
        guard observation.output == .stream || observation.output == .record else { return nil }
        let active = OBSOutputState.resolvedActive(state: observation.state, reported: observation.active)
        let start = OBSOutputState.isStartEdge(
            state: observation.state,
            active: active,
            isEvent: observation.origin == .event
        )
        if start && follows(observation.output) {
            waitingForNextStart = false
        }
        switch observation.output {
        case .stream: streamActive = active
        case .record: recordActive = active
        case .other: break
        }
        return reconcile()
    }

    private func follows(_ output: OBSOutputKind) -> Bool {
        switch follow {
        case .streaming: return output == .stream
        case .recording: return output == .record
        case .either: return output == .stream || output == .record
        }
    }

    private mutating func reconcile() -> OBSLinkCommand? {
        if followedIsActive {
            if waitingForNextStart { return nil }
            if !butterShouldBeLive {
                butterShouldBeLive = true
                return .connect
            }
            return nil
        }
        if butterShouldBeLive {
            butterShouldBeLive = false
            return .disconnect
        }
        return nil
    }
}

/// OBS audio monitoring values (`monitorType`).
public enum OBSMonitorType {
    public static let none = "OBS_MONITORING_TYPE_NONE"
    public static let monitorOnly = "OBS_MONITORING_TYPE_MONITOR_ONLY"
    public static let monitorAndOutput = "OBS_MONITORING_TYPE_MONITOR_AND_OUTPUT"
}

/// One OBS input from `GetInputList`.
public struct OBSInputInfo: Equatable, Sendable {
    public var name: String
    public var kind: String
    public var unversionedKind: String

    public init(name: String, kind: String, unversionedKind: String? = nil) {
        self.name = name
        self.kind = kind
        self.unversionedKind = unversionedKind ?? kind
    }
}

/// Picks which OBS inputs "Use OBS audio" should monitor.
public enum OBSAudioInputs {
    /// Input kinds that never carry audio. Everything else is checked with
    /// `GetInputAudioMonitorType`, which fails for inputs without audio.
    static let silentKinds: Set<String> = [
        "image_source", "slideshow", "color_source", "color_source_v2", "color_source_v3",
        "text_gdiplus", "text_gdiplus_v2", "text_gdiplus_v3", "text_ft2_source", "text_ft2_source_v2",
        "monitor_capture", "window_capture", "game_capture", "display_capture",
        "browser_source", // checked anyway below; listed only for documentation
    ]

    public static func parseInputList(_ response: [String: Any]) -> [OBSInputInfo] {
        guard let inputs = response["inputs"] as? [[String: Any]] else { return [] }
        return inputs.compactMap { item in
            guard let name = item["inputName"] as? String, !name.isEmpty else { return nil }
            let kind = item["inputKind"] as? String ?? ""
            let unversioned = item["unversionedInputKind"] as? String ?? kind
            return OBSInputInfo(name: name, kind: kind, unversionedKind: unversioned)
        }
    }

    /// False only for kinds known to have no audio. Browser sources do carry audio.
    public static func mayHaveAudio(_ input: OBSInputInfo) -> Bool {
        var silent = silentKinds
        silent.remove("browser_source")
        return !silent.contains(input.unversionedKind) && !silent.contains(input.kind)
    }

    /// Kinds that capture the Mac's own output. Monitoring these while Butter captures
    /// OBS can loop the monitored sound back into OBS.
    public static func capturesDesktopAudio(_ input: OBSInputInfo) -> Bool {
        let kinds = [input.kind, input.unversionedKind]
        return kinds.contains { kind in
            kind == "coreaudio_output_capture" || kind.hasPrefix("screen_capture") || kind.hasPrefix("sck_")
        }
    }
}

extension OBSAudioInputs {
    /// Microphones, mixers, audio interfaces, and capture of desktop or application audio.
    public static func isAudioCapture(_ input: OBSInputInfo) -> Bool {
        let captures: Set<String> = [
            "coreaudio_input_capture", "coreaudio_output_capture", "coreaudio_sck",
            "audio_input_capture", "audio_output_capture",
            "wasapi_input_capture", "wasapi_output_capture", "wasapi_process_output_capture",
            "pulse_input_capture", "pulse_output_capture", "alsa_input_capture",
            "jack_output_capture", "sck_audio_capture", "screen_capture",
            "pipewire-screen-capture-source", "pipewire-window-capture-source",
            "pipewire-desktop-capture-source", "asio_input_capture",
        ]
        return captures.contains(input.unversionedKind) || captures.contains(input.kind)
    }
}
