package com.locallink.locallink

import android.annotation.SuppressLint
import android.content.Context
import android.media.AudioAttributes
import android.media.AudioDeviceInfo
import android.media.AudioFocusRequest
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.AudioTrack
import android.media.MediaRecorder
import android.media.audiofx.AcousticEchoCanceler
import android.media.audiofx.AutomaticGainControl
import android.media.audiofx.NoiseSuppressor
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.Process
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit

/**
 * Minimal full-duplex voice engine for offline LAN calls.
 *
 * - Captures 16 kHz mono PCM16 from the VOICE_COMMUNICATION source
 *   (hardware echo cancellation / noise suppression when available).
 * - Plays received PCM16 through a USAGE_VOICE_COMMUNICATION AudioTrack,
 *   so it follows phone-call routing (earpiece / speaker / Bluetooth).
 * - Mic frames are streamed to Dart via an EventChannel; Dart sends them
 *   over the already-working LocalLink WebSocket connection.
 */
class VoiceEngine(context: Context) : EventChannel.StreamHandler {
    companion object {
        const val SAMPLE_RATE = 16000
        const val FRAME_SAMPLES = 320 // 20 ms
        const val MAX_QUEUED_FRAMES = 15 // ~300 ms max playback latency
    }

    private val audioManager =
        context.applicationContext.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private val mainHandler = Handler(Looper.getMainLooper())
    private val playQueue = LinkedBlockingQueue<ByteArray>()

    private var record: AudioRecord? = null
    private var track: AudioTrack? = null
    private var aec: AcousticEchoCanceler? = null
    private var ns: NoiseSuppressor? = null
    private var agc: AutomaticGainControl? = null
    private var captureThread: Thread? = null
    private var playbackThread: Thread? = null
    private var focusRequest: AudioFocusRequest? = null
    private var eventSink: EventChannel.EventSink? = null

