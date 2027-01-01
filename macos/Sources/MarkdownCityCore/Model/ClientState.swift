import Foundation
import CoreFoundation
import CSecp256k1

public enum ClientStateError: Error, LocalizedError {
    case invalid(String)
    public var errorDescription: String? {
        switch self {
        case .invalid(let m): return "invalid client state: \(m)"
        }
    }
}

/// Build metadata embedded at build time (version, full git commit or "unknown", build type).
public struct ClientBuildInfo: Equatable {
    public var versionName: String
    public var versionCode: Int64
    public var gitCommit: String
    public var buildType: String

    public init(versionName: String, versionCode: Int64, gitCommit: String, buildType: String) {
        self.versionName = versionName
        self.versionCode = versionCode
        self.gitCommit = gitCommit
        self.buildType = buildType
    }
}

/// Build-time metadata for the running Swift client (macOS or iOS).
public enum BuildInfo {
    public static var platform: String {
        #if os(iOS)
        return ClientState.platformIOS
        #else
        return ClientState.platformMacOS
        #endif
    }

    public static var current: ClientBuildInfo {
        let name = String(cString: mc_build_version_name())
        let code = Int64(mc_build_version_code())
        let commit = String(cString: mc_build_git_commit())
        #if DEBUG
        let type = "debug"
        #else
        let type = "release"
        #endif
        return ClientBuildInfo(versionName: name, versionCode: code, gitCommit: commit, buildType: type)
    }
}

/// Operation order key (SYNC_SPEC §5): (ts, rank, device, op_id), compared lexicographically.
public struct OperationKey: Equatable {
    public var ts: Int64
    public var rank: Int
    public var device: String
    public var opId: String

    public init(ts: Int64, rank: Int, device: String, opId: String) {
        self.ts = ts
        self.rank = rank
        self.device = device
        self.opId = opId
    }

    public func toJSON() -> String {
        "[\(ts),\(rank),\(JsonUtil.escape(device)),\(JsonUtil.escape(opId))]"
    }

    public static func of(_ op: Operation) -> OperationKey {
        OperationKey(ts: op.ts, rank: op.rank, device: op.device, opId: op.opId)
    }

    public static func compare(_ a: OperationKey, _ b: OperationKey) -> Int {
        if a.ts != b.ts { return a.ts < b.ts ? -1 : 1 }
        if a.rank != b.rank { return a.rank < b.rank ? -1 : 1 }
        let ad = Array(a.device.utf8), bd = Array(b.device.utf8)
        if ad != bd { return ad.lexicographicallyPrecedes(bd) ? -1 : 1 }
        let ao = Array(a.opId.utf8), bo = Array(b.opId.utf8)
        if ao != bo { return ao.lexicographicallyPrecedes(bo) ? -1 : 1 }
        return 0
    }
}

public struct FrontierEntry: Equatable {
    public var count: Int64
    public var latestKey: OperationKey

    public init(count: Int64, latestKey: OperationKey) {
        self.count = count
        self.latestKey = latestKey
    }
}

/// Per-author applied op counts and latest applied op key (mc3 frontier).
public struct ClientFrontier: Equatable {
    public var ops: [String: FrontierEntry]

    public init(ops: [String: FrontierEntry] = [:]) {
        self.ops = ops
    }

    public static let empty = ClientFrontier(ops: [:])

    public func toJSON() -> String {
        let authors = ops.keys.sorted { a, b in
            Array(a.utf8).lexicographicallyPrecedes(Array(b.utf8))
        }
        let body = authors.map { author -> String in
            let entry = ops[author]!
            return "\(JsonUtil.escape(author)):{\"count\":\(entry.count),\"latest_key\":\(entry.latestKey.toJSON())}"
        }.joined(separator: ",")
        return "{\"ops\":{\(body)}}"
    }
}

/// mc3 client-state record (docs/CLIENT_STATE_SPEC.md): encrypted per-device roster/build/frontier
/// information carried in the existing NIP-59 gift-wrap path.
public struct ClientState: Equatable {
    public var v: Int
    public var device: String
    public var platform: String
    public var build: ClientBuildInfo
    public var capabilities: [String]
    public var seq: Int64
    public var updatedAt: Int64
    public var lastSyncedAt: Int64
    public var frontier: ClientFrontier

