package com.recitequran.app

import android.app.KeyguardManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.util.Log
import android.view.WindowManager
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import androidx.core.content.ContextCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import com.cloudwebrtc.webrtc.FlutterWebRTCPlugin
import com.cloudwebrtc.webrtc.audio.AudioSwitchManager
import com.ryanheise.audioservice.AudioServiceActivity
import com.ryanheise.audioservice.AudioServicePlugin
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.plugin.common.MethodChannel

class MainActivity : AudioServiceActivity() {
    private val CHANNEL = "com.recitequran.app/playstore"
    private val MAGLIS_SERVICE_CHANNEL = "com.recitequran.app/maglis_service"
    private val LIFECYCLE_CHANNEL = "com.recitequran.app/audio_lifecycle"

    private var isScreenOff = false

    private val screenReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            when (intent?.action) {
                Intent.ACTION_SCREEN_OFF -> isScreenOff = true
                Intent.ACTION_SCREEN_ON, Intent.ACTION_USER_PRESENT -> isScreenOff = false
            }
        }
    }

    /** The main engine needs Android 8. Later versions get nothing here, so they always use it. */
    override fun getDartEntrypointArgs(): List<String>? =
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) listOf("no-main-engine") else null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        MaglisReminder.hide(this) // Left over if Android ended the app during a meeting.
        // The screen never turns off by itself while the app is open.
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)

        WindowCompat.setDecorFitsSystemWindows(window, false)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            window.attributes.layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            @Suppress("DEPRECATION")
            window.attributes.layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
        }

        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_OFF)
            addAction(Intent.ACTION_SCREEN_ON)
            addAction(Intent.ACTION_USER_PRESENT)
        }
        ContextCompat.registerReceiver(this, screenReceiver, filter, ContextCompat.RECEIVER_NOT_EXPORTED)
    }

    /** Full screen from the splash on: Dart asks for it too, but only once it runs. */
    private fun hideSystemBars() {
        WindowCompat.getInsetsController(window, window.decorView).apply {
            systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            hide(WindowInsetsCompat.Type.systemBars())
        }
    }

    override fun onPostResume() {
        super.onPostResume() // Until Dart runs, Flutter sets its default here: bars shown.
        hideSystemBars()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) hideSystemBars() // Back from a permission question or the notifications.
    }

    /** So that the phone does not fall asleep between two ayahs when its screen is off. */
    private val awake by lazy {
        (getSystemService(Context.POWER_SERVICE) as PowerManager)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "natlu:recitation")
            .apply { setReferenceCounted(false) }
    }

    override fun onDestroy() {
        voiceHandler.removeCallbacksAndMessages(null)
        bgExecutor.shutdownNow()
        if (awake.isHeld) awake.release()
        try {
            unregisterReceiver(screenReceiver)
        } catch (_: Exception) {}
        MaglisReminder.hide(this)
        super.onDestroy()
    }

    private var playstoreChannel: MethodChannel? = null
    private var lifecycleChannel: MethodChannel? = null
    private var maglisChannel: MethodChannel? = null

    /**
     * Reuse the single process-wide FlutterEngine across double-BACK relaunches.
     * Destroying and recreating the engine per Activity leaked ~100 MB (Primary's
     * native model plus Flutter's font/shader assets) on every reopen while Android
     * kept the process alive, and caused a 1.7 s reopen and detached-JNI warnings.
     */
    override fun provideFlutterEngine(context: Context): FlutterEngine? =
        FlutterEngineCache.getInstance().get(AudioServicePlugin.getFlutterEngineId())

    override fun shouldDestroyEngineWithHost(): Boolean = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        val engines = FlutterEngineCache.getInstance()
        val id = AudioServicePlugin.getFlutterEngineId()
        val isNewEngine = engines.get(id) !== flutterEngine
        if (isNewEngine) {
            // audio_service looks for the app's engine under this name. Without it, it
            // starts a second one, which runs the whole app again, unseen.
            engines.put(id, flutterEngine)
            super.configureFlutterEngine(flutterEngine)
        }

        channelOwners[flutterEngine] = this

        val playstore = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
        playstoreChannel = playstore
        playstore.setMethodCallHandler { call, result ->
            if (call.method == "isPlayStoreInstalled") {
                try {
                    bgExecutor.execute {
                        val isInstalled = isPackageInstalled("com.android.vending")
                        mainHandler.post {
                            result.success(isInstalled)
                        }
                    }
                } catch (_: RejectedExecutionException) {
                    result.success(false)
                }
            } else {
                result.notImplemented()
            }
        }

        val lifecycle = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, LIFECYCLE_CHANNEL)
        lifecycleChannel = lifecycle
        lifecycle.setMethodCallHandler { call, result ->
            if (call.method == "isScreenOffOrLocked") {
                val powerManager = getSystemService(Context.POWER_SERVICE) as? PowerManager
                val keyguardManager = getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager
                val isInteractive = powerManager?.isInteractive ?: true
                val isLocked = keyguardManager?.isKeyguardLocked ?: false
                result.success((!isInteractive) || isLocked || isScreenOff)
            } else if (call.method == "reciting") {
                // Asked for again with every ayah, and longer than any of them takes.
                if (call.arguments == true) awake.acquire(20 * 60 * 1000L)
                else if (awake.isHeld) awake.release()
                result.success(null)
            } else {
                result.notImplemented()
            }
        }

        val maglis = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, MAGLIS_SERVICE_CHANNEL)
        maglisChannel = maglis
        MaglisReminder.onLeave = { maglis.invokeMethod("leave", null) }
        maglis.setMethodCallHandler { call, result ->
            when (call.method) {
                "showReminder" -> {
                    MaglisReminder.show(
                        this,
                        call.argument<String>("channel")!!,
                        call.argument<String>("title")!!,
                        call.argument<String>("text")!!,
                        call.argument<String>("leave")!!
                    )
                    result.success(null)
                }
                "hideReminder" -> {
                    MaglisReminder.hide(this)
                    result.success(null)
                }
                "startService" -> {
                    // TODO(playstore-fgs): Temporarily no-op while FOREGROUND_SERVICE_MICROPHONE is disabled.
                    // val intent = Intent(this, MaglisCallService::class.java).apply {
                    //     action = MaglisCallService.ACTION_START
                    // }
                    // if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    //     startForegroundService(intent)
                    // } else {
                    //     startService(intent)
                    // }
                    result.success(true)
                }
                "stopService" -> {
                    // TODO(playstore-fgs): Temporarily no-op while FOREGROUND_SERVICE_MICROPHONE is disabled.
                    // stopService(Intent(this, MaglisCallService::class.java))
                    result.success(true)
                }
                "setEarpiece" -> {
                    sendVoiceToEarpiece(call.arguments == true)
                    result.success(null)
                }
                "resetAudioToNormal" -> {
                    try {
                        AudioSwitchManager.instance?.stop()
                    } catch (_: Throwable) {
                    }
                    // AudioSwitchManager.stop() posts deactivate() to the main looper queue;
                    // posting our hardware reset immediately after ensures sequential execution.
                    // Use mainHandler (never cleared by voiceHandler.removeCallbacksAndMessages).
                    mainHandler.post {
                        try {
                            val am = getSystemService(Context.AUDIO_SERVICE) as? AudioManager
                            if (am != null) {
                                @Suppress("DEPRECATION")
                                am.isSpeakerphoneOn = false
                                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                                    try {
                                        am.clearCommunicationDevice()
                                    } catch (_: Throwable) {
                                    }
                                }
                                try {
                                    @Suppress("DEPRECATION")
                                    if (am.isBluetoothScoOn) {
                                        am.stopBluetoothSco()
                                        am.isBluetoothScoOn = false
                                    }
                                } catch (_: Throwable) {
                                }
                                am.mode = AudioManager.MODE_NORMAL
                            }
                        } catch (_: Throwable) {
                        }
                        result.success(true)
                    }
                }
                else -> {
                    result.notImplemented()
                }
            }
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        // Only clear handlers if a newer MainActivity has not already taken over
        // the cached engine; never evict the cached engine while the process lives.
        if (channelOwners[flutterEngine] === this) {
            playstoreChannel?.setMethodCallHandler(null)
            lifecycleChannel?.setMethodCallHandler(null)
            maglisChannel?.setMethodCallHandler(null)
            channelOwners.remove(flutterEngine)
        }
        playstoreChannel = null
        lifecycleChannel = null
        maglisChannel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    companion object {
        private val channelOwners = java.util.WeakHashMap<FlutterEngine, MainActivity>()
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val voiceHandler = Handler(Looper.getMainLooper())
    private val bgExecutor = Executors.newSingleThreadExecutor()

    /**
     * The voices of a meeting play as media, for full volume and quality, and Android
     * plays media on the loudspeaker whatever its call settings say. Only the track
     * itself can be sent to the earpiece, and WebRTC keeps it private (proguard-rules.pro
     * keeps the names). Every new track starts on the loudspeaker.
     */
    private fun sendVoiceToEarpiece(on: Boolean) {
        voiceHandler.removeCallbacksAndMessages(null)
        val track = voiceTrack() ?: return
        val earpiece = (getSystemService(Context.AUDIO_SERVICE) as AudioManager)
            .getDevices(AudioManager.GET_DEVICES_OUTPUTS)
            .firstOrNull { on && it.type == AudioDeviceInfo.TYPE_BUILTIN_EARPIECE }
        track.setPreferredDevice(earpiece)
        if (earpiece != null) moveVoice(track, earpiece, 5)
    }

    /**
     * Android moves the sound only when something starts to play, and not while what
     * was playing before the choice is still going out. So start a moment of silence
     * once that is over.
     */
    private fun moveVoice(track: AudioTrack, to: AudioDeviceInfo, tries: Int) {
        voiceHandler.postDelayed({
            if (tries > 0 && track.routedDevice?.id != to.id) {
                playSilence(to)
                moveVoice(track, to, tries - 1)
            }
        }, 400)
    }

    private fun playSilence(on: AudioDeviceInfo) {
        try {
            val silence = AudioTrack(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                    .build(),
                AudioFormat.Builder()
                    .setSampleRate(48000)
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                    .build(),
                9600, AudioTrack.MODE_STATIC, AudioManager.AUDIO_SESSION_ID_GENERATE
            )
            silence.write(ByteArray(9600), 0, 9600)
            silence.setPreferredDevice(on)
            silence.play()
            // Use mainHandler so sendVoiceToEarpiece/onDestroy never skip release().
            mainHandler.postDelayed({ silence.release() }, 300)
        } catch (e: Exception) {
            Log.w("Maglis", "Earpiece: $e")
        }
    }

    private fun voiceTrack(): AudioTrack? = try {
        val module = FlutterWebRTCPlugin::class.java.getMethod("getAudioDeviceModule")
            .invoke(FlutterWebRTCPlugin.sharedSingleton)!!
        val output = module.javaClass.getField("audioOutput").get(module)!!
        output.javaClass.getDeclaredField("audioTrack")
            .apply { isAccessible = true }
            .get(output) as AudioTrack?
    } catch (e: Exception) {
        Log.w("Maglis", "Earpiece: $e")
        null
    }

    private fun isPackageInstalled(packageName: String): Boolean {
        return try {
            packageManager.getPackageInfo(packageName, 0)
            
            // Validate that the app was actually installed by Google Play Store.
            // Sideloaded apps or alternative stores (like MicroG environments) 
            // will crash or fail if Play Core APIs are invoked.
            val installer = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                packageManager.getInstallSourceInfo(context.packageName).installingPackageName
            } else {
                @Suppress("DEPRECATION")
                packageManager.getInstallerPackageName(context.packageName)
            }
            
            installer == packageName
        } catch (e: Exception) {
            false
        }
    }
}
