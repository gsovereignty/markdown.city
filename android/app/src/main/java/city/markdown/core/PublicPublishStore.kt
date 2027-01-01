package city.markdown.core

import kotlinx.serialization.json.Json as KJ
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.longOrNull

/** Last published snapshot of a note (local-only, stored under settings key publish_state:<noteId>). */
data class PublicPublishState(
    val eventId: String,
    val d: String,
    val createdAt: Long,
    val publishedAt: Long,
    val naddr: String,
    val relayHints: List<String>,
    val relays: List<PublicDocument.RelayOutcome>,
    val media: List<PublicDocument.MediaOutcome>,
    val eventJson: String,
    val title: String,
    val body: String,
    val tags: List<String>,
    val metadata: PublicDocument.PublishMetadata,
    val publishedLocallyAt: Long,
)

/** Persists publish metadata (publish_meta:<noteId>) and last published state (publish_state:<noteId>)
 *  in the app's existing settings key-value store. Never relay-synced. */
object PublicPublishStore {
    const val META_PREFIX = "publish_meta:"
    const val STATE_PREFIX = "publish_state:"

    private fun str(obj: JsonObject, key: String): String? =
        (obj[key] as? JsonPrimitive)?.takeIf { it.isString }?.content

    private fun long(obj: JsonObject, key: String): Long? =
        (obj[key] as? JsonPrimitive)?.takeIf { !it.isString }?.longOrNull

    private fun bool(obj: JsonObject, key: String): Boolean? =
        (obj[key] as? JsonPrimitive)?.takeIf { !it.isString }?.booleanOrNull

    private fun stringList(el: Any?): List<String> {
        val arr = el as? JsonArray ?: return emptyList()
        return arr.mapNotNull { (it as? JsonPrimitive)?.takeIf { p -> p.isString }?.content }
    }

    private fun nullableString(obj: JsonObject, key: String): String? {
        val prim = obj[key] as? JsonPrimitive ?: return null
        if (!prim.isString) return null
        return prim.content
    }

    fun getMetadata(store: NoteStore, noteId: String, allowLoopback: Boolean = false): PublicDocument.PublishMetadata {
        val raw = store.getSetting(META_PREFIX + noteId) ?: return PublicDocument.PublishMetadata()
        return try {
            val obj = KJ.parseToJsonElement(raw) as? JsonObject ?: return PublicDocument.PublishMetadata()
            PublicDocument.normalizePublishMetadata(
                PublicDocument.PublishMetadataInput(
                    summary = str(obj, "summary") ?: "",
                    image = str(obj, "image") ?: "",
                    language = str(obj, "language") ?: "",
                ),
                allowLoopback,
            )
        } catch (e: Exception) {
            PublicDocument.PublishMetadata()
        }
    }

    fun setMetadata(
        store: NoteStore,
        noteId: String,
        input: PublicDocument.PublishMetadataInput,
        allowLoopback: Boolean = false,
    ): PublicDocument.PublishMetadata {
        val metadata = PublicDocument.normalizePublishMetadata(input, allowLoopback)
        val json = "{\"summary\":${Json.escape(metadata.summary)},\"image\":${Json.escape(metadata.image)},\"language\":${Json.escape(metadata.language)}}"
        store.setSetting(META_PREFIX + noteId, json)
        return metadata
    }

    private fun relayToJson(outcome: PublicDocument.RelayOutcome): String =
        "{\"relay\":${Json.escape(outcome.relay)},\"ok\":${outcome.ok},\"error\":${if (outcome.error == null) "null" else Json.escape(outcome.error)}}"

    private fun mediaToJson(outcome: PublicDocument.MediaOutcome): String =
        "{\"server\":${Json.escape(outcome.server)},\"sha256\":${Json.escape(outcome.sha256)},\"ok\":${outcome.ok},\"error\":${if (outcome.error == null) "null" else Json.escape(outcome.error)},\"url\":${if (outcome.url == null) "null" else Json.escape(outcome.url)}}"