    public init(
        v: Int = 1,
        device: String,
        platform: String,
        build: ClientBuildInfo,
        capabilities: [String],
        seq: Int64,
        updatedAt: Int64,
        lastSyncedAt: Int64,
        frontier: ClientFrontier
    ) {
        self.v = v
        self.device = device
        self.platform = platform
        self.build = build
        self.capabilities = capabilities
        self.seq = seq
        self.updatedAt = updatedAt
        self.lastSyncedAt = lastSyncedAt
        self.frontier = frontier
    }

    // MARK: serialization (§2 fixed field order)

    public func toJSONString() -> String {
        let buildJson = "{\"version_name\":\(JsonUtil.escape(build.versionName))," +
            "\"version_code\":\(build.versionCode)," +
            "\"git_commit\":\(JsonUtil.escape(build.gitCommit))," +
            "\"build_type\":\(JsonUtil.escape(build.buildType))}"
        return "{\"v\":\(v)," +
            "\"device\":\(JsonUtil.escape(device))," +
            "\"platform\":\(JsonUtil.escape(platform))," +
            "\"build\":\(buildJson)," +
            "\"capabilities\":\(JsonUtil.stringArray(capabilities))," +
            "\"seq\":\(seq)," +
            "\"updated_at\":\(updatedAt)," +
            "\"last_synced_at\":\(lastSyncedAt)," +
            "\"frontier\":\(frontier.toJSON())}"
    }

    // MARK: constants

    public static let wireVersion = "mc3"
    public static let platformAndroid = "android"
    public static let platformMacOS = "macos"
    public static let platformIOS = "ios"
    public static let platforms: Set<String> = [platformAndroid, platformMacOS, platformIOS]
    public static let buildTypes: Set<String> = ["release", "debug"]

    public static let baselineCapabilities = ["client-state-1", "mc1"]
    public static let currentCapabilities = ["client-state-1", "mc1", "mc2"]
    public static let agentCapability = "agent"
    public static let agentNamePrefix = "agent-name-"
    public static let agentWriteCapability = "agent-write-1"

    public static let staleAfterMs: Int64 = 30 * 24 * 60 * 60 * 1000
    public static let heartbeatIntervalMs: Int64 = 24 * 60 * 60 * 1000

    private static let capabilityToken = "^[a-z0-9][a-z0-9._-]{0,63}$"
    private static let gitCommitRegex = "^([0-9a-f]{40}|unknown)$"
    private static let expectedFields: Set<String> = ["v", "device", "platform", "build", "capabilities", "seq", "updated_at", "last_synced_at", "frontier"]
    private static let buildFields: Set<String> = ["version_name", "version_code", "git_commit", "build_type"]
    private static let frontierFields: Set<String> = ["ops"]
    private static let entryFields: Set<String> = ["count", "latest_key"]

    public static func isValidDeviceId(_ s: String) -> Bool {
        !s.isEmpty && s.count <= 64
    }

    /// True when a Device Roster Record advertises the companion-agent capability.
    public static func isAgent(capabilities: [String]) -> Bool {
        capabilities.contains(agentCapability)
    }

    /// Agent name slug from the `agent-name-<slug>` capability token, if present.
    public static func agentName(capabilities: [String]) -> String? {
        for token in capabilities where token.hasPrefix(agentNamePrefix) {
            let slug = String(token.dropFirst(agentNamePrefix.count))
            if !slug.isEmpty { return slug }
        }
        return nil
    }

    public static func isValidCapabilityToken(_ s: String) -> Bool {
        s.range(of: capabilityToken, options: .regularExpression) != nil
    }

    private static func matches(_ s: String, _ pattern: String) -> Bool {
        s.range(of: pattern, options: .regularExpression) != nil
    }

    private static func integer(_ value: Any?, _ name: String) throws -> Int64 {
        guard let n = value as? NSNumber else { throw ClientStateError.invalid("bad \(name)") }
        if CFGetTypeID(n) == CFBooleanGetTypeID() { throw ClientStateError.invalid("bad \(name)") }
        let d = n.doubleValue
        guard d.isFinite, d == d.rounded(), d >= -9_007_199_254_740_992, d <= 9_007_199_254_740_992 else {
            throw ClientStateError.invalid("bad \(name)")
        }
        return n.int64Value
    }

