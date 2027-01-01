import Foundation

public struct PresetError: Error, LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// A saved configuration. Local presets never contain passwords; export can add them.
public struct ButterPreset: Codable, Equatable, Identifiable, Sendable {
    public static let formatName = "com.butterstreamer.preset"
    public static let metadataTokenAccount = "metadata.httpToken"
    public static let rocketRadioID = UUID(uuidString: "22222222-2222-4222-8222-222222222001")!

    public var format: String = ButterPreset.formatName
    public var formatVersion: Int = 1
    public var id: UUID
    public var name: String
    public var configuration: AppConfiguration
    public var passwords: [String: String] = [:]

    public var isBuiltIn: Bool { id == Self.rocketRadioID }

    public init(id: UUID = UUID(), name: String, configuration: AppConfiguration) {
        self.id = id
        self.name = name
        self.configuration = configuration
        self.configuration.metadata.httpToken = ""
    }

    public static func secretAccounts(for configuration: AppConfiguration) -> [String] {
        var accounts: [String] = []
        for server in configuration.servers {
            accounts.append(server.secretAccount)
            accounts.append(server.adminSecretAccount)
        }
        accounts.append(OBSSyncSettings.passwordAccount)
        accounts.append(metadataTokenAccount)
        return accounts
    }

    /// The bundled station setup. Silence settings and OBS connection details stay
    /// as the DJ has them, and passwords already in the Keychain are reused.
    public static func rocketRadio(current: AppConfiguration) -> ButterPreset {
        var config = current
        config.servers = RocketRadioStation.all.map { station in
            var profile = ServerProfile.azuraCast(station)
            if let existing = current.servers.first(where: { $0.id == profile.id })
                ?? current.servers.first(where: {
                    $0.host.lowercased() == station.host && $0.name.lowercased() == station.displayName.lowercased()
                }) {
                profile.id = existing.id
            }
            return profile
        }
        if let selected = current.selectedServerID, config.servers.contains(where: { $0.id == selected }) {
            config.selectedServerID = selected
        } else {
            config.selectedServerID = config.servers.first?.id
            config.streamInfo = AppConfiguration().streamInfo
        }
        #if os(iOS)
        config.audio.mode = .device
        #else
        config.audio.mode = .systemAudio
        #endif
        config.audio.applicationBundleID = nil
        config.audio.applicationName = nil
        config.obs.enabled = true
        config.obs.follow = .streaming
        return ButterPreset(id: rocketRadioID, name: "Rocket Radio", configuration: config)
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    public static func decode(_ data: Data) throws -> ButterPreset {
        guard data.count <= 5_000_000 else { throw PresetError("This preset file is too large.") }
        guard let preset = try? JSONDecoder().decode(ButterPreset.self, from: data),
              preset.format == formatName else {
            throw PresetError("This file is not a Butter Streamer preset.")
        }
        try preset.validate()
        return preset
    }

    public func validate() throws {
        guard formatVersion == 1, configuration.version <= AppConfiguration.currentVersion else {
            throw PresetError("This preset was made by a newer version of Butter Streamer.")
        }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PresetError("Enter a name for the preset.")
        }
        let ids = configuration.servers.map { $0.id }
        guard Set(ids).count == ids.count else {
            throw PresetError("This preset contains duplicate stations.")
        }
        guard configuration.servers.allSatisfy({ (1...65535).contains($0.port) }),
              (1...65535).contains(configuration.obs.port),
              (1024...65535).contains(configuration.metadata.httpPort) else {
            throw PresetError("This preset contains an invalid port.")
        }
        let allowed = Set(Self.secretAccounts(for: configuration))
        guard passwords.keys.allSatisfy({ allowed.contains($0) }) else {
            throw PresetError("This preset contains credentials for an unknown station.")
        }
    }
}

public struct PresetLibrary: Codable, Equatable, Sendable {
    public var presets: [ButterPreset] = []
    public init() {}

    private func cleanName(_ name: String, excluding: UUID? = nil) throws -> String {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw PresetError("Enter a name for the preset.") }
        guard clean.count <= 100 else { throw PresetError("Use a preset name of 100 characters or fewer.") }
        let taken = clean.caseInsensitiveCompare("Rocket Radio") == .orderedSame
            || presets.contains { $0.id != excluding && $0.name.caseInsensitiveCompare(clean) == .orderedSame }
        if taken { throw PresetError("A preset named '" + clean + "' already exists.") }
        return clean
    }

    @discardableResult
    public mutating func save(name: String, configuration: AppConfiguration) throws -> ButterPreset {
        let preset = ButterPreset(name: try cleanName(name), configuration: configuration)
        try preset.validate()
        presets.append(preset)
        return preset
    }

    public mutating func rename(id: UUID, to name: String) throws {
        guard let i = presets.firstIndex(where: { $0.id == id }) else {
            throw PresetError("The built-in Rocket Radio preset cannot be renamed.")
        }
        presets[i].name = try cleanName(name, excluding: id)
    }

    public mutating func delete(id: UUID) throws {
        guard let i = presets.firstIndex(where: { $0.id == id }) else {
            throw PresetError("The built-in Rocket Radio preset cannot be deleted.")
        }
        presets.remove(at: i)
    }

    /// Store an imported preset without its passwords. A duplicate name gets a number.
    @discardableResult
    public mutating func addImported(_ imported: ButterPreset) throws -> ButterPreset {
        try imported.validate()
        var preset = ButterPreset(
            name: String(imported.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(90)),
            configuration: imported.configuration
        )
        let base = preset.name
        var n = 2
        while (try? cleanName(preset.name)) == nil {
            preset.name = base + " \(n)"
            n += 1
        }
        presets.append(preset)
        return preset
    }
}

/// Connection details saved by the OBS WebSocket plugin.
public struct OBSSavedConnection: Equatable, Sendable {
    public var port: Int
    public var password: String
    public var authRequired: Bool
    public var serverEnabled: Bool

    public static func parse(_ data: Data) throws -> OBSSavedConnection {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let port = root["server_port"] as? Int, (1...65535).contains(port) else {
            throw PresetError("This is not an OBS WebSocket configuration file.")
        }
        return OBSSavedConnection(
            port: port,
            password: root["server_password"] as? String ?? "",
            authRequired: root["auth_required"] as? Bool ?? true,
            serverEnabled: root["server_enabled"] as? Bool ?? true
        )
    }

    public init(port: Int, password: String, authRequired: Bool, serverEnabled: Bool = true) {
        self.port = port
        self.password = password
        self.authRequired = authRequired
        self.serverEnabled = serverEnabled
    }
}

public struct AuthenticationFailure: Equatable, Sendable {
    public var serverID: UUID
    public var station: String
    public var passwordUnreadable: Bool

    public init(serverID: UUID, station: String, passwordUnreadable: Bool = false) {
        self.serverID = serverID
        self.station = station
        self.passwordUnreadable = passwordUnreadable
    }

    public var message: String { "Wrong password for \(station)" }
}
