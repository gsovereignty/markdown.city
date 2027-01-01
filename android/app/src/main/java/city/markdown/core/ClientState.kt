package city.markdown.core

import kotlinx.serialization.json.Json as KJ
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.longOrNull
import city.markdown.BuildConfig

class ClientStateException(message: String) : Exception(message)

/** Build metadata embedded at build time (version, full git commit or "unknown", build type). */
data class ClientBuildInfo(
    val versionName: String,
    val versionCode: Long,
    val gitCommit: String,
    val buildType: String,
)

/** Build-time metadata for the running Android client. */
object BuildInfo {
    const val PLATFORM = ClientState.PLATFORM_ANDROID
    val current: ClientBuildInfo
        get() = ClientBuildInfo(
            versionName = BuildConfig.VERSION_NAME,
            versionCode = BuildConfig.VERSION_CODE.toLong(),
            gitCommit = BuildConfig.GIT_COMMIT,
            buildType = if (BuildConfig.DEBUG) "debug" else "release",
        )
}

/** Operation order key (SYNC_SPEC §5): (ts, rank, device, op_id), compared lexicographically. */
data class OperationKey(
    val ts: Long,
    val rank: Int,
    val device: String,
    val opId: String,
) {
    fun toJson(): String = "[$ts,$rank,${Json.escape(device)},${Json.escape(opId)}]"

    companion object {
        fun of(op: Operation): OperationKey = OperationKey(op.ts, op.rank, op.device, op.opId)

        fun compare(a: OperationKey, b: OperationKey): Int {
            if (a.ts != b.ts) return if (a.ts < b.ts) -1 else 1
            if (a.rank != b.rank) return if (a.rank < b.rank) -1 else 1
            val d = Operation.compareBytes(a.device.toByteArray(Charsets.UTF_8), b.device.toByteArray(Charsets.UTF_8))
            if (d != 0) return d
            return Operation.compareBytes(a.opId.toByteArray(Charsets.UTF_8), b.opId.toByteArray(Charsets.UTF_8))
        }
    }
}

data class FrontierEntry(
    val count: Long,
    val latestKey: OperationKey,
)

/** Per-author applied op counts and latest applied op key (mc3 frontier). */
data class ClientFrontier(
    val ops: Map<String, FrontierEntry>,
) {
    fun toJson(): String {
        val authors = ops.keys.sortedWith { a, b -> Operation.compareBytes(a.toByteArray(Charsets.UTF_8), b.toByteArray(Charsets.UTF_8)) }
        val body = authors.joinToString(",") { author ->
            val entry = ops.getValue(author)
            "${Json.escape(author)}:{\"count\":${entry.count},\"latest_key\":${entry.latestKey.toJson()}}"
        }
        return "{\"ops\":{$body}}"
    }

    companion object {
        val EMPTY = ClientFrontier(emptyMap())
    }
}

/**
 * mc3 client-state record (docs/CLIENT_STATE_SPEC.md): encrypted per-device roster/build/frontier
 * information carried in the existing NIP-59 gift-wrap path.
 */