    private static func string(_ dict: [String: Any], _ key: String) throws -> String {
        guard let s = dict[key] as? String else { throw ClientStateError.invalid("bad \(key)") }
        return s
    }

    public static func parse(json: String) throws -> ClientState {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data),
              let dict = obj as? [String: Any] else {
            throw ClientStateError.invalid("not a JSON object")
        }
        guard Set(dict.keys) == expectedFields else { throw ClientStateError.invalid("fields") }
        let v = try integer(dict["v"], "v")
        guard v == 1 else { throw ClientStateError.invalid("bad v") }
        let device = try string(dict, "device")
        guard isValidDeviceId(device) else { throw ClientStateError.invalid("bad device") }
        let platform = try string(dict, "platform")
        guard platforms.contains(platform) else { throw ClientStateError.invalid("bad platform") }

        guard let buildDict = dict["build"] as? [String: Any],
              Set(buildDict.keys) == buildFields else { throw ClientStateError.invalid("build fields") }
        let versionName = try string(buildDict, "version_name")
        guard !versionName.isEmpty else { throw ClientStateError.invalid("bad version_name") }
        let versionCode = try integer(buildDict["version_code"], "version_code")
        guard versionCode >= 0 else { throw ClientStateError.invalid("bad version_code") }
        let gitCommit = try string(buildDict, "git_commit")
        guard matches(gitCommit, gitCommitRegex) else { throw ClientStateError.invalid("bad git_commit") }
        let buildType = try string(buildDict, "build_type")
        guard buildTypes.contains(buildType) else { throw ClientStateError.invalid("bad build_type") }
        let build = ClientBuildInfo(versionName: versionName, versionCode: versionCode, gitCommit: gitCommit, buildType: buildType)

        guard let capsRaw = dict["capabilities"] as? [Any] else { throw ClientStateError.invalid("bad capabilities") }
        var capabilities: [String] = []
        for item in capsRaw {
            guard let token = item as? String, isValidCapabilityToken(token) else {
                throw ClientStateError.invalid("bad capability")
            }
            capabilities.append(token)
        }
        guard Set(capabilities).count == capabilities.count else {
            throw ClientStateError.invalid("duplicate capabilities")
        }
        guard capabilities == capabilities.sorted() else {
            throw ClientStateError.invalid("unsorted capabilities")
        }

        let seq = try integer(dict["seq"], "seq")
        guard seq >= 1 else { throw ClientStateError.invalid("bad seq") }
        let updatedAt = try integer(dict["updated_at"], "updated_at")
        guard updatedAt > 0 else { throw ClientStateError.invalid("bad updated_at") }
        let lastSyncedAt = try integer(dict["last_synced_at"], "last_synced_at")
        guard lastSyncedAt > 0 else { throw ClientStateError.invalid("bad last_synced_at") }

        guard let frontierDict = dict["frontier"] as? [String: Any],
              Set(frontierDict.keys) == frontierFields else { throw ClientStateError.invalid("frontier fields") }
        guard let opsDict = frontierDict["ops"] as? [String: Any] else {
            throw ClientStateError.invalid("bad frontier.ops")
        }
        var ops: [String: FrontierEntry] = [:]
        for (author, value) in opsDict {
            guard isValidDeviceId(author) else { throw ClientStateError.invalid("bad frontier author") }
            guard let entryDict = value as? [String: Any],
                  Set(entryDict.keys) == entryFields else { throw ClientStateError.invalid("frontier entry fields") }
            let count = try integer(entryDict["count"], "count")
            guard count >= 0 else { throw ClientStateError.invalid("bad count") }
            guard let keyArr = entryDict["latest_key"] as? [Any], keyArr.count == 4 else {
                throw ClientStateError.invalid("bad latest_key")
            }
            let ts = try integer(keyArr[0], "latest_key ts")
            guard ts > 0 else { throw ClientStateError.invalid("bad latest_key ts") }
            let rank = try integer(keyArr[1], "latest_key rank")
            guard rank == 0 || rank == 1 else { throw ClientStateError.invalid("bad latest_key rank") }
            guard let keyDevice = keyArr[2] as? String, isValidDeviceId(keyDevice) else {
                throw ClientStateError.invalid("bad latest_key device")
            }
            guard let opId = keyArr[3] as? String, Operation.isValidOpId(opId) else {
                throw ClientStateError.invalid("bad latest_key op_id")
            }
            ops[author] = FrontierEntry(count: count, latestKey: OperationKey(ts: ts, rank: Int(rank), device: keyDevice, opId: opId))
        }
        return ClientState(
            v: 1,
            device: device,
            platform: platform,
            build: build,
            capabilities: capabilities,
            seq: seq,
            updatedAt: updatedAt,
            lastSyncedAt: lastSyncedAt,
            frontier: ClientFrontier(ops: ops)
        )
    }

    /// Record merge order (§1): highest seq, then updated_at, then byte-wise device id and rumor id.
    /// Returns >0 when (a, aRumorId) wins over (b, bRumorId).
    public static func mergeCompare(_ a: ClientState, aRumorId: String, _ b: ClientState, bRumorId: String) -> Int {
        if a.seq != b.seq { return a.seq > b.seq ? 1 : -1 }
        if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt ? 1 : -1 }
        let ad = Array(a.device.utf8), bd = Array(b.device.utf8)
        if ad != bd { return ad.lexicographicallyPrecedes(bd) ? -1 : 1 }
        let ar = Array(aRumorId.utf8), br = Array(bRumorId.utf8)
        if ar != br { return ar.lexicographicallyPrecedes(br) ? -1 : 1 }
        return 0
    }
}

