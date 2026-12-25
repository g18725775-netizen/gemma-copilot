package com.gemmakitt.butler

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Intent
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Build
import android.os.IBinder
import org.json.JSONObject
import org.vosk.Model
import org.vosk.Recognizer
import org.vosk.android.StorageService

/**
 * Always-on wake word + command recognition, fully on-device via Vosk.
 *
 * Two models, two phases:
 *   1. wake    - small 0.15 model with grammar pinning ["kitt"]: the decode
 *                universe is just the wake word, so large-vocabulary spelling
 *                drift ("the kid", "the needy") cannot eat the trigger. The
 *                0.22 model does not support pinning, hence the small model.
 *   2. command - free recognizer on the most accurate model available (0.22
 *                when pushed, else the small model) for one utterance
 *                (8 s budget), emitted as a 'transcript' event.
 *
 * Mic preference: external headset mic when connected (Bluetooth SCO, wired
 * headset, or USB headset), otherwise the phone's built-in microphone.
 */
class WakeWordService : Service() {

    companion object {
        const val CHANNEL_ID = "kitt_voice"
        const val SAMPLE_RATE = 16000
        const val MODEL_DIR = "model-small-en-us-0.15"

        /// Push the full model here (app external files dir) for much better
        /// accuracy: adb push vosk-model-en-us-0.22/ .../files/vosk-model-en-us-0.22
        const val BIG_MODEL_DIR = "vosk-model-en-us-0.22"
        const val SHERPA_DIR = "sherpa-zipformer-en"
        const val KWS_DIR = "sherpa-kws-en"
        const val MOONSHINE_DIR = "sherpa-moonshine-en"
        const val SILERO_VAD_FILE = "silero_vad.onnx"
        const val COMMAND_INITIAL_TIMEOUT_MS = 7000L
        const val COMMAND_TAIL_SILENCE_MS = 1800L
        const val COMMAND_BUDGET_MS = 16000L
        var instance: WakeWordService? = null
    }

    /// Small bundled model — fallback wake recognizer when Sherpa KWS is absent.
    private var wakeModel: Model? = null

    /// Sherpa-ONNX Keyword Spotter (5 MB INT8) — primary low-CPU offline wake word detector.
    @Volatile
    private var kws: com.k2fsa.sherpa.onnx.KeywordSpotter? = null

    @Volatile
    private var kwsStream: com.k2fsa.sherpa.onnx.OnlineStream? = null

    /// Moonshine Tiny EN INT8 (offline) + Silero VAD for top accuracy on
    /// accents, brand names ("Spotify", "Waze", "Viber"), and road noise.
    @Volatile
    private var moonshineRecognizer: com.k2fsa.sherpa.onnx.OfflineRecognizer? = null

    @Volatile
    private var sileroVad: com.k2fsa.sherpa.onnx.Vad? = null

    @Volatile
    private var inMoonshineCapture = false

    /// Sherpa-ONNX streaming Zipformer INT8 recognizer fallback (~68 MB on disk).
    @Volatile
    private var sherpaRecognizer: com.k2fsa.sherpa.onnx.OnlineRecognizer? = null

    @Volatile
    private var sherpaStream: com.k2fsa.sherpa.onnx.OnlineStream? = null

    @Volatile
    private var inSherpaCapture = false

    /// Most accurate model available for command capture: the 0.22 model
    /// when pushed over USB, else the small model. Loaded asynchronously so
    /// the wake phase arms in seconds, not the 0.22's ~16 s.
    @Volatile
    private var cmdModel: Model? = null

    private var recognizer: Recognizer? = null
    private var recorder: AudioRecord? = null
    private var thread: Thread? = null
    private var wakeLock: android.os.PowerManager.WakeLock? = null
    private var speechRecognizer: android.speech.SpeechRecognizer? = null
    private val mainHandler by lazy { android.os.Handler(mainLooper) }

    @Volatile
    private var usingSystemStt = false

    @Volatile
    private var activePreferWired = true

    @Volatile
    private var systemSttFallbackToVosk = false

    @Volatile
    var running = false
        private set

    @Volatile
    private var inCommandCapture = false

    @Volatile
    private var captureRequested = false

    @Volatile
    private var requestedInitialTimeoutMs = COMMAND_INITIAL_TIMEOUT_MS

    @Volatile
    private var isFollowUpCapture = false

    @Volatile
    private var speechDetected = false

    @Volatile
    private var beepUntil = 0L

    /// Post-TTS acoustic tail guard — drops speaker reverb for a short window
    /// after onDone() fires so Silero VAD / KWS never self-triggers.
    @Volatile
    private var muteUntil = 0L

    fun muteFor(durationMs: Long) {
        val until = System.currentTimeMillis() + durationMs
        if (until > muteUntil) muteUntil = until
    }

    /// True while Copilot's own TTS is speaking — the mic keeps recording but
    /// recognition is skipped so the assistant never hears itself.
    @Volatile
    var micMuted = false

    private var wakeWord = "copilot"
    private var commandStartedAt = 0L
    private var lastActivityAt = 0L
    private val commandText = StringBuilder()

