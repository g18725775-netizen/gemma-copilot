package com.gemmakitt.butler

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.os.BatteryManager
import android.os.Build
import android.net.Uri
import android.telecom.TelecomManager
import android.telephony.SmsManager
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        // Keep the screen awake while Copilot is open in the foreground
        // (automatically released when the app is closed or backgrounded).
        window.addFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        // On-device diagnostic: can this process read the Vosk model assets?
        Thread {
            try {
                val s = assets.open("model-small-en-us-0.15/uuid").bufferedReader().use { it.readLine() }
                io.flutter.Log.i("KITT", "vosk asset uuid OK: $s")
            } catch (e: Exception) {
                io.flutter.Log.e("KITT", "vosk asset test failed: $e")
            }
        }.start()

        EventChannel(messenger, "kitt/voice").setStreamHandler(VoiceBus)
        EventChannel(messenger, "kitt/notifications").setStreamHandler(NotificationBus)

        MethodChannel(messenger, "kitt/tts").setMethodCallHandler { call, result ->
            when (call.method) {
                "speak" -> {
                    Tts.speak(applicationContext, call.argument<String>("text") ?: "")
                    result.success(true)
                }
                "stop" -> {
                    Tts.stop(applicationContext)
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(messenger, "kitt/device").setMethodCallHandler { call, result ->
            handleDeviceMethod(call.method, call.arguments, result)
        }
    }

    private fun handleDeviceMethod(
        method: String,
        arguments: Any?,
        result: io.flutter.plugin.common.MethodChannel.Result,
    ) {
        val args = arguments as? Map<String, Any?> ?: emptyMap()
        try {
            when (method) {
                "startVoice" -> {
                    val intent = Intent(this, WakeWordService::class.java).apply {
                        putExtra("wakeWord", args["wakeWord"] as? String ?: "copilot")
                        putExtra("preferWired", args["preferWired"] as? Boolean ?: true)
                    }
                    ContextCompat.startForegroundService(this, intent)
                    result.success(true)
                }
                "stopVoice" -> {
                    stopService(Intent(this, WakeWordService::class.java))
                    result.success(true)
                }
                "isVoiceRunning" -> result.success(WakeWordService.instance?.running == true)
                "captureCommand" -> {
                    val timeoutMs = (args["initialTimeoutMs"] as? Number)?.toLong()
                        ?: WakeWordService.COMMAND_INITIAL_TIMEOUT_MS
                    val followUp = args["followUp"] as? Boolean ?: false
                    WakeWordService.instance?.beginCommandCapture(timeoutMs, followUp)
                        ?: result.error("no_service", "voice service not running", null)
                            .let { return }
                    result.success(true)
                }
                "setMicMuted" -> {
                    WakeWordService.instance?.micMuted = args["muted"] as? Boolean ?: false
                    result.success(true)
                }
                "updateStatus" -> {
                    val title = args["title"] as? String ?: "Copilot"
                    val text = args["text"] as? String ?: ""
                    WakeWordService.instance?.updateStatusNotification(title, text)
                    result.success(true)
                }
                "requestPermissions" -> {
                    requestButlerPermissions()
                    result.success(true)
                }
                "deviceInfo" -> result.success(
                    mapOf(
                        "manufacturer" to Build.MANUFACTURER,
                        "model" to Build.MODEL,
                        "sdkInt" to Build.VERSION.SDK_INT,
                        "release" to Build.VERSION.RELEASE,
                    )
                )
                "openNotificationListenerSettings" -> {
                    startActivity(
                        Intent(android.provider.Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS)
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    )
                    result.success(true)
                }
                "requestIgnoreBatteryOptimizations" -> {
                    val pm = getSystemService(Context.POWER_SERVICE) as android.os.PowerManager
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M &&
                        !pm.isIgnoringBatteryOptimizations(packageName)
                    ) {
                        val intent = Intent(
                            android.provider.Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                            Uri.parse("package:$packageName"),
                        ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        startActivity(intent)
                    }
                    result.success(true)
                }
                "notificationAccessEnabled" -> {
                    val enabled = androidx.core.app.NotificationManagerCompat
                        .getEnabledListenerPackages(this)
                        .contains(packageName)
                    result.success(enabled)
                }
                "smsList" -> result.success(SmsBridge.list(this, args["query"] as? String ?: ""))
                "smsSend" -> result.success(SmsBridge.send(this, args["to"] as String, args["body"] as String))
                "contactsFind" -> result.success(ContactsBridge.find(this, args["name"] as String))
                "dial" -> result.success(
                    TelephonyBridge.dial(
                        this,
                        args["number"] as String,
                        args["speakerphone"] as? Boolean ?: false,
                    )
                )
                "navigateTo" -> result.success(
                    DrivingBridge.navigateTo(this, args["destination"] as? String ?: "")
                )
                "mediaControl" -> result.success(
                    DrivingBridge.mediaControl(this, args["action"] as? String ?: "")
                )
                "currentTime" -> result.success(DrivingBridge.currentTime())
                "setSpeakerphone" -> result.success(
                    DrivingBridge.setSpeakerphone(this, args["enabled"] as? Boolean ?: true)
                )
                "pauseMediaForCopilot" -> {
                    AudioFocusHelper.acquire(this)
                    result.success(true)
                }
                "resumeMediaAfterCopilot" -> {
                    val forceCancel = args["cancelResume"] as? Boolean ?: false
                    AudioFocusHelper.release(this, cancelResume = forceCancel)
                    result.success(true)
                }
                "cancelMediaAutoResume" -> {
                    AudioFocusHelper.cancelResume()
                    result.success(true)
                }
                "markMediaToResume" -> {
                    AudioFocusHelper.markShouldResume()
                    result.success(true)
                }
                "launchApp" -> result.success(TelephonyBridge.launchApp(this, args["package"] as String))
                "closeApp" -> result.success(TelephonyBridge.closeApp(this, args["package"] as String))
                "getFavoriteApps" -> result.success(TelephonyBridge.getFavoriteApps(this))
                "saveFavoriteApps" -> {
                    @Suppress("UNCHECKED_CAST")
                    val map = args["favorites"] as? Map<String, String> ?: emptyMap()
                    result.success(TelephonyBridge.saveFavoriteApps(this, map))
                }
                "taskerRun" -> {
                    val task = args["task"] as? String ?: ""
                    val p1 = args["param1"] as? String ?: ""
                    val p2 = args["param2"] as? String ?: ""
                    result.success(TaskerBridge.runTask(this, task, p1, p2))
                }
                "answerCall" -> result.success(
                    TelephonyBridge.answerCall(this, args["speakerphone"] as? Boolean ?: false)
                )
                "battery" -> result.success(TelephonyBridge.battery(this))
                else -> result.notImplemented()
            }
        } catch (e: SecurityException) {
            result.success(mapOf("ok" to false, "error" to "permission missing: ${e.message}"))
        } catch (e: Exception) {
            result.success(mapOf("ok" to false, "error" to e.message))
        }
    }

    private fun requestButlerPermissions() {
        val wanted = mutableListOf(
            Manifest.permission.RECORD_AUDIO,
            Manifest.permission.SEND_SMS,
            Manifest.permission.READ_SMS,
            Manifest.permission.READ_CONTACTS,
            Manifest.permission.CALL_PHONE,
        )
        if (Build.VERSION.SDK_INT >= 33) {
            wanted.add(Manifest.permission.POST_NOTIFICATIONS)
        }
        if (Build.VERSION.SDK_INT >= 31) {
            wanted.add(Manifest.permission.BLUETOOTH_CONNECT)
        }
        if (Build.VERSION.SDK_INT >= 26) {
            wanted.add(Manifest.permission.ANSWER_PHONE_CALLS)
        }
        val missing = wanted.filter {
            ContextCompat.checkSelfPermission(this, it) != PackageManager.PERMISSION_GRANTED
        }
        if (missing.isNotEmpty()) {
            requestPermissions(missing.toTypedArray(), 4711)
        }
    }
}

/// Shared buses so background services can push events into Flutter without
/// holding engine references. EventSink.success must run on the platform
/// main thread, so every push is posted there.
object VoiceBus : EventChannel.StreamHandler {
    private var sink: io.flutter.plugin.common.EventChannel.EventSink? = null
    private val main = android.os.Handler(android.os.Looper.getMainLooper())

    fun push(event: Map<String, Any?>) {
        io.flutter.Log.i("VoiceBus", event.toString())
        main.post {
            val s = sink ?: return@post
            try {
                s.success(event)
            } catch (_: Exception) {
                sink = null
            }
        }
    }

    override fun onListen(arguments: Any?, events: io.flutter.plugin.common.EventChannel.EventSink) {
        // Always the newest engine wins.
        sink = events
    }

    override fun onCancel(arguments: Any?) {
        // Deliberately NOT nulled: activity recreation restarts the Flutter
        // engine inside the same process, and the dying engine's onCancel
        // can arrive after the new engine's onListen — nulling here would
        // detach the live listener and drop every event silently. Stale
        // sinks are dropped at push time instead.
    }
}

object NotificationBus : EventChannel.StreamHandler {
    private var sink: io.flutter.plugin.common.EventChannel.EventSink? = null
    private val main = android.os.Handler(android.os.Looper.getMainLooper())

    fun push(event: Map<String, Any?>) {
        main.post {
            val s = sink ?: return@post
            try {
                s.success(event)
            } catch (_: Exception) {
                sink = null
            }
        }
    }

    override fun onListen(arguments: Any?, events: io.flutter.plugin.common.EventChannel.EventSink) {
        sink = events
    }

    override fun onCancel(arguments: Any?) {
        // See VoiceBus.onCancel.
    }
}

object Tts {
    private var tts: android.speech.tts.TextToSpeech? = null
    @Volatile
    private var ready = false
    private val pendingQueue = java.util.concurrent.ConcurrentLinkedQueue<String>()
    private val activeUtterances = java.util.concurrent.atomic.AtomicInteger(0)

    fun speak(context: Context, text: String) {
        if (text.isBlank()) {
            if (activeUtterances.get() <= 0) {
                WakeWordService.instance?.micMuted = false
            }
            return
        }
        val engine = tts ?: android.speech.tts.TextToSpeech(context.applicationContext) { status ->
            ready = status == android.speech.tts.TextToSpeech.SUCCESS
            if (ready) {
                while (true) {
                    val next = pendingQueue.poll() ?: break
                    enqueue(next)
                }
            } else {
                pendingQueue.clear()
                activeUtterances.set(0)
                WakeWordService.instance?.micMuted = false
                VoiceBus.push(mapOf("event" to "ttsDone", "ok" to false))
            }
        }.also {
            tts = it
            it.setOnUtteranceProgressListener(object : android.speech.tts.UtteranceProgressListener() {
                override fun onDone(utteranceId: String?) = finishUtterance(utteranceId, true)
                override fun onError(utteranceId: String?) = finishUtterance(utteranceId, false)
                override fun onStart(utteranceId: String?) {}
            })
        }
        if (ready) {
            engine.setSpeechRate(1.08f)
            enqueue(text)
        } else {
            pendingQueue.add(text)
        }
    }

    private fun enqueue(text: String) {
        val engine = tts ?: return
        val id = "copilot_${System.currentTimeMillis()}_${activeUtterances.incrementAndGet()}"
        WakeWordService.instance?.micMuted = true
        engine.speak(
            text,
            android.speech.tts.TextToSpeech.QUEUE_ADD,
            null,
            id,
        )
    }

    private fun finishUtterance(utteranceId: String?, ok: Boolean) {
        val remaining = activeUtterances.decrementAndGet().coerceAtLeast(0)
        if (remaining == 0 && pendingQueue.isEmpty()) {
            // Leave a 450 ms acoustic tail guard so the final TTS syllable
            // cannot echo back into Silero VAD / KWS when the follow-up window opens.
            WakeWordService.instance?.muteFor(450L)
            WakeWordService.instance?.micMuted = false
            VoiceBus.push(mapOf("event" to "ttsDone", "id" to (utteranceId ?: ""), "ok" to ok))
        }
    }

    fun stop(context: Context) {
        pendingQueue.clear()
        activeUtterances.set(0)
        tts?.stop()
        WakeWordService.instance?.micMuted = false
    }
}

object SmsBridge {
    fun list(context: Context, query: String): List<Map<String, String>> {
        if (ContextCompat.checkSelfPermission(context, Manifest.permission.READ_SMS)
            != PackageManager.PERMISSION_GRANTED) {
            return listOf(mapOf("error" to "READ_SMS permission not granted"))
        }
        val out = mutableListOf<Map<String, String>>()
        val cursor = context.contentResolver.query(
            android.net.Uri.parse("content://sms/inbox"),
            arrayOf("address", "body", "date"),
            if (query.isBlank()) null else "address LIKE ? OR body LIKE ?",
            if (query.isBlank()) null else arrayOf("%$query%", "%$query%"),
            "date DESC",
        ) ?: return out
        cursor.use {
            while (it.moveToNext() && out.size < 20) {
                out.add(
                    mapOf(
                        "from" to (it.getString(0) ?: ""),
                        "body" to (it.getString(1) ?: ""),
                        "date" to (it.getString(2) ?: ""),
                    )
                )
            }
        }
        return out
    }

    fun send(context: Context, to: String, body: String): Map<String, Any?> {
        if (ContextCompat.checkSelfPermission(context, Manifest.permission.SEND_SMS)
            != PackageManager.PERMISSION_GRANTED) {
            return mapOf("ok" to false, "error" to "SEND_SMS permission not granted")
        }
        SmsManager.getDefault().sendTextMessage(to, null, body, null, null)
        return mapOf("ok" to true, "sent to" to to)
    }
}

object ContactsBridge {
    fun find(context: Context, name: String): List<Map<String, String>> {
        if (ContextCompat.checkSelfPermission(context, Manifest.permission.READ_CONTACTS)
            != PackageManager.PERMISSION_GRANTED) {
            return listOf(mapOf("error" to "READ_CONTACTS permission not granted"))
        }
        val out = mutableListOf<Map<String, String>>()
        val cursor = context.contentResolver.query(
            android.provider.ContactsContract.CommonDataKinds.Phone.CONTENT_URI,
            arrayOf(
                android.provider.ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME,
                android.provider.ContactsContract.CommonDataKinds.Phone.NUMBER,
            ),
            "${android.provider.ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME} LIKE ?",
            arrayOf("%$name%"),
            null,
        ) ?: return out
        cursor.use {
            while (it.moveToNext() && out.size < 10) {
                out.add(mapOf("name" to (it.getString(0) ?: ""), "number" to (it.getString(1) ?: "")))
            }
        }
        return out
    }
}

object TelephonyBridge {
    fun launchApp(context: Context, target: String): Map<String, Any?> {
        val trimmed = target.trim().lowercase()
        val pm = context.packageManager

        // 0. Check optional user-editable favorite_apps.json & strict resolver first
        val resolved = resolvePackage(context, target)
        if (resolved != null) {
            val intent = pm.getLaunchIntentForPackage(resolved)
            if (intent != null) {
                intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                context.startActivity(intent)
                return mapOf("ok" to true, "package" to resolved)
            }
        }

        // 1. Check web/system-intent fallbacks when no matching app is installed
        when (trimmed) {
            "maps", "map", "google map", "google maps", "navigation" -> {
                val mapsIntent = pm.getLaunchIntentForPackage("com.google.android.apps.maps")
                if (mapsIntent != null) {
                    mapsIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    context.startActivity(mapsIntent)
                    return mapOf("ok" to true, "package" to "com.google.android.apps.maps")
                }
                // Fallback to web maps or geo intent
                val webIntent = Intent(Intent.ACTION_VIEW, Uri.parse("https://maps.google.com")).apply {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                context.startActivity(webIntent)
                return mapOf("ok" to true, "opened" to "web_maps")
            }
            "weather" -> {
                // Check common OEM weather apps (Samsung One UI, Google, Xiaomi)
                for (pkg in listOf(
                    "com.sec.android.daemonapp",
                    "com.google.android.apps.weather",
                    "com.miui.weather2",
                )) {
                    val weatherIntent = pm.getLaunchIntentForPackage(pkg)
                    if (weatherIntent != null) {
                        weatherIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        context.startActivity(weatherIntent)
                        return mapOf("ok" to true, "package" to pkg)
                    }
                }
                // Also trigger Tasker Weather task if configured
                TaskerBridge.runTask(context, "Weather", "current", "")
                val webIntent = Intent(Intent.ACTION_VIEW, Uri.parse("https://www.google.com/search?q=weather")).apply {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                context.startActivity(webIntent)
                return mapOf("ok" to true, "opened" to "web_weather")
            }
            "google", "search" -> {
                val webIntent = Intent(Intent.ACTION_VIEW, Uri.parse("https://www.google.com")).apply {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                context.startActivity(webIntent)
                return mapOf("ok" to true, "opened" to "google_search")
            }
            "chrome", "browser", "internet" -> {
                for (pkg in listOf("com.android.chrome", "com.sec.android.app.sbrowser")) {
                    val browserIntent = pm.getLaunchIntentForPackage(pkg)
                    if (browserIntent != null) {
                        browserIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        context.startActivity(browserIntent)
                        return mapOf("ok" to true, "package" to pkg)
                    }
                }
                val genericBrowser = Intent(Intent.ACTION_MAIN).apply {
                    addCategory(Intent.CATEGORY_APP_BROWSER)
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                if (genericBrowser.resolveActivity(pm) != null) {
                    context.startActivity(genericBrowser)
                    return mapOf("ok" to true, "opened" to "default_browser")
                }
            }
            "camera" -> {
                for (pkg in listOf(
                    "com.sec.android.app.camera",
                    "com.google.android.GoogleCamera",
                    "com.android.camera",
                )) {
                    val cameraIntent = pm.getLaunchIntentForPackage(pkg)
                    if (cameraIntent != null) {
                        cameraIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        context.startActivity(cameraIntent)
                        return mapOf("ok" to true, "package" to pkg)
                    }
                }
                val genericCam = Intent(android.provider.MediaStore.INTENT_ACTION_STILL_IMAGE_CAMERA)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                if (genericCam.resolveActivity(pm) != null) {
                    context.startActivity(genericCam)
                    return mapOf("ok" to true, "opened" to "default_camera")
                }
            }
            "settings" -> {
                val settingsIntent = Intent(android.provider.Settings.ACTION_SETTINGS)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                context.startActivity(settingsIntent)
                return mapOf("ok" to true, "opened" to "settings")
            }
            "clock", "alarm" -> {
                for (pkg in listOf(
                    "com.sec.android.app.clockpackage",
                    "com.google.android.deskclock",
                    "com.android.deskclock",
                )) {
                    val clockIntent = pm.getLaunchIntentForPackage(pkg)
                    if (clockIntent != null) {
                        clockIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        context.startActivity(clockIntent)
                        return mapOf("ok" to true, "package" to pkg)
                    }
                }
                val genericClock = Intent(android.provider.AlarmClock.ACTION_SHOW_ALARMS)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                if (genericClock.resolveActivity(pm) != null) {
                    context.startActivity(genericClock)
                    return mapOf("ok" to true, "opened" to "default_clock")
                }
            }
            "files", "file manager" -> {
                for (pkg in listOf(
                    "com.sec.android.app.myfiles",
                    "com.google.android.apps.nbu.files",
                    "com.cxinventor.file.explorer",
                    "com.mi.android.globalFileexplorer",
                )) {
                    val fileIntent = pm.getLaunchIntentForPackage(pkg)
                    if (fileIntent != null) {
                        fileIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        context.startActivity(fileIntent)
                        return mapOf("ok" to true, "package" to pkg)
                    }
                }
            }
            "spotify", "music" -> {
                for (pkg in listOf(
                    "com.spotify.music",
                    "com.google.android.apps.youtube.music",
                    "com.sec.android.app.music",
                )) {
                    val musicIntent = pm.getLaunchIntentForPackage(pkg)
                    if (musicIntent != null) {
                        musicIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        context.startActivity(musicIntent)
                        return mapOf("ok" to true, "package" to pkg)
                    }
                }
            }
            "youtube music", "yt music" -> {
                val ytIntent = pm.getLaunchIntentForPackage("com.google.android.apps.youtube.music")
                if (ytIntent != null) {
                    ytIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    context.startActivity(ytIntent)
                    return mapOf("ok" to true, "package" to "com.google.android.apps.youtube.music")
                }
            }
            "tasker" -> {
                val taskerIntent = pm.getLaunchIntentForPackage("net.dinglisch.android.taskerm")
                if (taskerIntent != null) {
                    taskerIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    context.startActivity(taskerIntent)
                    return mapOf("ok" to true, "package" to "net.dinglisch.android.taskerm")
                }
            }
        }

        // 2. Exact package lookup
        val directIntent = pm.getLaunchIntentForPackage(target)
        if (directIntent != null) {
            directIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            context.startActivity(directIntent)
            return mapOf("ok" to true, "package" to target)
        }

        // 3. Search installed apps by display label (case-insensitive fuzzy match)
        try {
            val installedApps = pm.getInstalledApplications(PackageManager.GET_META_DATA)
            for (app in installedApps) {
                val label = pm.getApplicationLabel(app).toString().lowercase()
                if (label.contains(trimmed) || (trimmed.length >= 3 && trimmed.contains(label))) {
                    val intent = pm.getLaunchIntentForPackage(app.packageName)
                    if (intent != null) {
                        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        context.startActivity(intent)
                        return mapOf("ok" to true, "package" to app.packageName, "label" to label)
                    }
                }
            }
        } catch (_: Exception) {}

        return mapOf("ok" to false, "error" to "no launch intent for $target")
    }

    fun getFavoriteApps(context: Context): Map<String, String> {
        val out = linkedMapOf<String, String>()
        try {
            val f = java.io.File(context.getExternalFilesDir(null), "favorite_apps.json")
            if (f.exists()) {
                val json = org.json.JSONObject(f.readText())
                val keys = json.keys()
                while (keys.hasNext()) {
                    val k = keys.next()
                    val v = json.optString(k, "").trim()
                    if (k.isNotBlank() && v.isNotBlank()) out[k.trim().lowercase()] = v
                }
            }
        } catch (_: Exception) {}
        return out
    }

    fun saveFavoriteApps(context: Context, favorites: Map<String, String>): Map<String, Any?> {
        return try {
            val dir = context.getExternalFilesDir(null)
            val f = java.io.File(dir, "favorite_apps.json")
            val json = org.json.JSONObject()
            for ((k, v) in favorites) {
                val nk = k.trim().lowercase()
                val nv = v.trim()
                if (nk.isNotEmpty() && nv.isNotEmpty()) json.put(nk, nv)
            }
            f.writeText(json.toString(2))
            mapOf("ok" to true, "count" to json.length())
        } catch (e: Exception) {
            mapOf("ok" to false, "error" to (e.message ?: "save failed"))
        }
    }

    /** Normalized edit distance for fuzzy/phonetic matching against app names. */
    private fun levenshtein(a: String, b: String): Int {
        if (a == b) return 0
        if (a.isEmpty()) return b.length
        if (b.isEmpty()) return a.length
        val prev = IntArray(b.length + 1) { it }
        val curr = IntArray(b.length + 1)
        for (i in a.indices) {
            curr[0] = i + 1
            for (j in b.indices) {
                val cost = if (a[i] == b[j]) 0 else 1
                curr[j + 1] = minOf(curr[j] + 1, prev[j + 1] + 1, prev[j] + cost)
            }
            System.arraycopy(curr, 0, prev, 0, prev.size)
        }
        return prev[b.length]
    }

    /** Compact phonetic skeleton so "spot defice" / "spot if i" maps near "spotify". */
    private fun phoneticKey(s: String): String {
        val clean = s.lowercase().replace(Regex("[^a-z]"), "")
        if (clean.isEmpty()) return ""
        return clean
            .replace("ph", "f")
            .replace("ck", "k")
            .replace("qu", "kw")
            .replace("y", "i")
            .replace("w", "v")
            .replace(Regex("[aeiou]"), "")
            .replace(Regex("(.)\\1+"), "$1")
    }

    /** Resolves a favorite alias, friendly app name, or package ID strictly with phonetic fuzzy fallback. */
    private fun resolvePackage(context: Context, target: String): String? {
        val trimmed = target.trim().lowercase().replace(Regex("\\s+"), " ")
        val pm = context.packageManager

        // 0. Check user-editable favorite_apps.json (exact then fuzzy)
        val favorites = getFavoriteApps(context)
        favorites[trimmed]?.let { pkg ->
            if (pm.getLaunchIntentForPackage(pkg) != null) return pkg
        }
        val targetPhon = phoneticKey(trimmed)
        if (favorites.isNotEmpty() && targetPhon.length >= 3) {
            for ((alias, pkg) in favorites) {
                if (pm.getLaunchIntentForPackage(pkg) == null) continue
                val d = levenshtein(trimmed, alias)
                val maxDist = if (alias.length <= 5) 1 else 2
                if (d <= maxDist || phoneticKey(alias) == targetPhon) return pkg
            }
        }

        // 1. Built-in favorite aliases (including common voice slips)
        val aliasCandidates: List<String> = when (trimmed) {
            "maps", "map", "google map", "google maps", "navigation" ->
                listOf("com.google.android.apps.maps")
            "waze", "ways", "wayze" ->
                listOf("com.waze")
            "weather" ->
                listOf("com.sec.android.daemonapp", "com.google.android.apps.weather", "com.miui.weather2")
            "chrome", "browser", "internet" ->
                listOf("com.android.chrome", "com.sec.android.app.sbrowser")
            "camera" ->
                listOf("com.sec.android.app.camera", "com.google.android.GoogleCamera", "com.android.camera")
            "settings" ->
                listOf("com.android.settings")
            "clock", "alarm" ->
                listOf("com.sec.android.app.clockpackage", "com.google.android.deskclock", "com.android.deskclock")
            "files", "file manager" ->
                listOf(
                    "com.sec.android.app.myfiles",
                    "com.google.android.apps.nbu.files",
                    "com.cxinventor.file.explorer",
                    "com.mi.android.globalFileexplorer",
                )
            "spotify", "spot if i", "spot a phi", "spot by", "spot defice", "music" ->
                listOf("com.spotify.music", "com.google.android.apps.youtube.music", "com.sec.android.app.music")
            "youtube music", "yt music" ->
                listOf("com.google.android.apps.youtube.music")
            "youtube" ->
                listOf("com.google.android.youtube")
            "messenger", "facebook messenger" ->
                listOf("com.facebook.orca")
            "viber" ->
                listOf("com.viber.voip")
            "whatsapp", "what's app" ->
                listOf("com.whatsapp")
            "tasker" ->
                listOf("net.dinglisch.android.taskerm")
            else -> emptyList()
        }
        for (pkg in aliasCandidates) {
            if (pm.getLaunchIntentForPackage(pkg) != null) return pkg
        }
        if (pm.getLaunchIntentForPackage(target) != null) return target

        // 2. Strict label matching: exact -> prefix/word-boundary -> phonetic fuzzy (Levenshtein)
        try {
            val installedApps = pm.getInstalledApplications(PackageManager.GET_META_DATA)
            var prefixMatch: String? = null
            var fuzzyMatch: String? = null
            var bestFuzzyDist = Int.MAX_VALUE
            val wordRegex = Regex("\\b${Regex.escape(trimmed)}\\b")
            for (app in installedApps) {
                if (pm.getLaunchIntentForPackage(app.packageName) == null) continue
                val label = pm.getApplicationLabel(app).toString().trim().lowercase()
                if (label == trimmed) return app.packageName
                if (prefixMatch == null && trimmed.length >= 3 && (label.startsWith(trimmed) || wordRegex.containsMatchIn(label))) {
                    prefixMatch = app.packageName
                }
                if (trimmed.length >= 4 && label.length >= 3) {
                    val d = levenshtein(trimmed, label)
                    val allowed = if (label.length <= 6) 2 else 3
                    if (d <= allowed && d < bestFuzzyDist) {
                        bestFuzzyDist = d
                        fuzzyMatch = app.packageName
                    } else if (fuzzyMatch == null && targetPhon.length >= 3 && phoneticKey(label) == targetPhon) {
                        fuzzyMatch = app.packageName
                        bestFuzzyDist = allowed
                    }
                }
            }
            if (prefixMatch != null) return prefixMatch
            if (fuzzyMatch != null) return fuzzyMatch
        } catch (_: Exception) {}
        return null
    }

    /**
     * Closes an app as cleanly as Android allows without root:
     * 1. Stop media playback if it's a music/media app (and cancel auto-resume).
     * 2. Return to the Home screen so the app moves to the background.
     * 3. Ask ActivityManager to kill its background process.
     */
    fun closeApp(context: Context, target: String): Map<String, Any?> {
        val pkg = resolvePackage(context, target)
            ?: return mapOf("ok" to false, "error" to "app not found: $target")

        val isMediaApp = pkg in setOf(
            "com.spotify.music",
            "com.google.android.apps.youtube.music",
            "com.sec.android.app.music",
            "com.google.android.youtube",
        )
        if (isMediaApp) {
            AudioFocusHelper.cancelResume()
            val am = context.getSystemService(Context.AUDIO_SERVICE) as android.media.AudioManager
            val now = android.os.SystemClock.uptimeMillis()
            am.dispatchMediaKeyEvent(
                android.view.KeyEvent(now, now, android.view.KeyEvent.ACTION_DOWN, android.view.KeyEvent.KEYCODE_MEDIA_PAUSE, 0)
            )
            am.dispatchMediaKeyEvent(
                android.view.KeyEvent(now, now, android.view.KeyEvent.ACTION_UP, android.view.KeyEvent.KEYCODE_MEDIA_PAUSE, 0)
            )
            am.dispatchMediaKeyEvent(
                android.view.KeyEvent(now, now, android.view.KeyEvent.ACTION_DOWN, android.view.KeyEvent.KEYCODE_MEDIA_STOP, 0)
            )
            am.dispatchMediaKeyEvent(
                android.view.KeyEvent(now, now, android.view.KeyEvent.ACTION_UP, android.view.KeyEvent.KEYCODE_MEDIA_STOP, 0)
            )
        }

        // Send user to Home so the target app is backgrounded and eligible to kill.
        try {
            val home = Intent(Intent.ACTION_MAIN).apply {
                addCategory(Intent.CATEGORY_HOME)
                flags = Intent.FLAG_ACTIVITY_NEW_TASK
            }
            context.startActivity(home)
        } catch (_: Exception) {}

        // Kill background process immediately after a brief delay so Home takes focus.
        try {
            val actMgr = context.getSystemService(Context.ACTIVITY_SERVICE) as android.app.ActivityManager
            android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({
                try {
                    actMgr.killBackgroundProcesses(pkg)
                } catch (_: Exception) {}
            }, 300L)
        } catch (_: Exception) {}

        return mapOf("ok" to true, "package" to pkg, "stoppedMedia" to isMediaApp)
    }

    fun dial(context: Context, number: String, speakerphone: Boolean = false): Map<String, Any?> {
        if (ContextCompat.checkSelfPermission(context, Manifest.permission.CALL_PHONE)
            != PackageManager.PERMISSION_GRANTED) {
            return mapOf("ok" to false, "error" to "CALL_PHONE permission not granted")
        }
        val intent = Intent(Intent.ACTION_CALL, android.net.Uri.parse("tel:$number"))
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        if (speakerphone) {
            intent.putExtra(TelecomManager.EXTRA_START_CALL_WITH_SPEAKERPHONE, true)
        }
        context.startActivity(intent)
        if (speakerphone) {
            DrivingBridge.setSpeakerphone(context, true)
        }
        return mapOf("ok" to true, "speakerphone" to speakerphone)
    }

    @Suppress("DEPRECATION")
    fun answerCall(context: Context, speakerphone: Boolean = false): Map<String, Any?> {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            ContextCompat.checkSelfPermission(context, Manifest.permission.ANSWER_PHONE_CALLS)
            == PackageManager.PERMISSION_GRANTED
        ) {
            val tm = context.getSystemService(Context.TELECOM_SERVICE) as TelecomManager
            tm.acceptRingingCall()
            if (speakerphone) {
                DrivingBridge.setSpeakerphone(context, true)
            }
            mapOf("ok" to true, "via" to "telecom", "speakerphone" to speakerphone)
        } else {
            mapOf("ok" to false, "error" to "ANSWER_PHONE_CALLS not granted; use the gesture fallback")
        }
    }

    fun battery(context: Context): Map<String, Any?> {
        val bm = context.getSystemService(Context.BATTERY_SERVICE) as BatteryManager
        val level = bm.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY)
        val status = context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
            ?.getIntExtra(BatteryManager.EXTRA_STATUS, -1) ?: -1
        val charging = status == BatteryManager.BATTERY_STATUS_CHARGING ||
            status == BatteryManager.BATTERY_STATUS_FULL
        return mapOf("level" to level, "charging" to charging)
    }
}

object AudioFocusHelper {
    private var focusRequest: android.media.AudioFocusRequest? = null
    @Volatile
    private var holding = false
    @Volatile
    private var shouldResumeMusic = false

    fun acquire(context: Context) {
        val am = context.getSystemService(Context.AUDIO_SERVICE) as android.media.AudioManager
        if (holding) return
        holding = true
        val wasPlaying = am.isMusicActive
        if (wasPlaying) {
            shouldResumeMusic = true
        }
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val attrs = android.media.AudioAttributes.Builder()
                    .setUsage(android.media.AudioAttributes.USAGE_ASSISTANT)
                    .setContentType(android.media.AudioAttributes.CONTENT_TYPE_SPEECH)
                    .build()
                val req = android.media.AudioFocusRequest.Builder(
                    android.media.AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_EXCLUSIVE
                )
                    .setAudioAttributes(attrs)
                    .setWillPauseWhenDucked(true)
                    .setOnAudioFocusChangeListener { }
                    .build()
                focusRequest = req
                am.requestAudioFocus(req)
            } else {
                @Suppress("DEPRECATION")
                am.requestAudioFocus(
                    null,
                    android.media.AudioManager.STREAM_MUSIC,
                    android.media.AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_EXCLUSIVE,
                )
            }
        } catch (_: Exception) {}

        // Some players ignore transient focus or duck instead of pausing;
        // send an explicit PAUSE if music is active so it never mixes.
        if (wasPlaying) {
            dispatchKey(am, android.view.KeyEvent.KEYCODE_MEDIA_PAUSE)
        }
    }

    fun markShouldResume() {
        shouldResumeMusic = true
    }

    fun cancelResume() {
        shouldResumeMusic = false
    }

    fun release(context: Context, cancelResume: Boolean = false) {
        if (cancelResume) shouldResumeMusic = false
        val am = context.getSystemService(Context.AUDIO_SERVICE) as android.media.AudioManager
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                focusRequest?.let { am.abandonAudioFocusRequest(it) }
                focusRequest = null
            } else {
                @Suppress("DEPRECATION")
                am.abandonAudioFocus(null)
            }
        } catch (_: Exception) {}
        val resume = shouldResumeMusic
        holding = false
        shouldResumeMusic = false
        if (resume) {
            dispatchKey(am, android.view.KeyEvent.KEYCODE_MEDIA_PLAY)
        }
    }

    private fun dispatchKey(am: android.media.AudioManager, keyCode: Int) {
        val now = android.os.SystemClock.uptimeMillis()
        am.dispatchMediaKeyEvent(android.view.KeyEvent(now, now, android.view.KeyEvent.ACTION_DOWN, keyCode, 0))
        am.dispatchMediaKeyEvent(android.view.KeyEvent(now, now, android.view.KeyEvent.ACTION_UP, keyCode, 0))
    }
}