/// Feature id -> required capability tokens. Readiness never uses semver or git hash comparisons.
public enum FeatureRequirements {
    public static let requirements: [String: [String]] = ["mc2": ["mc2"]]

    public static func requiredCapabilities(_ featureId: String) -> [String]? {
        requirements[featureId]
    }

    public static func isKnown(_ featureId: String) -> Bool {
        requirements[featureId] != nil
    }
}

public struct DeviceRosterEntry: Equatable, Identifiable {
    public var id: String { deviceId }
    public var deviceId: String
    public var label: String
    public var isSelf: Bool
    public var hasRecord: Bool
    public var platform: String?
    public var build: ClientBuildInfo?
    public var capabilities: [String]
    public var lastSyncedAt: Int64?
    public var updatedAt: Int64?
    public var seq: Int64?
    public var stale: Bool
    public var caughtUp: Bool
    public var ready: Bool
    public var forgotten: Bool
    public var blocked: Bool
    public var reasons: [String]
    public var isAgent: Bool
    public var agentName: String?

    public init(
        deviceId: String, label: String, isSelf: Bool, hasRecord: Bool, platform: String?,
        build: ClientBuildInfo?, capabilities: [String], lastSyncedAt: Int64?, updatedAt: Int64?,
        seq: Int64?, stale: Bool, caughtUp: Bool, ready: Bool, forgotten: Bool, blocked: Bool,
        reasons: [String], isAgent: Bool = false, agentName: String? = nil
    ) {
        self.deviceId = deviceId
        self.label = label
        self.isSelf = isSelf
        self.hasRecord = hasRecord
        self.platform = platform
        self.build = build
        self.capabilities = capabilities
        self.lastSyncedAt = lastSyncedAt
        self.updatedAt = updatedAt
        self.seq = seq
        self.stale = stale
        self.caughtUp = caughtUp
        self.ready = ready
        self.forgotten = forgotten
        self.blocked = blocked
        self.reasons = reasons
        self.isAgent = isAgent
        self.agentName = agentName
    }
}

public struct GateBlocker: Equatable {
    public var deviceId: String
    public var label: String
    public var platform: String?
    public var versionName: String?
    public var versionCode: Int64?
    public var gitCommit: String?
    public var lastSyncedAt: Int64?
    public var capabilities: [String]
    public var reasons: [String]

    public init(
        deviceId: String, label: String, platform: String?, versionName: String?,
        versionCode: Int64?, gitCommit: String?, lastSyncedAt: Int64?,
        capabilities: [String], reasons: [String]
    ) {
        self.deviceId = deviceId
        self.label = label
        self.platform = platform
        self.versionName = versionName
        self.versionCode = versionCode
        self.gitCommit = gitCommit
        self.lastSyncedAt = lastSyncedAt
        self.capabilities = capabilities
        self.reasons = reasons
    }
}

public struct ClientGateResult: Equatable {
    public var featureId: String
    public var featureKnown: Bool
    public var requiredCapabilities: [String]
    public var allowed: Bool
    public var freshSync: Bool
    public var blockers: [GateBlocker]
    public var devices: [DeviceRosterEntry]