data class ClientState(
    val v: Int = 1,
    val device: String,
    val platform: String,
    val build: ClientBuildInfo,
    val capabilities: List<String>,
    val seq: Long,
    val updatedAt: Long,
    val lastSyncedAt: Long,
    val frontier: ClientFrontier,
) {
    /** Canonical compact JSON with fixed field order (CLIENT_STATE_SPEC §2). */
    fun toJsonString(): String {
        val buildJson = "{\"version_name\":${Json.escape(build.versionName)}," +
            "\"version_code\":${build.versionCode}," +
            "\"git_commit\":${Json.escape(build.gitCommit)}," +
            "\"build_type\":${Json.escape(build.buildType)}}"
        return "{\"v\":$v," +
            "\"device\":${Json.escape(device)}," +
            "\"platform\":${Json.escape(platform)}," +
            "\"build\":$buildJson," +
            "\"capabilities\":${Json.stringArray(capabilities)}," +
            "\"seq\":$seq," +
            "\"updated_at\":$updatedAt," +
            "\"last_synced_at\":$lastSyncedAt," +
            "\"frontier\":${frontier.toJson()}}"
    }

    companion object {
        const val WIRE_VERSION = "mc3"
        const val PLATFORM_ANDROID = "android"
        const val PLATFORM_MACOS = "macos"
        const val PLATFORM_IOS = "ios"
        val PLATFORMS = setOf(PLATFORM_ANDROID, PLATFORM_MACOS, PLATFORM_IOS)
        val BUILD_TYPES = setOf("release", "debug")

        /** Baseline capabilities advertised by every client supporting this record. */
        val BASELINE_CAPABILITIES = listOf("client-state-1", "mc1")

        /** Capabilities advertised by this build. Keep sorted and unique. */
        val CURRENT_CAPABILITIES = listOf("client-state-1", "mc1", "mc2")

        /** Companion-agent capability convention (Agent Tooling Spec §4.3). */
        const val AGENT_CAPABILITY = "agent"
        const val AGENT_NAME_PREFIX = "agent-name-"
        const val AGENT_WRITE_CAPABILITY = "agent-write-1"

        /** True when a Device Roster Record advertises the companion-agent capability. */
        fun isAgent(capabilities: List<String>): Boolean = capabilities.contains(AGENT_CAPABILITY)

        /** Agent name slug from the `agent-name-<slug>` capability token, if present. */
        fun agentName(capabilities: List<String>): String? {
            for (token in capabilities) {
                if (token.startsWith(AGENT_NAME_PREFIX)) {
                    val slug = token.substring(AGENT_NAME_PREFIX.length)
                    if (slug.isNotEmpty()) return slug
                }
            }
            return null
        }

        const val STALE_AFTER_MS = 30L * 24L * 60L * 60L * 1000L
        const val HEARTBEAT_INTERVAL_MS = 24L * 60L * 60L * 1000L

        private val CAPABILITY_TOKEN = Regex("^[a-z0-9][a-z0-9._-]{0,63}$")
        private val GIT_COMMIT = Regex("^([0-9a-f]{40}|unknown)$")
        private val INT_RE = Regex("^-?(0|[1-9][0-9]*)$")

        private val EXPECTED_FIELDS = setOf(
            "v", "device", "platform", "build", "capabilities", "seq",
            "updated_at", "last_synced_at", "frontier",
        )
        private val BUILD_FIELDS = setOf("version_name", "version_code", "git_commit", "build_type")
        private val FRONTIER_FIELDS = setOf("ops")
        private val ENTRY_FIELDS = setOf("count", "latest_key")

        fun isValidDeviceId(s: String): Boolean = s.isNotEmpty() && s.length <= 64

        fun isValidCapabilityToken(s: String): Boolean = CAPABILITY_TOKEN.matches(s)

        /** Strict integer extraction: rejects strings, booleans, floats and exponent forms. */
        private fun intOf(el: Any?, name: String): Long {
            val p = el as? JsonPrimitive ?: throw ClientStateException("bad $name")
            if (p.isString) throw ClientStateException("bad $name")
            val raw = p.content
            if (!INT_RE.matches(raw)) throw ClientStateException("bad $name")
            return raw.toLongOrNull() ?: throw ClientStateException("bad $name")
        }

        private fun strOf(el: Any?, name: String): String =
            (el as? JsonPrimitive)?.takeIf { it.isString }?.content ?: throw ClientStateException("bad $name")

        fun parse(json: String): ClientState {
            val obj: JsonObject = try {
                KJ.parseToJsonElement(json).jsonObject
            } catch (e: Exception) {
                throw ClientStateException("not a JSON object")
            }
            if (obj.keys != EXPECTED_FIELDS) throw ClientStateException("fields")
            val v = intOf(obj["v"], "v")
            if (v != 1L) throw ClientStateException("bad v")
            val device = strOf(obj["device"], "device")
            if (!isValidDeviceId(device)) throw ClientStateException("bad device")
            val platform = strOf(obj["platform"], "platform")
            if (platform !in PLATFORMS) throw ClientStateException("bad platform")

            val buildObj = obj["build"] as? JsonObject ?: throw ClientStateException("bad build")
            if (buildObj.keys != BUILD_FIELDS) throw ClientStateException("build fields")
            val versionName = strOf(buildObj["version_name"], "version_name")
            if (versionName.isEmpty()) throw ClientStateException("bad version_name")
            val versionCode = intOf(buildObj["version_code"], "version_code")
            if (versionCode < 0) throw ClientStateException("bad version_code")
            val gitCommit = strOf(buildObj["git_commit"], "git_commit")
            if (!GIT_COMMIT.matches(gitCommit)) throw ClientStateException("bad git_commit")
            val buildType = strOf(buildObj["build_type"], "build_type")
            if (buildType !in BUILD_TYPES) throw ClientStateException("bad build_type")
            val build = ClientBuildInfo(versionName, versionCode, gitCommit, buildType)

            val capsArray = obj["capabilities"] as? JsonArray ?: throw ClientStateException("bad capabilities")
            val capabilities = ArrayList<String>(capsArray.size)
            for (item in capsArray) {
                val token = strOf(item, "capability")
                if (!isValidCapabilityToken(token)) throw ClientStateException("bad capability")
                capabilities.add(token)
            }
            if (capabilities.toSet().size != capabilities.size) throw ClientStateException("duplicate capabilities")
            if (capabilities != capabilities.sorted()) throw ClientStateException("unsorted capabilities")

            val seq = intOf(obj["seq"], "seq")
            if (seq < 1) throw ClientStateException("bad seq")
            val updatedAt = intOf(obj["updated_at"], "updated_at")
            if (updatedAt <= 0) throw ClientStateException("bad updated_at")
            val lastSyncedAt = intOf(obj["last_synced_at"], "last_synced_at")
            if (lastSyncedAt <= 0) throw ClientStateException("bad last_synced_at")

            val frontierObj = obj["frontier"] as? JsonObject ?: throw ClientStateException("bad frontier")
            if (frontierObj.keys != FRONTIER_FIELDS) throw ClientStateException("frontier fields")
            val opsObj = frontierObj["ops"] as? JsonObject ?: throw ClientStateException("bad frontier.ops")
            val ops = LinkedHashMap<String, FrontierEntry>()
            for ((author, value) in opsObj) {
                if (!isValidDeviceId(author)) throw ClientStateException("bad frontier author")
                val entryObj = value as? JsonObject ?: throw ClientStateException("bad frontier entry")
                if (entryObj.keys != ENTRY_FIELDS) throw ClientStateException("frontier entry fields")
                val count = intOf(entryObj["count"], "count")
                if (count < 0) throw ClientStateException("bad count")
                val keyArr = entryObj["latest_key"] as? JsonArray ?: throw ClientStateException("bad latest_key")
                if (keyArr.size != 4) throw ClientStateException("bad latest_key")
                val ts = intOf(keyArr[0], "latest_key ts")
                if (ts <= 0) throw ClientStateException("bad latest_key ts")
                val rank = intOf(keyArr[1], "latest_key rank")
                if (rank != 0L && rank != 1L) throw ClientStateException("bad latest_key rank")
                val keyDevice = strOf(keyArr[2], "latest_key device")
                if (!isValidDeviceId(keyDevice)) throw ClientStateException("bad latest_key device")
                val opId = strOf(keyArr[3], "latest_key op_id")
                if (!Operation.isValidOpId(opId)) throw ClientStateException("bad latest_key op_id")
                ops[author] = FrontierEntry(count, OperationKey(ts, rank.toInt(), keyDevice, opId))
            }
            return ClientState(
                v = 1,
                device = device,
                platform = platform,
                build = build,
                capabilities = capabilities,
                seq = seq,
                updatedAt = updatedAt,
                lastSyncedAt = lastSyncedAt,
                frontier = ClientFrontier(ops),
            )
        }

        /**
         * Record merge order (§1): highest seq, then updated_at, then byte-wise device id and
         * rumor id. Returns >0 when [a] wins over [b].
         */
        fun mergeCompare(a: ClientState, aRumorId: String, b: ClientState, bRumorId: String): Int {
            if (a.seq != b.seq) return if (a.seq > b.seq) 1 else -1
            if (a.updatedAt != b.updatedAt) return if (a.updatedAt > b.updatedAt) 1 else -1
            val d = Operation.compareBytes(a.device.toByteArray(Charsets.UTF_8), b.device.toByteArray(Charsets.UTF_8))
            if (d != 0) return d
            return Operation.compareBytes(aRumorId.toByteArray(Charsets.UTF_8), bRumorId.toByteArray(Charsets.UTF_8))
        }
    }
}

