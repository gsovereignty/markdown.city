package city.markdown.core

import kotlinx.serialization.json.Json as KJ
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.longOrNull

/**
 * JSON (de)serialization for the persisted last-sync summary (settings key `last_sync`).
 * Field names mirror the macOS Codable representation so the stored format stays consistent
 * across platforms. Missing optional fields fall back to their defaults so a partially written
 * or older row does not break startup.
 */
object SyncStatusJson {
    fun relayToJson(r: RelayStatus): String {
        val errors = r.publishErrors.joinToString(",", "[", "]") { Json.escape(it) }
        val fetchError = r.fetchError?.let { Json.escape(it) } ?: "null"
        return "{\"relay\":${Json.escape(r.relay)}," +
            "\"publishAttempts\":${r.publishAttempts}," +
            "\"publishSuccesses\":${r.publishSuccesses}," +
            "\"publishErrors\":$errors," +
            "\"fetchOk\":${r.fetchOk}," +
            "\"fetchedEvents\":${r.fetchedEvents}," +
            "\"fetchError\":$fetchError}"
    }

    fun toJson(s: SyncSummary): String {
        val relays = s.relays.joinToString(",", "[", "]") { relayToJson(it) }
        val titles = s.resurrectedTitles.joinToString(",", "[", "]") { Json.escape(it) }
        return "{\"startedAt\":${s.startedAt}," +
            "\"finishedAt\":${s.finishedAt}," +
            "\"published\":${s.published}," +
            "\"pendingRemaining\":${s.pendingRemaining}," +
            "\"fetchedEvents\":${s.fetchedEvents}," +
            "\"appliedOps\":${s.appliedOps}," +
            "\"resurrectedTitles\":$titles," +
            "\"duplicates\":${s.duplicates}," +
            "\"invalid\":${s.invalid}," +
            "\"relays\":$relays," +
            "\"appliedMeta\":${s.appliedMeta}," +
            "\"appliedClientStates\":${s.appliedClientStates}" +
            s.replacedRelays?.takeIf { it.isNotEmpty() }?.let { rs ->
                ",\"replacedRelays\":" + rs.joinToString(",", "[", "]") { r ->
                    "{\"old\":${Json.escape(r.old)},\"new\":${Json.escape(r.new)}}"
                }
            }.orEmpty() +
            "}"
    }

    fun parseRelay(obj: JsonObject): RelayStatus? {
        val relay = (obj["relay"] as? JsonPrimitive)?.contentOrNull ?: return null
        val errors = (obj["publishErrors"] as? JsonArray)
            ?.mapNotNull { (it as? JsonPrimitive)?.contentOrNull }
            ?: emptyList()
        return RelayStatus(
            relay = relay,
            publishAttempts = (obj["publishAttempts"] as? JsonPrimitive)?.intOrNull ?: 0,
            publishSuccesses = (obj["publishSuccesses"] as? JsonPrimitive)?.intOrNull ?: 0,
            publishErrors = errors,
            fetchOk = (obj["fetchOk"] as? JsonPrimitive)?.booleanOrNull ?: false,
            fetchedEvents = (obj["fetchedEvents"] as? JsonPrimitive)?.intOrNull ?: 0,
            fetchError = (obj["fetchError"] as? JsonPrimitive)?.contentOrNull,
        )
    }

    /** Decodes a persisted summary; returns null for blank or corrupt JSON. */
    fun parseSyncSummary(raw: String?): SyncSummary? {
        if (raw.isNullOrBlank()) return null
        return try {
            val obj = KJ.parseToJsonElement(raw) as? JsonObject ?: return null
            val relaysJson = obj["relays"] as? JsonArray ?: return null
            val relays = ArrayList<RelayStatus>(relaysJson.size)
            for (el in relaysJson) {
                val r = parseRelay(el as? JsonObject ?: return null) ?: return null
                relays.add(r)
            }
            val startedAt = (obj["startedAt"] as? JsonPrimitive)?.longOrNull ?: return null
            val finishedAt = (obj["finishedAt"] as? JsonPrimitive)?.longOrNull ?: return null
            val resurrected = (obj["resurrectedTitles"] as? JsonArray)
                ?.mapNotNull { (it as? JsonPrimitive)?.contentOrNull }
                ?: emptyList()
            val replaced = (obj["replacedRelays"] as? JsonArray)
                ?.mapNotNull { el ->
                    val o = el as? JsonObject ?: return@mapNotNull null
                    val old = (o["old"] as? JsonPrimitive)?.contentOrNull ?: return@mapNotNull null
                    val new = (o["new"] as? JsonPrimitive)?.contentOrNull ?: return@mapNotNull null
                    RelayReplacement(old, new)
                }
                ?.takeIf { it.isNotEmpty() }
            SyncSummary(
                startedAt = startedAt,
                finishedAt = finishedAt,
                published = (obj["published"] as? JsonPrimitive)?.intOrNull ?: 0,
                pendingRemaining = (obj["pendingRemaining"] as? JsonPrimitive)?.intOrNull ?: 0,
                fetchedEvents = (obj["fetchedEvents"] as? JsonPrimitive)?.intOrNull ?: 0,
                appliedOps = (obj["appliedOps"] as? JsonPrimitive)?.intOrNull ?: 0,
                resurrectedTitles = resurrected,
                duplicates = (obj["duplicates"] as? JsonPrimitive)?.intOrNull ?: 0,
                invalid = (obj["invalid"] as? JsonPrimitive)?.intOrNull ?: 0,
                relays = relays,
                appliedMeta = (obj["appliedMeta"] as? JsonPrimitive)?.intOrNull ?: 0,
                appliedClientStates = (obj["appliedClientStates"] as? JsonPrimitive)?.intOrNull ?: 0,
                replacedRelays = replaced,
            )
        } catch (e: Exception) {
            null
        }
    }
}
