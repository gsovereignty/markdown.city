package city.markdown.core

import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.File
import java.io.IOException
import java.util.concurrent.CancellationException
import java.util.concurrent.TimeUnit

/** Downloads and installs release APKs published on GitHub Releases. */
class AppUpdater(private val context: Context) {
    private val client: OkHttpClient = OkHttpClient.Builder()
        .connectTimeout(10, TimeUnit.SECONDS)
        .writeTimeout(30, TimeUnit.SECONDS)
        .readTimeout(30, TimeUnit.SECONDS)
        .build()

    private val updatesDir: File
        get() = File(context.filesDir, "updates").apply { mkdirs() }

    private val apkFile: File
        get() = File(updatesDir, APK_NAME)

    /** Debug builds use a different application id and cannot be updated with the release APK. */
    val isDebuggable: Boolean
        get() = (context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0

    fun installedVersionName(): String = try {
        context.packageManager.getPackageInfo(context.packageName, 0).versionName.orEmpty()
    } catch (e: Exception) {
        ""
    }

    fun installedVersionCode(): Long = try {
        val info = context.packageManager.getPackageInfo(context.packageName, 0)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) info.longVersionCode
        else @Suppress("DEPRECATION") info.versionCode.toLong()
    } catch (e: Exception) {
        0L
    }

    private fun installedLastUpdateMs(): Long = try {
        context.packageManager.getPackageInfo(context.packageName, 0).lastUpdateTime
    } catch (e: Exception) {
        0L
    }

    /** Fetches the latest GitHub release; returns null when offline, rate-limited, or in debug. */
    fun fetchLatestRelease(): UpdateRelease? {
        if (isDebuggable) return null
        val request = Request.Builder()
            .url(UpdateChecker.LATEST_RELEASE_URL)
            .header("Accept", "application/vnd.github+json")
            .header("User-Agent", "MarkdownCity-Android/${installedVersionName()}")
            .build()
        client.newCall(request).execute().use { response ->
            if (!response.isSuccessful) return null
            val body = response.body?.string() ?: return null
            return UpdateChecker.parseLatestRelease(body)
        }
    }

    fun isUpdateAvailable(release: UpdateRelease): Boolean =
        UpdateChecker.isUpdateAvailable(release, installedVersionName(), installedLastUpdateMs())

    /**
     * Downloads [apkUrl] into app-private storage, reports progress in coarse 5% steps, and
     * validates the archive before keeping it. Throws [CancellationException] when
     * [shouldContinue] becomes false so cancelling the prompt stops the transfer promptly.
     */
    fun downloadApk(apkUrl: String, shouldContinue: () -> Boolean = { true }, onProgress: (Int) -> Unit): File {
        val dir = updatesDir
        val partial = File(dir, "$APK_NAME.part")
        partial.delete()
        val request = Request.Builder()
            .url(apkUrl)
            .header("User-Agent", "MarkdownCity-Android/${installedVersionName()}")
            .build()
        client.newCall(request).execute().use { response ->
            if (!response.isSuccessful) throw IOException("Download failed (HTTP ${response.code})")
            val body = response.body ?: throw IOException("Download failed: empty response")
            val total = body.contentLength()
            var downloaded = 0L
            var lastPercent = -5
            partial.outputStream().use { out ->
                body.byteStream().use { input ->
                    val buffer = ByteArray(16 * 1024)
                    while (true) {
                        if (!shouldContinue()) throw CancellationException("Update download cancelled")
                        val read = input.read(buffer)
                        if (read < 0) break
                        out.write(buffer, 0, read)
                        downloaded += read
                        if (total > 0) {
                            val percent = ((downloaded * 100) / total).toInt().coerceIn(0, 100)
                            if (percent >= lastPercent + 5 || percent == 100) {
                                lastPercent = percent
                                onProgress(percent)
                            }
                        }
                    }
                }
            }
            if (!shouldContinue()) throw CancellationException("Update download cancelled")
            onProgress(100)
        }
        try {
            validateDownloadedApk(partial)
        } catch (e: Exception) {
            partial.delete()
            throw e
        }
        val target = apkFile
        target.delete()
        if (!partial.renameTo(target)) {
            partial.copyTo(target, overwrite = true)
            partial.delete()
        }
        return target
    }

    private fun validateDownloadedApk(file: File) {
        val archive = context.packageManager.getPackageArchiveInfo(file.absolutePath, 0)
            ?: throw IOException("Downloaded file is not a valid APK")
        if (archive.packageName != context.packageName) {
            throw IOException("Downloaded APK is for ${archive.packageName}, not ${context.packageName}")
        }
        val code = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) archive.longVersionCode
        else @Suppress("DEPRECATION") archive.versionCode.toLong()
        if (code < installedVersionCode()) {
            throw IOException("Downloaded APK is older than the installed app")
        }
    }

    fun canInstallPackages(): Boolean = context.packageManager.canRequestPackageInstalls()

    fun openInstallPermissionSettings() {
        val intent = Intent(
            Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
            Uri.parse("package:${context.packageName}"),
        ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        context.startActivity(intent)
    }

    fun launchInstaller() {
        val file = apkFile
        if (!file.exists()) throw IOException("Update file is missing; download it again")
        if (!canInstallPackages()) throw IOException("Allow app installs for Markdown City first")
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
        val intent = Intent(Intent.ACTION_VIEW)
            .setDataAndType(uri, "application/vnd.android.package-archive")
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION)
        context.startActivity(intent)
    }

    private companion object {
        const val APK_NAME = "markdown-city-update.apk"
    }
}