/** Feature id -> required capability tokens. Readiness never uses semver or git hash comparisons. */
object FeatureRequirements {
    val requirements: Map<String, List<String>> = mapOf("mc2" to listOf("mc2"))

    fun requiredCapabilities(featureId: String): List<String>? = requirements[featureId]

    fun isKnown(featureId: String): Boolean = requirements.containsKey(featureId)
}

data class DeviceRosterEntry(
    val deviceId: String,
    val label: String,
    val isSelf: Boolean,
    val hasRecord: Boolean,
    val platform: String?,
    val build: ClientBuildInfo?,
    val capabilities: List<String>,
    val lastSyncedAt: Long?,
    val updatedAt: Long?,
    val seq: Long?,
    val stale: Boolean,
    val caughtUp: Boolean,
    val ready: Boolean,
    val forgotten: Boolean,
    val blocked: Boolean,
    val reasons: List<String>,
    val isAgent: Boolean = false,
    val agentName: String? = null,
)

data class GateBlocker(
    val deviceId: String,
    val label: String,
    val platform: String?,
    val versionName: String?,
    val versionCode: Long?,
    val gitCommit: String?,
    val lastSyncedAt: Long?,
    val capabilities: List<String>,
    val reasons: List<String>,
)

/** Human-readable attribution for a Note Operation device id (Agent Tooling Spec §4.3). */
data class DeviceActor(
    val deviceId: String,
    val deviceType: String,
    val deviceLabel: String,
    val agentName: String?,
    val agentDeviceId: String,
    val build: ClientBuildInfo? = null,
)