    fun saveState(
        store: NoteStore,
        noteId: String,
        title: String,
        body: String,
        tags: List<String>,
        metadata: PublicDocument.PublishMetadata,
        result: PublicDocument.PublishResult,
        publishedLocallyAt: Long,
    ): PublicPublishState {
        val state = PublicPublishState(
            eventId = result.eventId,
            d = result.d,
            createdAt = result.createdAt,
            publishedAt = result.publishedAt,
            naddr = result.naddr,
            relayHints = result.relayHints,
            relays = result.relays,
            media = result.media,
            eventJson = result.eventJson,
            title = title,
            body = body,
            tags = tags.toList(),
            metadata = metadata,
            publishedLocallyAt = publishedLocallyAt,
        )
        val json = buildString {
            append("{\"eventId\":").append(Json.escape(state.eventId))
            append(",\"d\":").append(Json.escape(state.d))
            append(",\"createdAt\":").append(state.createdAt)
            append(",\"publishedAt\":").append(state.publishedAt)
            append(",\"naddr\":").append(Json.escape(state.naddr))
            append(",\"relayHints\":").append(Json.stringArray(state.relayHints))
            append(",\"relays\":[").append(state.relays.joinToString(",") { relayToJson(it) }).append("]")
            append(",\"media\":[").append(state.media.joinToString(",") { mediaToJson(it) }).append("]")
            append(",\"eventJson\":").append(Json.escape(state.eventJson))
            append(",\"title\":").append(Json.escape(state.title))
            append(",\"body\":").append(Json.escape(state.body))
            append(",\"tags\":").append(Json.stringArray(state.tags))
            append(",\"metadata\":{\"summary\":").append(Json.escape(state.metadata.summary))
            append(",\"image\":").append(Json.escape(state.metadata.image))
            append(",\"language\":").append(Json.escape(state.metadata.language)).append("}")
            append(",\"publishedLocallyAt\":").append(state.publishedLocallyAt)
            append("}")
        }
        store.setSetting(STATE_PREFIX + noteId, json)
        return state
    }

    fun getState(store: NoteStore, noteId: String): PublicPublishState? {
        val raw = store.getSetting(STATE_PREFIX + noteId) ?: return null
        return try {
            val obj = KJ.parseToJsonElement(raw) as? JsonObject ?: return null
            val eventId = str(obj, "eventId") ?: return null
            val naddr = str(obj, "naddr") ?: return null
            val relays = ArrayList<PublicDocument.RelayOutcome>()
            (obj["relays"] as? JsonArray)?.forEach { el ->
                val o = el as? JsonObject ?: return@forEach
                val relay = str(o, "relay") ?: return@forEach
                val ok = bool(o, "ok") ?: return@forEach
                relays.add(PublicDocument.RelayOutcome(relay, ok, nullableString(o, "error")))
            }
            val media = ArrayList<PublicDocument.MediaOutcome>()
            (obj["media"] as? JsonArray)?.forEach { el ->
                val o = el as? JsonObject ?: return@forEach
                val server = str(o, "server") ?: return@forEach
                val sha = str(o, "sha256") ?: return@forEach
                val ok = bool(o, "ok") ?: return@forEach
                media.add(PublicDocument.MediaOutcome(server, sha, ok, nullableString(o, "error"), nullableString(o, "url")))
            }
            val metaObj = obj["metadata"] as? JsonObject
            val metadata = try {
                PublicDocument.normalizePublishMetadata(
                    PublicDocument.PublishMetadataInput(
                        summary = metaObj?.let { str(it, "summary") } ?: "",
                        image = metaObj?.let { str(it, "image") } ?: "",
                        language = metaObj?.let { str(it, "language") } ?: "",
                    ),
                )
            } catch (e: Exception) {
                PublicDocument.PublishMetadata()
            }
            PublicPublishState(
                eventId = eventId,
                d = str(obj, "d") ?: "",
                createdAt = long(obj, "createdAt") ?: 0L,
                publishedAt = long(obj, "publishedAt") ?: 0L,
                naddr = naddr,
                relayHints = stringList(obj["relayHints"]),
                relays = relays,
                media = media,
                eventJson = str(obj, "eventJson") ?: "",
                title = str(obj, "title") ?: "",
                body = str(obj, "body") ?: "",
                tags = stringList(obj["tags"]),
                metadata = metadata,
                publishedLocallyAt = long(obj, "publishedLocallyAt") ?: 0L,
            )
        } catch (e: Exception) {
            null
        }
    }
}
