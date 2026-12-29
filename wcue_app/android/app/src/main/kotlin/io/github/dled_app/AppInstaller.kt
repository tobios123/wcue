package io.github.dled_app

import android.app.Activity
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageInstaller
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodChannel
import java.io.File
import kotlin.concurrent.thread

// Hands a new version of this app to Android, which asks the user and takes
// it only when it is signed with the same key as this one. Channel
// "wcue/update" (app_update_io.dart):
//   install {path} -> "" the user said no, else why it was not installed
// (once it is installed, Android ends this app)
class AppInstaller(private val activity: Activity) {
    private val main = Handler(Looper.getMainLooper())
    private var forget: (() -> Unit)? = null

    fun install(path: String, result: MethodChannel.Result) {
        forget?.invoke() // an earlier question that never got its answer
        var receiver: BroadcastReceiver? = null
        var answered = false
        fun answer(why: String) {
            if (answered) return
            answered = true
            receiver?.let { activity.unregisterReceiver(it) }
            forget = null
            result.success(why)
        }
        forget = { answer("asked again") }
        receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context, i: Intent) {
                when (i.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)) {
                    PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                        @Suppress("DEPRECATION")
                        val ask = i.getParcelableExtra<Intent>(Intent.EXTRA_INTENT)
                        try {
                            activity.startActivity(ask!!)
                        } catch (e: Exception) {
                            answer("$e")
                        }
                    }
                    PackageInstaller.STATUS_SUCCESS, PackageInstaller.STATUS_FAILURE_ABORTED -> answer("")
                    else -> answer(i.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE) ?: "failed")
                }
            }
        }
        if (Build.VERSION.SDK_INT >= 33) {
            activity.registerReceiver(receiver, IntentFilter(ACTION), Context.RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("UnspecifiedRegisterReceiverFlag")
            activity.registerReceiver(receiver, IntentFilter(ACTION))
        }
        thread {
            try {
                val installer = activity.packageManager.packageInstaller
                installer.mySessions.forEach { runCatching { installer.abandonSession(it.sessionId) } }
                val file = File(path)
                val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
                params.setAppPackageName(activity.packageName)
                params.setSize(file.length())
                val id = installer.createSession(params)
                installer.openSession(id).use { s ->
                    s.openWrite("app.apk", 0, file.length()).use { out ->
                        file.inputStream().use { it.copyTo(out, 1 shl 16) }
                        s.fsync(out)
                    }
                    // mutable: the system fills in what happened
                    val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                        (if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0)
                    val back = Intent(ACTION).setPackage(activity.packageName)
                    s.commit(PendingIntent.getBroadcast(activity, id, back, flags).intentSender)
                }
            } catch (e: Exception) {
                main.post { answer("$e") }
            }
        }
    }

    private companion object {
        const val ACTION = "io.github.dled_app.INSTALLED"
    }
}