    /// Live hypothesis of the command recognizer — the 0.22 model may never
    /// finalize within the capture window, so this is the transcript of
    /// last resort. Changes to it also mark speech activity.
    private var lastPartial = ""

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        instance = this
        acquireWakeLock()
        startForeground()
    }

    override fun onDestroy() {
        running = false
        instance = null
        destroySystemStt()
        try {
            kwsStream?.release()
            kws?.release()
            sherpaStream?.release()
            sherpaRecognizer?.release()
            sileroVad?.release()
            moonshineRecognizer?.release()
        } catch (_: Exception) {}
        kwsStream = null
        kws = null
        sherpaStream = null
        sherpaRecognizer = null
        sileroVad = null
        moonshineRecognizer = null
        recorder?.stop()
        recorder?.release()
        recognizer?.close()
        releaseWakeLock()
        super.onDestroy()
    }

    private fun acquireWakeLock() {
        try {
            val pm = getSystemService(POWER_SERVICE) as android.os.PowerManager
            wakeLock = pm.newWakeLock(
                android.os.PowerManager.PARTIAL_WAKE_LOCK,
                "Copilot:VoiceWakeLock",
            ).apply {
                setReferenceCounted(false)
                acquire()
            }
        } catch (_: Exception) {}
    }

    private fun releaseWakeLock() {
        try {
            wakeLock?.let { if (it.isHeld) it.release() }
            wakeLock = null
        } catch (_: Exception) {}
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        wakeWord = intent?.getStringExtra("wakeWord") ?: "copilot"
        val preferWired = intent?.getBooleanExtra("preferWired", true) ?: true
        activePreferWired = preferWired

        if (wakeModel == null) {
            // Unpack the small model first — it arms the wake phase in
            // seconds. The big 0.22 model (if pushed) loads in the
            // background and only upgrades the command recognizer.
            StorageService.unpack(
                this, MODEL_DIR, MODEL_DIR,
                { m ->
                    m?.let {
                        wakeModel = it
                        if (cmdModel == null) cmdModel = it
                        startLoop(preferWired)
                        loadKwsAsync()
                        loadMoonshineAndVadAsync()
                        loadSherpaAsync()
                        loadBigModelAsync()
                    }
                },
                { e -> VoiceBus.push(mapOf("event" to "error", "message" to (e?.message ?: "vosk unpack failed"))) },
            )
        } else if (!running) {
            startLoop(preferWired)
        }
        return START_STICKY
    }

    private fun loadKwsAsync() {
        val dir = java.io.File(getExternalFilesDir(null), KWS_DIR) ?: return
        val enc = java.io.File(dir, "encoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx")
        val dec = java.io.File(dir, "decoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx")
        val join = java.io.File(dir, "joiner-epoch-12-avg-2-chunk-16-left-64.int8.onnx")
        val tok = java.io.File(dir, "tokens.txt")
        val kw = java.io.File(dir, "copilot_keywords.txt")
        if (!enc.exists() || !dec.exists() || !join.exists() || !tok.exists() || !kw.exists()) {
            return
        }
        Thread {
            try {
                val cfg = com.k2fsa.sherpa.onnx.KeywordSpotterConfig(
                    featConfig = com.k2fsa.sherpa.onnx.FeatureConfig(
                        sampleRate = SAMPLE_RATE,
                        featureDim = 80,
                    ),
                    modelConfig = com.k2fsa.sherpa.onnx.OnlineModelConfig(
                        transducer = com.k2fsa.sherpa.onnx.OnlineTransducerModelConfig(
                            encoder = enc.absolutePath,
                            decoder = dec.absolutePath,
                            joiner = join.absolutePath,
                        ),
                        tokens = tok.absolutePath,
                        numThreads = 1,
                        provider = "cpu",
                        debug = false,
                    ),
                    maxActivePaths = 4,
                    keywordsFile = kw.absolutePath,
                    keywordsScore = 1.8f,
                    keywordsThreshold = 0.25f,
                    numTrailingBlanks = 1,
                )
                val spotter = com.k2fsa.sherpa.onnx.KeywordSpotter(assetManager = null, config = cfg)
                kwsStream = spotter.createStream("")
                kws = spotter
                VoiceBus.push(mapOf("event" to "micinfo", "device" to "Wake word upgraded to Sherpa-ONNX KWS (5 MB)"))
            } catch (e: Exception) {
                VoiceBus.push(mapOf("event" to "error", "message" to "Sherpa KWS load failed, using Vosk wake: $e"))
            }
        }.start()
    }

    private fun loadMoonshineAndVadAsync() {
        val baseDir = getExternalFilesDir(null) ?: return
        val vadFile = java.io.File(baseDir, SILERO_VAD_FILE)
        val mDir = java.io.File(baseDir, MOONSHINE_DIR)
        val pre = java.io.File(mDir, "preprocess.onnx")
        val enc = java.io.File(mDir, "encode.int8.onnx")
        val uncached = java.io.File(mDir, "uncached_decode.int8.onnx")
        val cached = java.io.File(mDir, "cached_decode.int8.onnx")
        val tok = java.io.File(mDir, "tokens.txt")
        if (!vadFile.exists() || !pre.exists() || !enc.exists() || !uncached.exists() || !cached.exists() || !tok.exists()) {
            return
        }
        Thread {
            try {
                val vadCfg = com.k2fsa.sherpa.onnx.VadModelConfig(
                    sileroVadModelConfig = com.k2fsa.sherpa.onnx.SileroVadModelConfig(
                        model = vadFile.absolutePath,
                        threshold = 0.60f,
                        minSilenceDuration = 1.15f,
                        minSpeechDuration = 0.25f,
                        windowSize = 512,
                        maxSpeechDuration = 12.0f,
                    ),
                    sampleRate = SAMPLE_RATE,
                    numThreads = 1,
                    provider = "cpu",
                    debug = false,
                )
                val vad = com.k2fsa.sherpa.onnx.Vad(assetManager = null, config = vadCfg)

                val recCfg = com.k2fsa.sherpa.onnx.OfflineRecognizerConfig(
                    featConfig = com.k2fsa.sherpa.onnx.FeatureConfig(
                        sampleRate = SAMPLE_RATE,
                        featureDim = 80,
                    ),
                    modelConfig = com.k2fsa.sherpa.onnx.OfflineModelConfig(
                        moonshine = com.k2fsa.sherpa.onnx.OfflineMoonshineModelConfig(
                            preprocessor = pre.absolutePath,
                            encoder = enc.absolutePath,
                            uncachedDecoder = uncached.absolutePath,
                            cachedDecoder = cached.absolutePath,
                        ),
                        tokens = tok.absolutePath,
                        numThreads = 2,
                        provider = "cpu",
                        debug = false,
                    ),
                )
                val rec = com.k2fsa.sherpa.onnx.OfflineRecognizer(assetManager = null, config = recCfg)
                sileroVad = vad
                moonshineRecognizer = rec
                VoiceBus.push(mapOf("event" to "micinfo", "device" to "STT upgraded to Moonshine Tiny EN + Silero VAD"))
            } catch (e: Exception) {
                VoiceBus.push(mapOf("event" to "error", "message" to "Moonshine+VAD load failed: $e"))
            }
        }.start()
    }

    private fun loadSherpaAsync() {
        val dir = java.io.File(getExternalFilesDir(null), SHERPA_DIR) ?: return
        val enc = java.io.File(dir, "encoder-epoch-99-avg-1-chunk-16-left-128.int8.onnx")
        val dec = java.io.File(dir, "decoder-epoch-99-avg-1-chunk-16-left-128.int8.onnx")
        val join = java.io.File(dir, "joiner-epoch-99-avg-1-chunk-16-left-128.int8.onnx")
        val tok = java.io.File(dir, "tokens.txt")
        val bpe = java.io.File(dir, "bpe.model")
        val hotwords = java.io.File(dir, "hotwords.txt")
        if (!enc.exists() || !dec.exists() || !join.exists() || !tok.exists()) {
            VoiceBus.push(mapOf("event" to "micinfo", "device" to "Sherpa-ONNX model not found"))
            return
        }
        Thread {
            try {
                val useHotwords = bpe.exists() && hotwords.exists()
                val cfg = com.k2fsa.sherpa.onnx.OnlineRecognizerConfig(
                    featConfig = com.k2fsa.sherpa.onnx.FeatureConfig(
                        sampleRate = SAMPLE_RATE,
                        featureDim = 80,
                    ),
                    modelConfig = com.k2fsa.sherpa.onnx.OnlineModelConfig(
                        transducer = com.k2fsa.sherpa.onnx.OnlineTransducerModelConfig(
                            encoder = enc.absolutePath,
                            decoder = dec.absolutePath,
                            joiner = join.absolutePath,
                        ),
                        tokens = tok.absolutePath,
                        numThreads = 2,
                        provider = "cpu",
                        debug = false,
                        modelingUnit = if (useHotwords) "bpe" else "",
                        bpeVocab = if (useHotwords) bpe.absolutePath else "",
                    ),
                    decodingMethod = if (useHotwords) "modified_beam_search" else "greedy_search",
                    maxActivePaths = 4,
                    hotwordsFile = if (useHotwords) hotwords.absolutePath else "",
                    hotwordsScore = 2.0f,
                    enableEndpoint = true,
                    endpointConfig = com.k2fsa.sherpa.onnx.EndpointConfig(
                        rule1 = com.k2fsa.sherpa.onnx.EndpointRule(false, 2.4f, 0.0f),
                        rule2 = com.k2fsa.sherpa.onnx.EndpointRule(true, 1.4f, 0.0f),
                        rule3 = com.k2fsa.sherpa.onnx.EndpointRule(false, 0.0f, 15.0f),
                    ),
                )
                sherpaRecognizer = com.k2fsa.sherpa.onnx.OnlineRecognizer(
                    assetManager = null,
                    config = cfg,
                )
                val hwNote = if (useHotwords) " + hotwords" else ""
                VoiceBus.push(mapOf("event" to "micinfo", "device" to "STT upgraded to Sherpa-ONNX Zipformer EN$hwNote"))
            } catch (e: Exception) {
                VoiceBus.push(mapOf("event" to "error", "message" to "Sherpa-ONNX load failed: $e"))
            }
        }.start()
    }

    private fun loadBigModelAsync() {
        val big = java.io.File(getExternalFilesDir(null), BIG_MODEL_DIR) ?: return
        if (!big.exists()) return
        Thread {
            try {
                cmdModel = Model(big.absolutePath)
                io.flutter.Log.i("KITT", "command recognizer upgraded to $BIG_MODEL_DIR")
                VoiceBus.push(mapOf("event" to "micinfo", "device" to "STT upgraded to $BIG_MODEL_DIR"))
            } catch (e: Exception) {
                io.flutter.Log.e("KITT", "big model failed, command stays on small model: $e")
                VoiceBus.push(mapOf("event" to "error", "message" to "vosk 0.22 load failed: $e"))
            }
        }.start()
    }

    /** External push-to-talk request (shoulder trigger, UI button, follow-up window). */
    fun beginCommandCapture(initialTimeoutMs: Long = COMMAND_INITIAL_TIMEOUT_MS, followUp: Boolean = false) {
        requestedInitialTimeoutMs = initialTimeoutMs.coerceIn(2000L, 15000L)
        isFollowUpCapture = followUp
        captureRequested = true
    }

    private fun buildNotification(title: String, text: String): Notification {
        val launchIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val pi = android.app.PendingIntent.getActivity(
            this,
            0,
            launchIntent,
            android.app.PendingIntent.FLAG_UPDATE_CURRENT or
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) android.app.PendingIntent.FLAG_IMMUTABLE else 0,
        )
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
                .setContentTitle(title)
                .setContentText(text)
                .setSmallIcon(android.R.drawable.ic_btn_speak_now)
                .setContentIntent(pi)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setVisibility(Notification.VISIBILITY_PUBLIC)
                .build()
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
                .setContentTitle(title)
                .setContentText(text)
                .setSmallIcon(android.R.drawable.ic_btn_speak_now)
                .setContentIntent(pi)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .build()
        }
    }

    /** Updates the ongoing notification so the Flip3 cover screen shows live state. */
    fun updateStatusNotification(title: String, text: String) {
        try {
            val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
            nm.notify(1, buildNotification(title, text))
        } catch (_: Exception) {}
    }

    private fun startForeground() {
        val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                "Copilot voice",
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                lockscreenVisibility = Notification.VISIBILITY_PUBLIC
            }
            nm.createNotificationChannel(channel)
        }
        val notification = buildNotification(
            "Copilot · Standby",
            "Say \"${wakeWord.replaceFirstChar { it.uppercase() }}\" anytime",
        )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(1, notification, android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE)
        } else {
            startForeground(1, notification)
        }
    }

    private fun startLoop(preferWired: Boolean) {
        if (running) return
        running = true
        newWakeRecognizer()

        val minBuf = AudioRecord.getMinBufferSize(
            SAMPLE_RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT
        )
        // VOICE_RECOGNITION (not MIC) routes through Android's speech pipeline:
        // noise suppression + automatic gain, a large accuracy win for STT.
        recorder = AudioRecord(
            MediaRecorder.AudioSource.VOICE_RECOGNITION, SAMPLE_RATE,
            AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT,
            maxOf(minBuf, 8192),
        )
        if (recorder?.state != AudioRecord.STATE_INITIALIZED) {
            val msg = "microphone unavailable (state=${recorder?.state}); check RECORD_AUDIO grant and that no other app holds the mic"
            recorder?.release()
            recorder = null
            running = false
            VoiceBus.push(mapOf("event" to "error", "message" to msg))
            return
        }
        if (preferWired) routeToWiredHeadset()

        recorder?.startRecording()
        VoiceBus.push(mapOf("event" to "listening"))
        VoiceBus.push(mapOf("event" to "micinfo", "device" to describeDevice(
            try { recorder?.routedDevice } catch (_: Exception) { null }
        )))

        thread = Thread {
            try {
                android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_URGENT_AUDIO)
            } catch (_: Exception) {}
            val buf = ByteArray(4096)
            val floatBuf = FloatArray(buf.size / 2)
            try {
                while (running) {
                    if (usingSystemStt) {
                        try { Thread.sleep(50L) } catch (_: InterruptedException) {}
                        continue
                    }
                    val recObj = recorder ?: run {
                        try { Thread.sleep(50L) } catch (_: InterruptedException) {}
                        continue
                    }
                    val n = recObj.read(buf, 0, buf.size)
                    if (n <= 0) continue
                    val loopNow = System.currentTimeMillis()
                    if (micMuted) continue
                    if (loopNow < beepUntil || loopNow < muteUntil) continue

                    if (captureRequested) {
                        captureRequested = false
                        enterCommandPhase(requestedInitialTimeoutMs, isFollowUpCapture)
                        continue
                    }

                    // Priority 1: Silero VAD + Moonshine Tiny EN INT8 (best accuracy, road-noise resistant)
                    if (inMoonshineCapture) {
                        val vad = sileroVad
                        val mRec = moonshineRecognizer
                        if (vad != null && mRec != null) {
                            val sampleCount = n / 2
                            val floats = if (sampleCount == floatBuf.size) floatBuf else FloatArray(sampleCount)
                            for (i in 0 until sampleCount) {
                                val lo = buf[i * 2].toInt() and 0xFF
                                val hi = buf[i * 2 + 1].toInt()
                                val sample = (hi shl 8) or lo
                                floats[i] = sample.toShort() / 32768.0f
                            }
                            vad.acceptWaveform(floats)
                            if (vad.isSpeechDetected() && !speechDetected) {
                                speechDetected = true
                                lastActivityAt = System.currentTimeMillis()
                                VoiceBus.push(mapOf("event" to "cmdpartial", "text" to "(listening…)"))
                            }
                            val now = System.currentTimeMillis()
                            val hasSegment = !vad.empty()
                            val budgetSpent = now - commandStartedAt > COMMAND_BUDGET_MS
                            val initialTimeout = !speechDetected && (now - commandStartedAt > requestedInitialTimeoutMs)
                            if (hasSegment || budgetSpent || initialTimeout) {
                                if (!hasSegment && speechDetected) {
                                    vad.flush()
                                }
                                val parts = mutableListOf<String>()
                                while (!vad.empty()) {
                                    val segSamples = vad.front().samples
                                    vad.pop()
                                    // Drop ultra-short bursts (< 0.25 s) — usually noise or speaker echo.
                                    if (segSamples.size < SAMPLE_RATE / 4) continue
                                    val stream = mRec.createStream()
                                    try {
                                        stream.acceptWaveform(segSamples, SAMPLE_RATE)
                                        mRec.decode(stream)
                                        val segText = mRec.getResult(stream).text.trim().lowercase()
                                        if (segText.isNotEmpty()) parts.add(segText)
                                    } finally {
                                        stream.release()
                                    }
                                }
                                val finalText = parts.joinToString(" ").trim()
                                vad.reset()
                                VoiceBus.push(
                                    mapOf(
                                        "event" to "cmdclose",
                                        "text" to finalText,
                                        "followUp" to isFollowUpCapture,
                                        "engine" to "moonshine",
                                    )
                                )
                                if (finalText.isNotEmpty()) {
                                    VoiceBus.push(mapOf("event" to "transcript", "text" to finalText))
                                } else {
                                    AudioFocusHelper.release(this)
                                }
                                exitCommandPhase()
                            }
                        }
                        continue
                    }

                    // True real-time streaming decode via Sherpa-ONNX Zipformer INT8
                    if (inSherpaCapture) {
                        val sr = sherpaRecognizer
                        val st = sherpaStream
                        if (sr != null && st != null) {
                            val sampleCount = n / 2
                            val floats = FloatArray(sampleCount)
                            for (i in 0 until sampleCount) {
                                val lo = buf[i * 2].toInt() and 0xFF
                                val hi = buf[i * 2 + 1].toInt()
                                val sample = (hi shl 8) or lo
                                floats[i] = sample.toShort() / 32768.0f
                            }
                            st.acceptWaveform(floats, SAMPLE_RATE)
                            while (sr.isReady(st)) {
                                sr.decode(st)
                            }
                            val text = sr.getResult(st).text.trim().lowercase()
                            if (text.isNotEmpty() && text != lastPartial) {
                                lastPartial = text
                                speechDetected = true
                                lastActivityAt = System.currentTimeMillis()
                                VoiceBus.push(mapOf("event" to "cmdpartial", "text" to text))
                            }
                            val now = System.currentTimeMillis()
                            val endpoint = sr.isEndpoint(st) && text.isNotEmpty()
                            val budgetSpent = now - commandStartedAt > COMMAND_BUDGET_MS
                            val initialTimeout = !speechDetected && (now - commandStartedAt > requestedInitialTimeoutMs)
                            val tailSilence = speechDetected && (now - lastActivityAt > COMMAND_TAIL_SILENCE_MS)
                            if (endpoint || budgetSpent || initialTimeout || tailSilence) {
                                val finalText = text.ifEmpty { lastPartial.trim() }
                                VoiceBus.push(
                                    mapOf(
                                        "event" to "cmdclose",
                                        "text" to finalText,
                                        "followUp" to isFollowUpCapture,
                                        "engine" to "sherpa",
                                    )
                                )
                                if (finalText.isNotEmpty()) {
                                    VoiceBus.push(mapOf("event" to "transcript", "text" to finalText))
                                } else {
                                    AudioFocusHelper.release(this)
                                }
                                exitCommandPhase()
                            }
                        }
                        continue
                    }

                    // Priority 0: Sherpa-ONNX Keyword Spotter (5 MB INT8) for wake word detection
                    val activeKws = kws
                    val activeKwsStream = kwsStream
                    if (!inCommandCapture && activeKws != null && activeKwsStream != null) {
                        val sampleCount = n / 2
                        val floats = FloatArray(sampleCount)
                        for (i in 0 until sampleCount) {
                            val lo = buf[i * 2].toInt() and 0xFF
                            val hi = buf[i * 2 + 1].toInt()
                            val sample = (hi shl 8) or lo
                            floats[i] = sample.toShort() / 32768.0f
                        }
                        activeKwsStream.acceptWaveform(floats, SAMPLE_RATE)
                        while (activeKws.isReady(activeKwsStream)) {
                            activeKws.decode(activeKwsStream)
                            val kwRes = activeKws.getResult(activeKwsStream).keyword.trim()
                            if (kwRes.isNotEmpty()) {
                                activeKws.reset(activeKwsStream)
                                VoiceBus.push(mapOf("event" to "wakeprobe", "text" to kwRes.lowercase(), "conf" to 1.0))
                                AudioFocusHelper.acquire(this)
                                beep()
                                VoiceBus.push(mapOf("event" to "wake"))
                                enterCommandPhase()
                                break
                            }
                        }
                        continue
                    }

                    val rec = recognizer ?: continue
                    if (rec.acceptWaveForm(buf, n)) {
                        val text = textOf(rec.result)
                        if (text.isEmpty()) continue

                        if (inCommandCapture) {
                            // Accumulate segments — Vosk ends an utterance at the
                            // first silence, and natural pauses must not chop the
                            // command. The trailing-silence check below closes it.
                            commandText.append(text).append(' ')
                            speechDetected = true
                            lastActivityAt = System.currentTimeMillis()
                        } else {
                            // Probe: log what the grammar-pinned wake
                            // recognizer emits (should only ever be the
                            // wake word) — diagnostics for tuning.
                            val conf = wakeConfidence(rec.result)
                            if (!isFiller(text)) {
                                VoiceBus.push(
                                    mapOf(
                                        "event" to "wakeprobe",
                                        "text" to text,
                                        "conf" to conf.toDouble(),
                                    )
                                )
                            }
                            if (isWake(text)) {
                                AudioFocusHelper.acquire(this)
                                beep()
                                VoiceBus.push(mapOf("event" to "wake"))
                                enterCommandPhase()
                            }
                        }
                    } else if (!inCommandCapture) {
                        // Wake on partials: the grammar hypothesis for the
                        // wake word streams while the word is still being
                        // said — no need to wait for the final chunk.
                        val partial = partialTextOf(rec)
                        if (partial.isNotEmpty() && isWake(partial)) {
                            AudioFocusHelper.acquire(this)
                            VoiceBus.push(mapOf("event" to "wakeprobe", "text" to partial, "conf" to 1.0))
                            beep()
                            VoiceBus.push(mapOf("event" to "wake"))
                            enterCommandPhase()
                        }
                    }

                    if (inCommandCapture) {
                        // The streaming partial is both the speech-activity signal
                        // and the transcript fallback.
                        val p = partialTextOf(rec)
                        if (p.isNotEmpty() && p != lastPartial) {
                            lastPartial = p
                            speechDetected = true
                            lastActivityAt = System.currentTimeMillis()
                            VoiceBus.push(mapOf("event" to "cmdpartial", "text" to p))
                        }

                        val now = System.currentTimeMillis()
                        val budgetSpent = now - commandStartedAt > COMMAND_BUDGET_MS
                        val initialTimeout = !speechDetected && (now - commandStartedAt > requestedInitialTimeoutMs)
                        val tailSilence = speechDetected && (now - lastActivityAt > COMMAND_TAIL_SILENCE_MS)
                        if (budgetSpent || initialTimeout || tailSilence) {
                            val finals = commandText.toString().trim()
                            val combined = finals.ifEmpty { lastPartial.trim() }
                            VoiceBus.push(
                                mapOf(
                                    "event" to "cmdclose",
                                    "text" to combined,
                                    "followUp" to isFollowUpCapture,
                                )
                            )
                            if (combined.isNotEmpty()) {
                                VoiceBus.push(mapOf("event" to "transcript", "text" to combined))
                            } else {
                                // Nothing heard / follow-up timed out -> resume music cleanly.
                                AudioFocusHelper.release(this)
                            }
                            exitCommandPhase()
                        }
                    }
                }
            } catch (e: Exception) {
                // A dead reader thread must not leave a zombie "KITT listening"
                // notification: surface the error and clear the flag so the
                // next onStartCommand re-arms the loop.
                io.flutter.Log.e("KITT", "voice loop crashed: $e")
                VoiceBus.push(mapOf("event" to "error", "message" to "voice loop crashed: $e"))
                running = false
            }
        }.apply { start() }
    }

    private fun newWakeRecognizer() {
        recognizer?.close()
        // Grammar pinning with [unk]: without [unk], Vosk has no garbage token
        // and forces ALL non-silence audio (road noise, coughing, radio) to
        // decode as the wake word.
        val r = Recognizer(wakeModel!!, SAMPLE_RATE.toFloat(), "[\"$wakeWord\", \"[unk]\"]")
        r.setWords(true) // word-level confidence in the result JSON
        recognizer = r
    }

    private fun enterCommandPhase(
        initialTimeoutMs: Long = COMMAND_INITIAL_TIMEOUT_MS,
        followUp: Boolean = false,
    ) {
        inCommandCapture = true
        speechDetected = false
        requestedInitialTimeoutMs = initialTimeoutMs
        isFollowUpCapture = followUp
        commandStartedAt = System.currentTimeMillis()
        lastActivityAt = 0L
        lastPartial = ""
        commandText.setLength(0)

        // Pause any active music immediately so it never mixes with listening or TTS.
        AudioFocusHelper.acquire(this)
        updateStatusNotification(
            if (followUp) "Copilot · Keep talking" else "Copilot · Listening…",
            if (followUp) "Follow-up window open" else "Speak now",
        )
        VoiceBus.push(mapOf("event" to "cmdopen", "followUp" to followUp))

        // Priority 1: Silero VAD + Moonshine Tiny EN INT8 (top accuracy on accents & brand names)
        val vad = sileroVad
        if (vad != null && moonshineRecognizer != null) {
            vad.clear()
            vad.reset()
            inMoonshineCapture = true
            return
        }

        // Priority 2: Sherpa-ONNX streaming Zipformer EN (fast, accurate, ~68 MB INT8, same AudioRecord!)
        val sr = sherpaRecognizer
        if (sr != null) {
            try {
                sherpaStream?.release()
            } catch (_: Exception) {}
            sherpaStream = sr.createStream()
            inSherpaCapture = true
            return
        }

        // Priority 2: Local Vosk 0.22 model when pushed.
        val hasBigVosk = cmdModel != null && cmdModel !== wakeModel
        if (!hasBigVosk && !systemSttFallbackToVosk && android.speech.SpeechRecognizer.isRecognitionAvailable(this)) {
            startSystemSpeechCapture(followUp)
            return
        }

        recognizer?.close()
        recognizer = Recognizer(cmdModel!!, SAMPLE_RATE.toFloat()) // free grammar
    }

    private fun startSystemSpeechCapture(followUp: Boolean) {
        usingSystemStt = true
        // Release AudioRecord cleanly so Android's audio HAL frees the mic
        // before SpeechRecognizer opens it.
        try {
            recorder?.stop()
            recorder?.release()
        } catch (_: Exception) {}
        recorder = null

        // Wait briefly for the HAL to release the microphone handle + chime to clear.
        val settleMs = if (followUp) 120L else 280L
        mainHandler.postDelayed({
            try {
                destroySystemStt()
                val sr = android.speech.SpeechRecognizer.createSpeechRecognizer(this)
                speechRecognizer = sr
                sr.setRecognitionListener(object : android.speech.RecognitionListener {
                    private var finished = false

                    private fun finish(text: String) {
                        if (finished) return
                        finished = true
                        val trimmed = text.trim().ifEmpty { lastPartial.trim() }
                        VoiceBus.push(
                            mapOf(
                                "event" to "cmdclose",
                                "text" to trimmed,
                                "followUp" to followUp,
                                "engine" to "android",
                            )
                        )
                        if (trimmed.isNotEmpty()) {
                            VoiceBus.push(mapOf("event" to "transcript", "text" to trimmed))
                        } else {
                            AudioFocusHelper.release(this@WakeWordService)
                        }
                        destroySystemStt()
                        mainHandler.postDelayed({ resumeVoskWakeAfterSystemStt() }, 180L)
                    }

                    override fun onReadyForSpeech(params: android.os.Bundle?) {}
                    override fun onBeginningOfSpeech() {}
                    override fun onRmsChanged(rmsdB: Float) {}
                    override fun onBufferReceived(buffer: ByteArray?) {}
                    override fun onEndOfSpeech() {}

                    override fun onError(error: Int) {
                        VoiceBus.push(mapOf("event" to "error", "message" to "system STT error code=$error"))
                        // Only permanently disable system STT on unrecoverable client/service errors.
                        if (error == android.speech.SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS ||
                            error == android.speech.SpeechRecognizer.ERROR_CLIENT ||
                            error == android.speech.SpeechRecognizer.ERROR_SERVER_DISCONNECTED
                        ) {
                            systemSttFallbackToVosk = true
                        }
                        finish("")
                    }

                    override fun onResults(results: android.os.Bundle?) {
                        val list = results?.getStringArrayList(android.speech.SpeechRecognizer.RESULTS_RECOGNITION)
                        finish(list?.firstOrNull() ?: "")
                    }

                    override fun onPartialResults(partialResults: android.os.Bundle?) {
                        val list = partialResults?.getStringArrayList(android.speech.SpeechRecognizer.RESULTS_RECOGNITION)
                        val p = list?.firstOrNull()?.trim().orEmpty()
                        if (p.isNotEmpty()) lastPartial = p
                    }

                    override fun onEvent(eventType: Int, params: android.os.Bundle?) {}
                })

                val intent = Intent(android.speech.RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                    putExtra(
                        android.speech.RecognizerIntent.EXTRA_LANGUAGE_MODEL,
                        android.speech.RecognizerIntent.LANGUAGE_MODEL_FREE_FORM,
                    )
                    putExtra(android.speech.RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
                    putExtra(android.speech.RecognizerIntent.EXTRA_MAX_RESULTS, 1)
                    putExtra(android.speech.RecognizerIntent.EXTRA_LANGUAGE, java.util.Locale.getDefault().toLanguageTag())
                    putExtra(
                        android.speech.RecognizerIntent.EXTRA_SPEECH_INPUT_COMPLETE_SILENCE_LENGTH_MILLIS,
                        2000L,
                    )
                    putExtra(
                        android.speech.RecognizerIntent.EXTRA_SPEECH_INPUT_POSSIBLY_COMPLETE_SILENCE_LENGTH_MILLIS,
                        1600L,
                    )
                }
                sr.startListening(intent)
            } catch (e: Exception) {
                VoiceBus.push(mapOf("event" to "error", "message" to "system STT failed, using Vosk: $e"))
                systemSttFallbackToVosk = true
                destroySystemStt()
                resumeVoskWakeAfterSystemStt()
            }
        }, settleMs)
    }

    private fun destroySystemStt() {
        try {
            speechRecognizer?.cancel()
            speechRecognizer?.destroy()
        } catch (_: Exception) {}
        speechRecognizer = null
    }

    private fun resumeVoskWakeAfterSystemStt() {
        inCommandCapture = false
        speechDetected = false
        isFollowUpCapture = false
        requestedInitialTimeoutMs = COMMAND_INITIAL_TIMEOUT_MS
        lastPartial = ""
        if (!running) return

        val minBuf = AudioRecord.getMinBufferSize(
            SAMPLE_RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT
        )
        val newRec = AudioRecord(
            MediaRecorder.AudioSource.VOICE_RECOGNITION, SAMPLE_RATE,
            AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT,
            maxOf(minBuf, 8192),
        )
        if (newRec.state == AudioRecord.STATE_INITIALIZED) {
            recorder = newRec
            if (activePreferWired) routeToWiredHeadset()
            newRec.startRecording()
            newWakeRecognizer()
            updateStatusNotification(
                "Copilot · Standby",
                "Say \"${wakeWord.replaceFirstChar { it.uppercase() }}\" anytime",
            )
        } else {
            newRec.release()
            VoiceBus.push(mapOf("event" to "error", "message" to "failed to re-arm mic after speech capture"))
        }
        usingSystemStt = false
    }

    private fun exitCommandPhase() {
        inCommandCapture = false
        inMoonshineCapture = false
        inSherpaCapture = false
        try {
            sileroVad?.clear()
            sileroVad?.reset()
            kwsStream?.let { kws?.reset(it) }
            sherpaStream?.release()
        } catch (_: Exception) {}
        sherpaStream = null
        speechDetected = false
        isFollowUpCapture = false
        requestedInitialTimeoutMs = COMMAND_INITIAL_TIMEOUT_MS
        lastPartial = ""
        if (kws == null) {
            newWakeRecognizer()
        }
        updateStatusNotification(
            "Copilot · Standby",
            "Say \"${wakeWord.replaceFirstChar { it.uppercase() }}\" anytime",
        )
    }

    /** Grammar-pinned decode only ever emits the wake word itself. */
    private fun isWake(text: String): Boolean =
        text.lowercase().contains(wakeWord.lowercase())

    private fun isFiller(text: String): Boolean {
        val t = text.lowercase().trim().trim('.', ',', '!', '?')
        return t == "the" || t == "a" || t == "uh" || t == "huh" || t == "um"
    }

    private fun describeDevice(dev: AudioDeviceInfo?): String = when (dev?.type) {
        AudioDeviceInfo.TYPE_BUILTIN_MIC -> "built-in mic"
        AudioDeviceInfo.TYPE_WIRED_HEADSET -> "wired headset"
        AudioDeviceInfo.TYPE_USB_HEADSET -> "usb headset"
        AudioDeviceInfo.TYPE_BLUETOOTH_SCO -> "bluetooth mic"
        null -> "unknown (default route)"
        else -> "device type ${dev.type}"
    }

    private fun textOf(json: String): String =
        try { JSONObject(json).optString("text", "").trim() } catch (_: Exception) { "" }

    private fun partialTextOf(rec: Recognizer): String = try {
        JSONObject(rec.partialResult).optString("partial", "")
    } catch (_: Exception) { "" }

    /** Lowest word confidence in a Vosk result (1.0 when words are absent). */
    private fun wakeConfidence(json: String): Float = try {
        val words = JSONObject(json).optJSONArray("result") ?: return 1.0f
        var min = 1.0f
        for (i in 0 until words.length()) {
            min = minOf(min, words.getJSONObject(i).optDouble("conf", 1.0).toFloat())
        }
        min
    } catch (_: Exception) { 1.0f }

    private fun routeToWiredHeadset() {
        val am = getSystemService(AUDIO_SERVICE) as AudioManager
        val inputs = try {
            am.getDevices(AudioManager.GET_DEVICES_INPUTS)
        } catch (_: SecurityException) {
            return
        }
        // Prefer external headset/car mics that actually provide an input source
        // (never TYPE_WIRED_HEADPHONES, which is 3-pole output-only).
        val preferred = inputs.firstOrNull {
            it.isSource && it.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO
        } ?: inputs.firstOrNull {
            it.isSource && (
                it.type == AudioDeviceInfo.TYPE_WIRED_HEADSET ||
                it.type == AudioDeviceInfo.TYPE_USB_HEADSET
            )
        }
        if (preferred != null) {
            recorder?.preferredDevice = preferred
        }
    }

    /**
     * Gentle two-note ascending chime so the driver knows Copilot is listening
     * without being startled.
     */
    private fun beep() {
        // Drop mic input past the 220 ms chime + speaker reverb / AGC recovery.
        beepUntil = System.currentTimeMillis() + 550L
        try {
            val sampleRate = 22050
            val durationMs = 220
            val samples = sampleRate * durationMs / 1000
            val pcm = ShortArray(samples)
            val half = samples / 2
            for (i in 0 until samples) {
                val freq = if (i < half) 587.33 else 880.0 // D5 -> A5
                val localIdx = if (i < half) i else i - half
                val localDur = half.toDouble()
                val t = localIdx / sampleRate.toDouble()
                val env = (Math.sin(Math.PI * (localIdx / localDur))).coerceIn(0.0, 1.0)
                val sample = Math.sin(2.0 * Math.PI * freq * t) * 0.28 * env
                pcm[i] = (sample * Short.MAX_VALUE).toInt().toShort()
            }
            val track = android.media.AudioTrack(
                android.media.AudioManager.STREAM_NOTIFICATION,
                sampleRate,
                AudioFormat.CHANNEL_OUT_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
                samples * 2,
                android.media.AudioTrack.MODE_STATIC,
            )
            track.write(pcm, 0, samples)
            track.play()
            android.os.Handler(mainLooper).postDelayed({
                try {
                    track.stop()
                    track.release()
                } catch (_: Exception) {}
            }, durationMs.toLong() + 150)
        } catch (_: Exception) {
            try {
                val tone = android.media.ToneGenerator(
                    android.media.AudioManager.STREAM_NOTIFICATION, 50
                )
                tone.startTone(android.media.ToneGenerator.TONE_PROP_ACK, 90)
                android.os.Handler(mainLooper).postDelayed({ tone.release() }, 200)
            } catch (_: Exception) {
            }
        }
    }
}
