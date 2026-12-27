package com.inknironapps.bask

import android.app.Activity
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import androidx.annotation.RequiresApi
import androidx.core.content.FileProvider
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import kotlin.concurrent.thread

/**
 * Hands a downloaded APK to Android's package installer.
 *
 * Sideloaded builds update themselves from a GitHub release rather than a store, and Flutter
 * cannot start the install itself. An update started on this device goes through the system
 * installer, which shows its own confirmation. One the account owner asked for from another device
 * is offered to Android as needing none, which it grants from Android 12 to an app replacing
 * itself with the same signature, and otherwise falls back to the same confirmation.
 */
class ApkInstallChannel(private val activity: Activity) {

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "canRequestInstall" -> result.success(canRequestInstall())
            "openInstallPermissionSettings" -> result.success(openInstallPermissionSettings())
            "installApk" -> installApk(call.argument<String>("path"), result)
            "installApkUnattended" -> installApkUnattended(call.argument<String>("path"), result)
            else -> result.notImplemented()
        }
    }

    /**
     * Whether the user has granted "install unknown apps" for this app. Without it the installer
     * opens on a settings prompt instead of the confirmation, which reads as the update silently
     * failing.
     */
    private fun canRequestInstall(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return true
        return activity.packageManager.canRequestPackageInstalls()
    }

    /**
     * Opens the "install unknown apps" toggle, falling back as the screens narrow.
     *
     * Google TV's Settings has no per-app unknown-sources activity to deep-link into: the toggle
     * lives under Security & restrictions, and the per-package intent resolves to nothing there.
     * An unresolved intent left the user with no way to grant the permission at all, since the
     * Flutter side only reports that the grant is missing. Each fallback is broader than the last,
     * so the worst case still lands in Settings rather than nowhere.
     */
    private fun openInstallPermissionSettings(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false
        val intents = listOf(
            Intent(
                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                Uri.parse("package:${activity.packageName}")
            ),
            Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES),
            Intent(Settings.ACTION_SECURITY_SETTINGS),
            Intent(Settings.ACTION_SETTINGS)
        )
        for (intent in intents) {
            try {
                activity.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                return true
            } catch (e: Exception) {
                // Try the next, broader screen.
            }
        }
        return false
    }

    /**
     * Installs without a prompt where Android allows it. Success is not reported, because it ends
     * this process; the result here only says that the session was handed over.
     */
    private fun installApkUnattended(path: String?, result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) {
            installApk(path, result)
            return
        }
        val apk = File(path.orEmpty())
        if (!apk.isFile || apk.length() == 0L) {
            result.error("missing_apk", "APK not found or empty at $path", null)
            return
        }
        val context = activity.applicationContext
        // Copying a hundred megabytes into the session is no work for the main thread.
        thread(name = "apk-install") {
            val failure = try {
                commitSession(context, apk)
                null
            } catch (e: Exception) {
                e
            }
            Handler(Looper.getMainLooper()).post {
                if (failure == null) {
                    result.success(true)
                } else {
                    result.error("install_failed", failure.message ?: "Could not start the install", null)
                }
            }
        }
    }

    @RequiresApi(Build.VERSION_CODES.S)
    private fun commitSession(context: Context, apk: File) {
        val installer = context.packageManager.packageInstaller
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL).apply {
            setAppPackageName(context.packageName)
            setSize(apk.length())
            setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
        }
        val id = installer.createSession(params)
        try {
            installer.openSession(id).use { session ->
                session.openWrite("bask.apk", 0, apk.length()).use { out ->
                    apk.inputStream().use { it.copyTo(out, 1 shl 16) }
                    session.fsync(out)
                }
                // Mutable, because the installer adds its answer to it.
                val status = PendingIntent.getBroadcast(
                    context,
                    id,
                    Intent(context, ApkInstallReceiver::class.java),
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE
                )
                session.commit(status.intentSender)
            }
        } catch (e: Exception) {
            installer.abandonSession(id)
            throw e
        }
    }

    private fun installApk(path: String?, result: MethodChannel.Result) {
        if (path.isNullOrBlank()) {
            result.error("no_path", "No APK path supplied", null)
            return
        }
        val apk = File(path)
        if (!apk.isFile || apk.length() == 0L) {
            result.error("missing_apk", "APK not found or empty at $path", null)
            return
        }
        try {
            val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.fileprovider", apk)
            activity.startActivity(
                Intent(Intent.ACTION_VIEW).apply {
                    setDataAndType(uri, "application/vnd.android.package-archive")
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION)
                }
            )
            result.success(true)
        } catch (e: Exception) {
            result.error("install_failed", e.message ?: "Could not start the installer", null)
        }
    }
}
