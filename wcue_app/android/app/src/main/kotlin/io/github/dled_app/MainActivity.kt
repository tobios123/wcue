package io.github.dled_app

import android.content.Context
import android.content.pm.PackageManager
import android.net.nsd.DiscoveryRequest
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PatternMatcher
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// R2d: on Android 17 (API 37) the system's own picker finds the box over
// mDNS (_dled._tcp, role=box). The user picks it; its address needs no local
// network permission. Channel "wcue/nsd":
//   canPick -> Boolean (Android 17 or later)
//   pick    -> {name, host, port, fw} or null (cancelled / nothing found)
// Without the picker the app needs the local network permission (a typed
// address, FIND); Android 17 asks the user for it at run time:
//   localNetwork {ask} -> Boolean: allowed (always true before Android 17);
//                         with ask, the system asks the user if it may
class MainActivity : FlutterActivity() {
    private var lanResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "wcue/nsd").setMethodCallHandler { call, result ->
            when (call.method) {
                "canPick" -> result.success(Build.VERSION.SDK_INT >= 37)
                "pick" -> if (Build.VERSION.SDK_INT >= 37) Picker(this, result).start() else result.success(null)
                "localNetwork" -> localNetwork(call.argument<Boolean>("ask") ?: true, result)
                else -> result.notImplemented()
            }
        }
        val installer = AppInstaller(this)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "wcue/update").setMethodCallHandler { call, result ->
            if (call.method == "install") installer.install(call.argument<String>("path")!!, result) else result.notImplemented()
        }
    }

    private fun localNetwork(ask: Boolean, result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < 37 || checkSelfPermission(LAN) == PackageManager.PERMISSION_GRANTED) return result.success(true)
        if (!ask || lanResult != null) return result.success(false)
        lanResult = result
        requestPermissions(arrayOf(LAN), LAN_REQUEST)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != LAN_REQUEST) return
        lanResult?.success(grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED)
        lanResult = null
    }

    private companion object {
        const val LAN = "android.permission.ACCESS_LOCAL_NETWORK"
        const val LAN_REQUEST = 37
    }
}

private class Picker(context: Context, private val result: MethodChannel.Result) {
    private val nsd = context.getSystemService(Context.NSD_SERVICE) as NsdManager
    private val main = Handler(Looper.getMainLooper())
    private val run = java.util.concurrent.Executor { main.post(it) }
    private var answered = false

    private fun answer(v: Map<String, Any>?) {
        if (answered) return
        answered = true
        main.post { result.success(v) }
    }

    @Suppress("NewApi")
    fun start() {
        val request = DiscoveryRequest.Builder("_dled._tcp")  // every box answers to it; "_wcue._tcp" only from 2.1.7 on
            .setFlags(DiscoveryRequest.FLAG_SHOW_PICKER)
            .setAttributeFilters(mapOf("role" to PatternMatcher("box", PatternMatcher.PATTERN_LITERAL)))
            .setDisplayNameAttribute("name")
            .build()
        nsd.discoverServices(request, run, object : NsdManager.DiscoveryListener {
            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) = answer(null)
            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {}
            override fun onDiscoveryStarted(serviceType: String) {}
            // the picker closed without a choice
            override fun onDiscoveryStopped(serviceType: String) {
                main.postDelayed({ answer(null) }, 10000)
            }
            override fun onServiceLost(info: NsdServiceInfo) {}
            override fun onServiceFound(info: NsdServiceInfo) = resolve(info)
        })
    }

    @Suppress("NewApi")
    private fun resolve(info: NsdServiceInfo) {
        nsd.registerServiceInfoCallback(info, run, object : NsdManager.ServiceInfoCallback {
            override fun onServiceInfoCallbackRegistrationFailed(errorCode: Int) = answer(null)
            override fun onServiceLost() {}
            override fun onServiceInfoCallbackUnregistered() {}
            override fun onServiceUpdated(s: NsdServiceInfo) {
                val ip = s.hostAddresses.firstOrNull { it is java.net.Inet4Address } ?: s.hostAddresses.firstOrNull() ?: return
                fun attr(k: String) = s.attributes[k]?.toString(Charsets.UTF_8) ?: ""
                answer(mapOf(
                    "name" to attr("name").ifEmpty { s.serviceName },
                    "host" to (ip.hostAddress ?: return),
                    "port" to s.port,
                    "fw" to attr("fw"),
                ))
                nsd.unregisterServiceInfoCallback(this)
            }
        })
    }
}