    @Volatile private var running = false
    @Volatile private var muted = false

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "start" -> {
                val route = call.argument<String>("route") ?: "speaker"
                try {
                    start(route)
                    result.success(true)
                } catch (e: Exception) {
                    stop()
                    result.error("VOICE_START", e.message ?: e.toString(), null)
                }
            }
            "stop" -> {
                stop()
                result.success(true)
            }
            "play" -> {
                val pcm = call.argument<ByteArray>("pcm")
                if (pcm != null && running) enqueue(pcm)
                result.success(null)
            }
            "setRoute" -> {
                applyRoute(call.argument<String>("route") ?: "speaker")
                result.success(true)
            }
            "setMuted" -> {
                muted = call.argument<Boolean>("muted") ?: false
                result.success(true)
            }
            "requestMicPermission" -> {
                // Android mic permission is requested from Dart (permission_handler).
                result.success(true)
            }
            else -> result.notImplemented()
        }
    }

    @SuppressLint("MissingPermission")
    private fun start(route: String) {
        if (running) {
            applyRoute(route)
            return
        }

        requestFocus()
        audioManager.mode = AudioManager.MODE_IN_COMMUNICATION

        val minRec = AudioRecord.getMinBufferSize(
            SAMPLE_RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT
        )
        if (minRec <= 0) throw IllegalStateException("Microphone format not supported")

        val rec = AudioRecord(
            MediaRecorder.AudioSource.VOICE_COMMUNICATION,
            SAMPLE_RATE,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT,
            maxOf(minRec, FRAME_SAMPLES * 2 * 4)
        )
        if (rec.state != AudioRecord.STATE_INITIALIZED) {
            rec.release()
            throw IllegalStateException("Microphone unavailable (permission denied or in use)")
        }

        val sessionId = rec.audioSessionId
        try {
            if (AcousticEchoCanceler.isAvailable()) {
                aec = AcousticEchoCanceler.create(sessionId)?.also { it.enabled = true }
            }
            if (NoiseSuppressor.isAvailable()) {
                ns = NoiseSuppressor.create(sessionId)?.also { it.enabled = true }
            }
            if (AutomaticGainControl.isAvailable()) {
                agc = AutomaticGainControl.create(sessionId)?.also { it.enabled = true }
            }
        } catch (_: Exception) {
            // Effects are optional; VOICE_COMMUNICATION already applies device processing.
        }

        val minPlay = AudioTrack.getMinBufferSize(
            SAMPLE_RATE, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT
        )
        val trk = AudioTrack.Builder()
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                    .build()
            )
            .setAudioFormat(
                AudioFormat.Builder()
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setSampleRate(SAMPLE_RATE)
                    .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                    .build()
            )
            .setBufferSizeInBytes(maxOf(minPlay, FRAME_SAMPLES * 2 * 4))
            .setTransferMode(AudioTrack.MODE_STREAM)
            .build()
        if (trk.state != AudioTrack.STATE_INITIALIZED) {
            trk.release()
            rec.release()
            throw IllegalStateException("Speaker output unavailable")
        }

        record = rec
        track = trk
        playQueue.clear()
        muted = false
        running = true

        applyRoute(route)
        rec.startRecording()
        trk.play()

        captureThread = Thread({ captureLoop(rec) }, "LocalLinkMic").also { it.start() }
        playbackThread = Thread({ playbackLoop(trk) }, "LocalLinkSpeaker").also { it.start() }
    }

    private fun captureLoop(rec: AudioRecord) {
        Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_AUDIO)
        val buf = ByteArray(FRAME_SAMPLES * 2)
        while (running) {
            val n = try {
                rec.read(buf, 0, buf.size)
            } catch (_: Exception) {
                -1
            }
            if (!running) break
            if (n <= 0) {
                try {
                    Thread.sleep(5)
                } catch (_: InterruptedException) {
                    break
                }
                continue
            }
            if (muted) continue
            val frame = buf.copyOf(n)
            mainHandler.post { eventSink?.success(frame) }
        }
    }

    private fun playbackLoop(trk: AudioTrack) {
        Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_AUDIO)
        while (running) {
            val data = try {
                playQueue.poll(100, TimeUnit.MILLISECONDS)
            } catch (_: InterruptedException) {
                null
            } ?: continue
            try {
                trk.write(data, 0, data.size)
            } catch (_: Exception) {
            }
        }
    }

    private fun enqueue(pcm: ByteArray) {
        playQueue.offer(pcm)
        while (playQueue.size > MAX_QUEUED_FRAMES) {
            playQueue.poll()
        }
    }

    @Suppress("DEPRECATION")
    private fun applyRoute(route: String) {
        try {
            if (Build.VERSION.SDK_INT >= 31) {
                val devices = audioManager.availableCommunicationDevices
                val target: AudioDeviceInfo? = when (route) {
                    "speaker" -> devices.firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER }
                    "bluetooth" -> devices.firstOrNull {
                        it.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO ||
                            it.type == AudioDeviceInfo.TYPE_BLE_HEADSET
                    } ?: devices.firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER }
                    else -> devices.firstOrNull {
                        it.type == AudioDeviceInfo.TYPE_WIRED_HEADSET ||
                            it.type == AudioDeviceInfo.TYPE_USB_HEADSET
                    } ?: devices.firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_EARPIECE }
                }
                if (target != null) {
                    audioManager.setCommunicationDevice(target)
                } else {
                    audioManager.clearCommunicationDevice()
                }
            } else {
                when (route) {
                    "speaker" -> {
                        audioManager.stopBluetoothSco()
                        audioManager.isBluetoothScoOn = false
                        audioManager.isSpeakerphoneOn = true
                    }
                    "bluetooth" -> {
                        audioManager.isSpeakerphoneOn = false
                        audioManager.startBluetoothSco()
                        audioManager.isBluetoothScoOn = true
                    }
                    else -> {
                        audioManager.stopBluetoothSco()
                        audioManager.isBluetoothScoOn = false
                        audioManager.isSpeakerphoneOn = false
                    }
                }
            }
        } catch (_: Exception) {
        }
    }

    @Suppress("DEPRECATION")
    private fun requestFocus() {
        try {
            if (Build.VERSION.SDK_INT >= 26) {
                val req = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
                    .setAudioAttributes(
                        AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                            .build()
                    )
                    .build()
                focusRequest = req
                audioManager.requestAudioFocus(req)
            } else {
                audioManager.requestAudioFocus(
                    null,
                    AudioManager.STREAM_VOICE_CALL,
                    AudioManager.AUDIOFOCUS_GAIN_TRANSIENT
                )
            }
        } catch (_: Exception) {
        }
    }

    @Suppress("DEPRECATION")
    private fun abandonFocus() {
        try {
            if (Build.VERSION.SDK_INT >= 26) {
                focusRequest?.let { audioManager.abandonAudioFocusRequest(it) }
                focusRequest = null
            } else {
                audioManager.abandonAudioFocus(null)
            }
        } catch (_: Exception) {
        }
    }

    @Suppress("DEPRECATION")
    fun stop() {
        val wasActive = running || record != null || track != null
        running = false

        try {
            record?.stop()
        } catch (_: Exception) {
        }
        try {
            captureThread?.join(500)
        } catch (_: InterruptedException) {
        }
        try {
            playbackThread?.join(500)
        } catch (_: InterruptedException) {
        }
        captureThread = null
        playbackThread = null

        try {
            record?.release()
        } catch (_: Exception) {
        }
        record = null

        try {
            aec?.release()
            ns?.release()
            agc?.release()
        } catch (_: Exception) {
        }
        aec = null
        ns = null
        agc = null

        try {
            track?.pause()
            track?.flush()
            track?.release()
        } catch (_: Exception) {
        }
        track = null
        playQueue.clear()

        if (!wasActive) return
        try {
            if (Build.VERSION.SDK_INT >= 31) {
                audioManager.clearCommunicationDevice()
            } else {
                audioManager.stopBluetoothSco()
                audioManager.isBluetoothScoOn = false
                audioManager.isSpeakerphoneOn = false
            }
            audioManager.mode = AudioManager.MODE_NORMAL
        } catch (_: Exception) {
        }
        abandonFocus()
    }
}
