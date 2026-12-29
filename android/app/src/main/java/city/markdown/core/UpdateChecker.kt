package city.markdown.core

import kotlinx.serialization.json.Json as KJ
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.longOrNull
import java.time.Instant

/** Release metadata for an Android APK published on GitHub Releases. */
data class UpdateRelease(
    val version: String,
    val tag: String,
    val apkUrl: String,
    val apkSizeBytes: Long,
    val publishedAtMs: Long,
    val releaseUrl: String? = null,
)

/**
 * GitHub Release payload parsing and semantic-version comparison used by the startup update
 * check. Kept pure so every decision is unit-testable without Android or network access.
 */
object UpdateChecker {
    const val OWNER = "gsovereignty"
    const val REPO = "markdown.city"
    const val LATEST_RELEASE_URL = "https://api.github.com/repos/$OWNER/$REPO/releases/latest"

    private val VERSION_RE = Regex("""^[vV]?(\d+)\.(\d+)(?:\.(\d+))?$""")

    /** Parses a version/tag such as "v0.2.1" or "0.2" into [major, minor, patch]. */
    fun parseVersion(raw: String): List<Int>? {
        val m = VERSION_RE.matchEntire(raw.trim()) ?: return null
        return listOf(m.groupValues[1].toInt(), m.groupValues[2].toInt(), m.groupValues[3].toIntOrNull() ?: 0)
    }

    fun compareVersions(a: List<Int>, b: List<Int>): Int {
        for (i in 0 until maxOf(a.size, b.size)) {
            val av = a.getOrElse(i) { 0 }
            val bv = b.getOrElse(i) { 0 }
            if (av != bv) return av.compareTo(bv)
        }
        return 0
    }

    fun parseIsoMillis(raw: String): Long =
        try { Instant.parse(raw).toEpochMilli() } catch (e: Exception) { 0L }

    /**
     * Parses the GitHub /releases/latest response. Returns null for drafts, prereleases,
     * malformed tags, or releases without an APK asset so startup stays quiet in those cases.
     */
    fun parseLatestRelease(raw: String): UpdateRelease? {
        val obj = try { KJ.parseToJsonElement(raw) as? JsonObject } catch (e: Exception) { null } ?: return null
        if ((obj["draft"] as? JsonPrimitive)?.booleanOrNull == true) return null
        if ((obj["prerelease"] as? JsonPrimitive)?.booleanOrNull == true) return null
        val tag = (obj["tag_name"] as? JsonPrimitive)?.contentOrNull?.trim().orEmpty()
        val parsed = parseVersion(tag) ?: return null
        val assets = (obj["assets"] as? JsonArray) ?: return null
        val apk = assets.mapNotNull { it as? JsonObject }.firstOrNull { asset ->
            val name = (asset["name"] as? JsonPrimitive)?.contentOrNull.orEmpty()
            name.endsWith(".apk", ignoreCase = true)
        } ?: return null
        val url = (apk["browser_download_url"] as? JsonPrimitive)?.contentOrNull ?: return null
        val size = (apk["size"] as? JsonPrimitive)?.longOrNull ?: 0L
        val published = (obj["published_at"] as? JsonPrimitive)?.contentOrNull?.let { parseIsoMillis(it) } ?: 0L
        val releaseUrl = (obj["html_url"] as? JsonPrimitive)?.contentOrNull
        return UpdateRelease(
            version = parsed.joinToString("."),
            tag = tag,
            apkUrl = url,
            apkSizeBytes = size,
            publishedAtMs = published,
            releaseUrl = releaseUrl,
        )
    }

    /**
     * True when [release] should be offered to a device running [installedVersionName]. Uses
     * semantic-version comparison when both parse; otherwise falls back to comparing the
     * release publish time with the installed APK's last update time.
     */
    fun isUpdateAvailable(release: UpdateRelease, installedVersionName: String, installedLastUpdateMs: Long): Boolean {
        val releaseVersion = parseVersion(release.version)
        val installedVersion = parseVersion(installedVersionName)
        if (releaseVersion != null && installedVersion != null) {
            return compareVersions(releaseVersion, installedVersion) > 0
        }
        return release.publishedAtMs > 0 && release.publishedAtMs > installedLastUpdateMs
    }
}