data class ClientGateResult(
    val featureId: String,
    val featureKnown: Boolean,
    val requiredCapabilities: List<String>,
    val allowed: Boolean,
    val freshSync: Boolean,
    val blockers: List<GateBlocker>,
    val devices: List<DeviceRosterEntry>,
)

/** Pure client-state readiness, caught-up and gate calculations (CLIENT_STATE_SPEC §3). */
object ClientStateRules {
    const val REASON_MISSING_RECORD = "missing record"
    const val REASON_OLD_CAPABILITY = "old capability"
    const val REASON_NOT_CAUGHT_UP = "not caught up"
    const val REASON_STALE = "stale"

    fun devicesLabel(deviceId: String): String = if (deviceId.length <= 8) deviceId else deviceId.substring(0, 8)

    /** Account frontier = component-wise max across local state and every known non-forgotten record. */
    fun accountFrontier(local: ClientFrontier, records: List<ClientState>, forgotten: Set<String>): ClientFrontier {
        val merged = LinkedHashMap<String, FrontierEntry>()
        fun merge(source: ClientFrontier) {
            for ((author, entry) in source.ops) {
                val current = merged[author]
                if (current == null) {
                    merged[author] = entry
                } else {
                    val count = maxOf(current.count, entry.count)
                    val key = if (OperationKey.compare(entry.latestKey, current.latestKey) > 0) entry.latestKey else current.latestKey
                    merged[author] = FrontierEntry(count, key)
                }
            }
        }
        merge(local)
        for (record in records) {
            if (record.device in forgotten) continue
            merge(record.frontier)
        }
        return ClientFrontier(merged)
    }

    fun isCaughtUp(deviceFrontier: ClientFrontier, accountFrontier: ClientFrontier): Boolean {
        for ((author, accountEntry) in accountFrontier.ops) {
            val deviceEntry = deviceFrontier.ops[author] ?: return false
            if (deviceEntry.count < accountEntry.count) return false
            if (OperationKey.compare(deviceEntry.latestKey, accountEntry.latestKey) < 0) return false
        }
        return true
    }