object DrivingBridge {
    fun navigateTo(context: Context, destination: String): Map<String, Any?> {
        val dest = destination.trim()
        if (dest.isEmpty()) return mapOf("ok" to false, "error" to "destination is empty")
        val encoded = Uri.encode(dest)
        val navIntent = Intent(Intent.ACTION_VIEW, Uri.parse("google.navigation:q=$encoded&mode=d")).apply {
            setPackage("com.google.android.apps.maps")
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        return try {
            if (navIntent.resolveActivity(context.packageManager) != null) {
                context.startActivity(navIntent)
                mapOf("ok" to true, "destination" to dest, "via" to "google_maps")
            } else {
                val webIntent = Intent(
                    Intent.ACTION_VIEW,
                    Uri.parse("https://www.google.com/maps/dir/?api=1&destination=$encoded&travelmode=driving"),
                ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                context.startActivity(webIntent)
                mapOf("ok" to true, "destination" to dest, "via" to "web_maps")
            }
        } catch (e: Exception) {
            mapOf("ok" to false, "error" to (e.message ?: "failed to start navigation"))
        }
    }

    fun mediaControl(context: Context, action: String): Map<String, Any?> {
        val am = context.getSystemService(Context.AUDIO_SERVICE) as android.media.AudioManager
        val act = action.trim().lowercase()
        return when (act) {
            "play" -> dispatchMediaKey(am, android.view.KeyEvent.KEYCODE_MEDIA_PLAY, act)
            "pause", "stop" -> dispatchMediaKey(am, android.view.KeyEvent.KEYCODE_MEDIA_PAUSE, act)
            "toggle", "play_pause" -> dispatchMediaKey(am, android.view.KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE, act)
            "next", "skip" -> dispatchMediaKey(am, android.view.KeyEvent.KEYCODE_MEDIA_NEXT, act)
            "previous", "prev", "back" -> dispatchMediaKey(am, android.view.KeyEvent.KEYCODE_MEDIA_PREVIOUS, act)
            "volume_up", "louder" -> {
                am.adjustStreamVolume(
                    android.media.AudioManager.STREAM_MUSIC,
                    android.media.AudioManager.ADJUST_RAISE,
                    android.media.AudioManager.FLAG_SHOW_UI,
                )
                mapOf("ok" to true, "action" to act)
            }
            "volume_down", "quieter" -> {
                am.adjustStreamVolume(
                    android.media.AudioManager.STREAM_MUSIC,
                    android.media.AudioManager.ADJUST_LOWER,
                    android.media.AudioManager.FLAG_SHOW_UI,
                )
                mapOf("ok" to true, "action" to act)
            }
            "mute" -> {
                am.adjustStreamVolume(
                    android.media.AudioManager.STREAM_MUSIC,
                    android.media.AudioManager.ADJUST_MUTE,
                    android.media.AudioManager.FLAG_SHOW_UI,
                )
                mapOf("ok" to true, "action" to act)
            }
            "unmute" -> {
                am.adjustStreamVolume(
                    android.media.AudioManager.STREAM_MUSIC,
                    android.media.AudioManager.ADJUST_UNMUTE,
                    android.media.AudioManager.FLAG_SHOW_UI,
                )
                mapOf("ok" to true, "action" to act)
            }
            else -> mapOf("ok" to false, "error" to "unknown media action: $action")
        }
    }

    private fun dispatchMediaKey(
        am: android.media.AudioManager,
        keyCode: Int,
        action: String,
    ): Map<String, Any?> {
        val now = android.os.SystemClock.uptimeMillis()
        am.dispatchMediaKeyEvent(android.view.KeyEvent(now, now, android.view.KeyEvent.ACTION_DOWN, keyCode, 0))
        am.dispatchMediaKeyEvent(android.view.KeyEvent(now, now, android.view.KeyEvent.ACTION_UP, keyCode, 0))
        return mapOf("ok" to true, "action" to action)
    }

    fun currentTime(): Map<String, Any?> {
        val cal = java.util.Calendar.getInstance()
        val timeFmt = java.text.SimpleDateFormat("h:mm a", java.util.Locale.getDefault())
        val dateFmt = java.text.SimpleDateFormat("EEEE, MMMM d, yyyy", java.util.Locale.getDefault())
        return mapOf(
            "ok" to true,
            "time" to timeFmt.format(cal.time),
            "date" to dateFmt.format(cal.time),
        )
    }

    @Suppress("DEPRECATION")
    fun setSpeakerphone(context: Context, enabled: Boolean): Map<String, Any?> {
        val am = context.getSystemService(Context.AUDIO_SERVICE) as android.media.AudioManager
        return try {
            am.isSpeakerphoneOn = enabled
            mapOf("ok" to true, "speakerphone" to enabled)
        } catch (e: Exception) {
            mapOf("ok" to false, "error" to (e.message ?: "speakerphone toggle failed"))
        }
    }
}

object TaskerBridge {
    fun runTask(context: Context, task: String, p1: String = "", p2: String = ""): Map<String, Any?> {
        val taskerIntent = Intent("net.dinglisch.android.tasker.ACTION_RUN_TASK").apply {
            setPackage("net.dinglisch.android.taskerm")
            putExtra("task_name", task)
            if (p1.isNotEmpty()) putExtra("var1", p1)
            if (p2.isNotEmpty()) putExtra("var2", p2)
            addFlags(Intent.FLAG_RECEIVER_FOREGROUND)
        }
        context.sendBroadcast(taskerIntent)

        val custom = Intent("com.gemmakitt.TASKER_COMMAND").apply {
            putExtra("task", task)
            putExtra("param1", p1)
            putExtra("param2", p2)
            putExtra("var1", p1)
            putExtra("var2", p2)
        }
        context.sendBroadcast(custom)
        return mapOf("ok" to true, "task" to task)
    }
}
