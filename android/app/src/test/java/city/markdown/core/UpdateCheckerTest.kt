package city.markdown.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class UpdateCheckerTest {
    private val releaseJson = """
        {
          "tag_name": "v0.2.1",
          "draft": false,
          "prerelease": false,
          "published_at": "2026-12-29T10:45:22Z",
          "html_url": "https://github.com/gsovereignty/markdown.city/releases/tag/v0.2.1",
          "assets": [
            {
              "name": "apk-signature.txt",
              "browser_download_url": "https://github.com/gsovereignty/markdown.city/releases/download/v0.2.1/apk-signature.txt",
              "size": 981
            },
            {
              "name": "MarkdownCity.dmg",
              "browser_download_url": "https://github.com/gsovereignty/markdown.city/releases/download/v0.2.1/MarkdownCity.dmg",
              "size": 3022040
            },
            {
              "name": "markdown-city-release.apk",
              "browser_download_url": "https://github.com/gsovereignty/markdown.city/releases/download/v0.2.1/markdown-city-release.apk",
              "size": 19679478
            }
          ]
        }
    """.trimIndent()

    @Test
    fun parsesLatestReleaseAndSelectsApkAsset() {
        val release = UpdateChecker.parseLatestRelease(releaseJson)
        assertNotNull(release)
        release!!
        assertEquals("0.2.1", release.version)
        assertEquals("v0.2.1", release.tag)
        assertEquals(
            "https://github.com/gsovereignty/markdown.city/releases/download/v0.2.1/markdown-city-release.apk",
            release.apkUrl,
        )
        assertEquals(19679478L, release.apkSizeBytes)
        assertEquals(1798541122000L, release.publishedAtMs)
        assertEquals("https://github.com/gsovereignty/markdown.city/releases/tag/v0.2.1", release.releaseUrl)
    }

    @Test
    fun rejectsDraftPrereleaseMalformedTagAndMissingApk() {
        assertNull(UpdateChecker.parseLatestRelease(releaseJson.replace("\"draft\": false", "\"draft\": true")))
        assertNull(UpdateChecker.parseLatestRelease(releaseJson.replace("\"prerelease\": false", "\"prerelease\": true")))
        assertNull(UpdateChecker.parseLatestRelease(releaseJson.replace("v0.2.1", "nightly")))
        val noApk = releaseJson.replace("markdown-city-release.apk", "notes.txt")
        assertNull(UpdateChecker.parseLatestRelease(noApk))
        assertNull(UpdateChecker.parseLatestRelease("not json"))
    }

    @Test
    fun parsesTagsAndComparesSemanticVersions() {
        assertEquals(listOf(0, 2, 0), UpdateChecker.parseVersion("v0.2.0"))
        assertEquals(listOf(0, 2, 0), UpdateChecker.parseVersion("0.2"))
        assertEquals(listOf(1, 10, 3), UpdateChecker.parseVersion("1.10.3"))
        assertNull(UpdateChecker.parseVersion("v0.2.0-beta"))
        assertNull(UpdateChecker.parseVersion("nightly"))
        assertTrue(UpdateChecker.compareVersions(listOf(0, 2, 1), listOf(0, 2, 0)) > 0)
        assertTrue(UpdateChecker.compareVersions(listOf(0, 10, 0), listOf(0, 9, 9)) > 0)
        assertEquals(0, UpdateChecker.compareVersions(listOf(0, 2, 0), listOf(0, 2, 0)))
    }

    @Test
    fun offersUpdateOnlyWhenReleaseIsNewer() {
        val release = UpdateChecker.parseLatestRelease(releaseJson)!!
        assertTrue(UpdateChecker.isUpdateAvailable(release, "0.2.0", 0L))
        assertFalse(UpdateChecker.isUpdateAvailable(release, "0.2.1", 0L))
        assertFalse(UpdateChecker.isUpdateAvailable(release, "0.3.0", 0L))
        // Legacy/unparseable installed versions fall back to publish time vs install time.
        assertTrue(UpdateChecker.isUpdateAvailable(release, "dev", 1000L))
        assertFalse(UpdateChecker.isUpdateAvailable(release, "dev", release.publishedAtMs + 1))
    }
}