    public init(
        featureId: String, featureKnown: Bool, requiredCapabilities: [String], allowed: Bool,
        freshSync: Bool, blockers: [GateBlocker], devices: [DeviceRosterEntry]
    ) {
        self.featureId = featureId
        self.featureKnown = featureKnown
        self.requiredCapabilities = requiredCapabilities
        self.allowed = allowed
        self.freshSync = freshSync
        self.blockers = blockers
        self.devices = devices
    }
}

/// Pure client-state readiness, caught-up and gate calculations (CLIENT_STATE_SPEC §3).
public enum ClientStateRules {
    public static let reasonMissingRecord = "missing record"
    public static let reasonOldCapability = "old capability"
    public static let reasonNotCaughtUp = "not caught up"
    public static let reasonStale = "stale"

    public static func devicesLabel(_ deviceId: String) -> String {
        String(deviceId.prefix(8))
    }

    /// Account frontier = component-wise max across local state and every known non-forgotten record.
    public static func accountFrontier(local: ClientFrontier, records: [ClientState], forgotten: Set<String>) -> ClientFrontier {
        var merged: [String: FrontierEntry] = [:]
        func merge(_ source: ClientFrontier) {
            for (author, entry) in source.ops {
                if let current = merged[author] {
                    let count = max(current.count, entry.count)
                    let key = OperationKey.compare(entry.latestKey, current.latestKey) > 0 ? entry.latestKey : current.latestKey
                    merged[author] = FrontierEntry(count: count, latestKey: key)
                } else {
                    merged[author] = entry
                }
            }
        }
        merge(local)
        for record in records {
            if forgotten.contains(record.device) { continue }
            merge(record.frontier)
        }
        return ClientFrontier(ops: merged)
    }

    public static func isCaughtUp(deviceFrontier: ClientFrontier, accountFrontier: ClientFrontier) -> Bool {
        for (author, accountEntry) in accountFrontier.ops {
            guard let deviceEntry = deviceFrontier.ops[author] else { return false }
            if deviceEntry.count < accountEntry.count { return false }
            if OperationKey.compare(deviceEntry.latestKey, accountEntry.latestKey) < 0 { return false }
        }
        return true
    }

    public static func evaluate(
        featureId: String,
        ownDeviceId: String,
        nowMs: Int64,
        freshSync: Bool,
        localFrontier: ClientFrontier,
        records: [ClientState],
        authorDevices: Set<String>,
        forgotten: Set<String>
    ) -> ClientGateResult {
        let required = FeatureRequirements.requiredCapabilities(featureId)
        let known = required != nil
        let requiredList = required ?? []
        var recordByDevice: [String: ClientState] = [:]
        for record in records { recordByDevice[record.device] = record }
        var knownDevices = Set<String>()
        knownDevices.insert(ownDeviceId)
        knownDevices.formUnion(recordByDevice.keys)
        knownDevices.formUnion(authorDevices)
        let account = accountFrontier(local: localFrontier, records: records, forgotten: forgotten)
        let sortedDevices = knownDevices.sorted { a, b in
            Array(a.utf8).lexicographicallyPrecedes(Array(b.utf8))
        }
        var devices: [DeviceRosterEntry] = []
        var blockers: [GateBlocker] = []
        for deviceId in sortedDevices {
            let record = recordByDevice[deviceId]
            let isForgotten = forgotten.contains(deviceId)
            let stale = record != nil && nowMs - record!.lastSyncedAt > ClientState.staleAfterMs
            let capabilities = record?.capabilities ?? []
            let isAgent = ClientState.isAgent(capabilities: capabilities)
            let agentName = isAgent ? ClientState.agentName(capabilities: capabilities) : nil
            let hasRequired = record != nil && requiredList.allSatisfy { capabilities.contains($0) }
            let deviceFrontier = deviceId == ownDeviceId ? localFrontier : (record?.frontier ?? ClientFrontier.empty)
            let caughtUp = record != nil && isCaughtUp(deviceFrontier: deviceFrontier, accountFrontier: account)
            let ready = record != nil && hasRequired && !isForgotten
            var reasons: [String] = []
            // Agent devices are companion writer identities, not long-lived sync peers:
            // they never block the Note Summary Sidecar readiness/caught-up gate (§4.4).
            if !isForgotten && !isAgent {
                if record == nil {
                    reasons.append(reasonMissingRecord)
                } else {
                    if !hasRequired { reasons.append(reasonOldCapability) }
                    if !caughtUp { reasons.append(reasonNotCaughtUp) }
                    if stale { reasons.append(reasonStale) }
                }
            }
            let blocked = !reasons.isEmpty
            // Agent Tooling Spec §4.4/§16.1: forgetting an agent removes its roster row from the
            // gate while the client_states row is retained so history labels still resolve.
            if isAgent && isForgotten { continue }
            let label = isAgent ? "\(agentName ?? "agent") (agent)" : devicesLabel(deviceId)
            devices.append(DeviceRosterEntry(
                deviceId: deviceId,
                label: label,
                isSelf: deviceId == ownDeviceId,
                hasRecord: record != nil,
                platform: record?.platform,
                build: record?.build,
                capabilities: capabilities,
                lastSyncedAt: record?.lastSyncedAt,
                updatedAt: record?.updatedAt,
                seq: record?.seq,
                stale: stale,
                caughtUp: caughtUp,
                ready: ready,
                forgotten: isForgotten,
                blocked: blocked,
                reasons: reasons,
                isAgent: isAgent,
                agentName: agentName
            ))
            if blocked {
                blockers.append(GateBlocker(
                    deviceId: deviceId,
                    label: devicesLabel(deviceId),
                    platform: record?.platform,
                    versionName: record?.build.versionName,
                    versionCode: record?.build.versionCode,
                    gitCommit: record?.build.gitCommit,
                    lastSyncedAt: record?.lastSyncedAt,
                    capabilities: capabilities,
                    reasons: reasons
                ))
            }
        }
        let allowed = known && freshSync && blockers.isEmpty
        return ClientGateResult(
            featureId: featureId,
            featureKnown: known,
            requiredCapabilities: requiredList,
            allowed: allowed,
            freshSync: freshSync,
            blockers: blockers,
            devices: devices
        )
    }