    fun evaluate(
        featureId: String,
        ownDeviceId: String,
        nowMs: Long,
        freshSync: Boolean,
        localFrontier: ClientFrontier,
        records: List<ClientState>,
        authorDevices: Set<String>,
        forgotten: Set<String>,
    ): ClientGateResult {
        val required = FeatureRequirements.requiredCapabilities(featureId)
        val known = required != null
        val requiredList = required ?: emptyList()
        val recordByDevice = LinkedHashMap<String, ClientState>()
        for (record in records) recordByDevice[record.device] = record
        val knownDevices = LinkedHashSet<String>()
        knownDevices.add(ownDeviceId)
        knownDevices.addAll(recordByDevice.keys)
        knownDevices.addAll(authorDevices)
        val account = accountFrontier(localFrontier, records, forgotten)

        val devices = ArrayList<DeviceRosterEntry>()
        val blockers = ArrayList<GateBlocker>()
        val sortedDevices = knownDevices.sortedWith { a, b ->
            Operation.compareBytes(a.toByteArray(Charsets.UTF_8), b.toByteArray(Charsets.UTF_8))
        }
        for (deviceId in sortedDevices) {
            val record = recordByDevice[deviceId]
            val isForgotten = deviceId in forgotten
            val stale = record != null && nowMs - record.lastSyncedAt > ClientState.STALE_AFTER_MS
            val capabilities = record?.capabilities ?: emptyList()
            val isAgent = ClientState.isAgent(capabilities)
            val agentName = if (isAgent) ClientState.agentName(capabilities) else null
            val hasRequired = record != null && requiredList.all { capabilities.contains(it) }
            val deviceFrontier = if (deviceId == ownDeviceId) localFrontier else (record?.frontier ?: ClientFrontier.EMPTY)
            val caughtUp = record != null && isCaughtUp(deviceFrontier, account)
            val ready = record != null && hasRequired && !isForgotten
            val reasons = ArrayList<String>()
            // Agent devices are companion writer identities, not long-lived sync peers:
            // they never block the Note Summary Sidecar readiness/caught-up gate (§4.4).
            if (!isForgotten && !isAgent) {
                if (record == null) {
                    reasons.add(REASON_MISSING_RECORD)
                } else {
                    if (!hasRequired) reasons.add(REASON_OLD_CAPABILITY)
                    if (!caughtUp) reasons.add(REASON_NOT_CAUGHT_UP)
                    if (stale) reasons.add(REASON_STALE)
                }
            }
            val blocked = reasons.isNotEmpty()
            // Agent Tooling Spec §4.4/§16.1: forgetting an agent removes its roster row from the
            // gate while the client_states row is retained so history labels still resolve.
            if (isAgent && isForgotten) continue
            val label = if (isAgent) "${agentName ?: "agent"} (agent)" else devicesLabel(deviceId)
            devices.add(
                DeviceRosterEntry(
                    deviceId = deviceId,
                    label = label,
                    isSelf = deviceId == ownDeviceId,
                    hasRecord = record != null,
                    platform = record?.platform,
                    build = record?.build,
                    capabilities = capabilities,
                    lastSyncedAt = record?.lastSyncedAt,
                    updatedAt = record?.updatedAt,
                    seq = record?.seq,
                    stale = stale,
                    caughtUp = caughtUp,
                    ready = ready,
                    forgotten = isForgotten,
                    blocked = blocked,
                    reasons = reasons,
                    isAgent = isAgent,
                    agentName = agentName,
                )
            )
            if (blocked) {
                blockers.add(
                    GateBlocker(
                        deviceId = deviceId,
                        label = devicesLabel(deviceId),
                        platform = record?.platform,
                        versionName = record?.build?.versionName,
                        versionCode = record?.build?.versionCode,
                        gitCommit = record?.build?.gitCommit,
                        lastSyncedAt = record?.lastSyncedAt,
                        capabilities = capabilities,
                        reasons = reasons,
                    )
                )
            }
        }
        val allowed = known && freshSync && blockers.isEmpty()
        return ClientGateResult(
            featureId = featureId,
            featureKnown = known,
            requiredCapabilities = requiredList,
            allowed = allowed,
            freshSync = freshSync,
            blockers = blockers,
            devices = devices,
        )
    }

    /** Resolves a Note Operation device id to its human-readable attribution (§4.3). */
    fun resolveActor(deviceId: String, ownDeviceId: String, records: List<ClientState>): DeviceActor {
        if (deviceId == ownDeviceId) {
            return DeviceActor(deviceId, "this-device", "This device", null, deviceId)
        }
        val record = records.firstOrNull { it.device == deviceId }
            ?: return DeviceActor(deviceId, "unknown", devicesLabel(deviceId), null, deviceId)
        if (ClientState.isAgent(record.capabilities)) {
            val name = ClientState.agentName(record.capabilities) ?: "agent"
            return DeviceActor(deviceId, "agent", "$name (agent)", name, deviceId, record.build)
        }
        return DeviceActor(deviceId, "device", devicesLabel(deviceId), null, deviceId, record.build)
    }

    fun shortCommit(gitCommit: String?): String {
        val c = gitCommit ?: return "????"
        return if (c == "unknown") "unknown" else if (c.length > 7) c.substring(0, 7) else c
    }

    /** Human-readable blocker summary used in errors/status messages. */
    fun blockerSummary(gate: ClientGateResult): String {
        val parts = ArrayList<String>()
        if (!gate.featureKnown) parts.add("unknown feature ${gate.featureId}")
        if (!gate.freshSync) parts.add("a successful sync is required first")
        for (b in gate.blockers) {
            val build = if (b.versionName != null) "${b.versionName}(${b.versionCode ?: 0})+${shortCommit(b.gitCommit)}" else "no build metadata"
            val platform = b.platform ?: "unknown platform"
            val last = b.lastSyncedAt?.let { "last synced $it" } ?: "never synced"
            val caps = if (b.capabilities.isEmpty()) "no capabilities" else b.capabilities.joinToString(",")
            parts.add("${b.label} [$platform, $build, $last, caps: $caps]: ${b.reasons.joinToString(", ")}")
        }
        return parts.joinToString("; ")
    }
}
