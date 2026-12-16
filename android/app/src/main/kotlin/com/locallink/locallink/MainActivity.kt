package com.locallink.locallink

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val networkChannelName = "com.locallink/network"
    private val voiceChannelName = "com.locallink/voice"
    private val voiceMicChannelName = "com.locallink/voice_mic"

    private var voiceEngine: VoiceEngine? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        val engine = VoiceEngine(this)
        voiceEngine = engine
        MethodChannel(messenger, voiceChannelName).setMethodCallHandler { call, result ->
            engine.handle(call, result)
        }
        EventChannel(messenger, voiceMicChannelName).setStreamHandler(engine)

        MethodChannel(messenger, networkChannelName)
            .setMethodCallHandler { call, result ->
                val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
                if (cm == null) {
                    result.success(false)
                    return@setMethodCallHandler
                }

                when (call.method) {
                    "bindToWifi" -> {
                        val wifiNetwork = findWifiNetwork(cm)
                        if (wifiNetwork != null) {
                            val bound = cm.bindProcessToNetwork(wifiNetwork)
                            result.success(bound)
                        } else {
                            result.success(false)
                        }
                    }
                    "unbindWifi" -> {
                        cm.bindProcessToNetwork(null)
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onDestroy() {
        voiceEngine?.stop()
        super.onDestroy()
    }

    @Suppress("DEPRECATION")
    private fun findWifiNetwork(cm: ConnectivityManager): Network? {
        for (network in cm.allNetworks) {
            val caps = cm.getNetworkCapabilities(network) ?: continue
            if (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) {
                return network
            }
        }
        return null
    }
}