    /// Resolves a Note Operation device id to its human-readable attribution (§4.3).
    public static func resolveActor(deviceId: String, ownDeviceId: String, records: [ClientState]) -> DeviceActor {
        if deviceId == ownDeviceId {
            return DeviceActor(deviceId: deviceId, deviceType: "this-device", deviceLabel: "This device", agentName: nil, agentDeviceId: deviceId)
        }
        guard let record = records.first(where: { $0.device == deviceId }) else {
            return DeviceActor(deviceId: deviceId, deviceType: "unknown", deviceLabel: devicesLabel(deviceId), agentName: nil, agentDeviceId: deviceId)
        }
        if ClientState.isAgent(capabilities: record.capabilities) {
            let name = ClientState.agentName(capabilities: record.capabilities) ?? "agent"
            return DeviceActor(deviceId: deviceId, deviceType: "agent", deviceLabel: "\(name) (agent)", agentName: name, agentDeviceId: deviceId, build: record.build)
        }
        return DeviceActor(deviceId: deviceId, deviceType: "device", deviceLabel: devicesLabel(deviceId), agentName: nil, agentDeviceId: deviceId, build: record.build)
    }

    public static func shortCommit(_ gitCommit: String?) -> String {
        guard let c = gitCommit else { return "????" }
        if c == "unknown" { return "unknown" }
        return String(c.prefix(7))
    }

    /// Human-readable blocker summary used in errors/status messages.
    public static func blockerSummary(_ gate: ClientGateResult) -> String {
        var parts: [String] = []
        if !gate.featureKnown { parts.append("unknown feature \(gate.featureId)") }
        if !gate.freshSync { parts.append("a successful sync is required first") }
        for b in gate.blockers {
            let build = b.versionName != nil ? "\(b.versionName!)(\(b.versionCode ?? 0))+\(shortCommit(b.gitCommit))" : "no build metadata"
            let platform = b.platform ?? "unknown platform"
            let last = b.lastSyncedAt.map { "last synced \($0)" } ?? "never synced"
            let caps = b.capabilities.isEmpty ? "no capabilities" : b.capabilities.joined(separator: ",")
            parts.append("\(b.label) [\(platform), \(build), \(last), caps: \(caps)]: \(b.reasons.joined(separator: ", "))")
        }
        return parts.joined(separator: "; ")
    }
}
