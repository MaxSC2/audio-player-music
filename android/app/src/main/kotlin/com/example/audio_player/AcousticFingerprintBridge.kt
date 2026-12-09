package com.example.audio_player

import android.content.Context
import android.content.pm.ApplicationInfo
import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.min

/**
 * Acoustic fingerprint bridge.
 *
 * Kotlin is responsible only for decoding a file/URI to mono 16-bit PCM.
 * Fingerprinting and matching live in the Rust library (`libneonwave_fp.so`).
 *
 * The scanner is always user-initiated. This class never deletes or moves files.
 */
class AcousticFingerprintBridge(
    private val context: Context,
    private val onCancelRequested: (() -> Unit)? = null,
) :
    MethodChannel.MethodCallHandler {

    companion object {
        const val CHANNEL = "neonwave/acoustic"
        private const val TAG = "NeonWaveFP"
        private const val MAX_DECODE_TIMEOUT_US = 10_000L
        private const val MAX_FINGERPRINT_WORKERS = 2

        private fun loadNativeLibrary(context: Context): Result<Unit> = runCatching {
            try {
                System.loadLibrary("neonwave_fp")
            } catch (first: Throwable) {
                // Some installers repackage native libraries in a way that
                // breaks lookup by name. Loading the extracted file directly
                // is a safe fallback.
                val library = File(
                    context.applicationInfo.nativeLibraryDir,
                    "libneonwave_fp.so",
                )
                if (!library.isFile) throw first
                Log.w(TAG, "loadLibrary failed, trying ${library.absolutePath}", first)
                System.load(library.absolutePath)
            }
        }

        private fun describeError(error: Throwable): String {
            val message = error.message?.trim().orEmpty()
            return if (message.isEmpty()) {
                error.javaClass.simpleName
            } else {
                "${error.javaClass.simpleName}: $message"
            }
        }
    }

    private val loadLock = Any()

    @Volatile
    private var loadResult: Result<Unit>? = null

    private fun ensureLibraryLoaded(force: Boolean = false): Result<Unit> {
        val cached = loadResult
        if (cached != null && (!force || cached.isSuccess)) return cached
        synchronized(loadLock) {
            val current = loadResult
            if (current != null && (!force || current.isSuccess)) return current
            val result = loadNativeLibrary(context).onFailure {
                Log.w(TAG, "native fingerprint library is unavailable", it)
            }
            loadResult = result
            return result
        }
    }

    private val executor = Executors.newFixedThreadPool(MAX_FINGERPRINT_WORKERS) { runnable ->
        Thread(runnable, "neonwave-fingerprint").apply {
            priority = Thread.MIN_PRIORITY
        }
    }
    private val mainHandler = Handler(Looper.getMainLooper())
    private val cancelEpoch = AtomicLong(0)
    private val cancelRequested = AtomicBoolean(false)
    private val activeFingerprints = AtomicInteger(0)
    private val groupBusy = AtomicBoolean(false)

    init {
        AcousticScanService.cancelHandler = {
            cancelRequested.set(true)
            cancelEpoch.incrementAndGet()
            onCancelRequested?.invoke()
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "isAvailable" -> {
                val loaded = ensureLibraryLoaded()
                result.success(
                    loaded.isSuccess &&
                        runCatching { nativeVersion() }.getOrNull() != null
                )
            }

            "version" -> {
                val loaded = ensureLibraryLoaded()
                result.success(
                    if (loaded.isSuccess) {
                        runCatching { nativeVersion() }.getOrNull()
                    } else {
                        null
                    }
                )
            }

            "diagnostics" -> {
                val retry = call.argument<Boolean>("retry") == true
                val loaded = ensureLibraryLoaded(force = retry)
                val probe = if (loaded.isSuccess) {
                    runCatching { nativeVersion() }
                } else {
                    null
                }
                val version = probe?.getOrNull()
                val nativeDir = context.applicationInfo.nativeLibraryDir
                val libraryFile = File(nativeDir, "libneonwave_fp.so")
                val error = loaded.exceptionOrNull()
                    ?: probe?.exceptionOrNull()
                val extractNativeLibs =
                    (context.applicationInfo.flags and
                        ApplicationInfo.FLAG_EXTRACT_NATIVE_LIBS) != 0
                result.success(
                    mapOf(
                        "available" to (loaded.isSuccess && version != null),
                        "version" to version,
                        "error" to error?.let { describeError(it) },
                        "abis" to Build.SUPPORTED_ABIS.joinToString(", "),
                        "nativeLibraryDir" to nativeDir,
                        "libraryPresent" to libraryFile.isFile,
                        "extractNativeLibs" to extractNativeLibs,
                    )
                )
            }

            "cancel" -> {
                cancelRequested.set(true)
                cancelEpoch.incrementAndGet()
                result.success(true)
            }

            "startForegroundScan" -> {
                val total = (call.argument<Number>("total")?.toInt() ?: 0)
                    .coerceAtLeast(0)
                val title = call.argument<String>("title")
                cancelRequested.set(false)
                AcousticScanService.start(context, total, title)
                result.success(true)
            }

            "updateForegroundScan" -> {
                val checked = (call.argument<Number>("checked")?.toInt() ?: 0)
                    .coerceAtLeast(0)
                val total = (call.argument<Number>("total")?.toInt() ?: 0)
                    .coerceAtLeast(0)
                AcousticScanService.update(
                    checked,
                    total,
                    call.argument<String>("title"),
                )
                result.success(true)
            }

            "stopForegroundScan" -> {
                AcousticScanService.stop(context)
                result.success(true)
            }

            "fingerprint" -> handleFingerprint(call, result)
            "group" -> handleGroup(call, result)
            "similarity" -> handleSimilarity(call, result)
            else -> result.notImplemented()
        }
    }

    private fun handleFingerprint(call: MethodCall, result: MethodChannel.Result) {
        if (!ensureLibraryLoaded().isSuccess) {
            result.error("native_unavailable", "Акустический движок недоступен", null)
            return
        }
        if (cancelRequested.get()) {
            result.error("cancelled", "Сканирование отменено", null)
            return
        }
        val active = activeFingerprints.incrementAndGet()
        if (active > MAX_FINGERPRINT_WORKERS) {
            activeFingerprints.decrementAndGet()
            result.error("busy", "Сканирование уже выполняется", null)
            return
        }
        val path = call.argument<String>("path")?.trim().orEmpty()
        if (path.isEmpty()) {
            activeFingerprints.decrementAndGet()
            result.error("bad_path", "У трека нет пути к файлу", null)
            return
        }
        val maxSeconds = (call.argument<Number>("maxSeconds")?.toInt() ?: 90)
            .coerceIn(5, 600)
        val fallbackUri = call.argument<String>("uri")?.trim().orEmpty()
        val epoch = cancelEpoch.get()

        executor.execute {
            try {
                val payload = fingerprintPath(path, fallbackUri, maxSeconds, epoch)
                mainHandler.post { result.success(payload) }
            } catch (cancelled: CancelledException) {
                mainHandler.post {
                    result.error("cancelled", "Сканирование отменено", null)
                }
            } catch (error: Throwable) {
                Log.w(TAG, "fingerprint failed for $path", error)
                mainHandler.post {
                    result.error(
                        "fingerprint_failed",
                        error.message ?: error.javaClass.simpleName,
                        null
                    )
                }
            } finally {
                activeFingerprints.decrementAndGet()
            }
        }
    }

    private fun handleGroup(call: MethodCall, result: MethodChannel.Result) {
        if (!ensureLibraryLoaded().isSuccess) {
            result.error("native_unavailable", "Акустический движок недоступен", null)
            return
        }
        if (!groupBusy.compareAndSet(false, true)) {
            result.error("busy", "Группировка уже выполняется", null)
            return
        }
        val fingerprints = call.argument<String>("fingerprints").orEmpty()
        val durations = call.argument<String>("durations").orEmpty()
        val threshold = (call.argument<Number>("threshold")?.toDouble() ?: 0.78)
            .coerceIn(0.5, 0.99)
        val maxShift = (call.argument<Number>("maxShift")?.toInt() ?: 16)
            .coerceIn(0, 64)

        executor.execute {
            try {
                val labels = nativeGroup(
                    fingerprints,
                    durations,
                    threshold.toFloat(),
                    maxShift
                )
                mainHandler.post { result.success(labels.toList()) }
            } catch (error: Throwable) {
                Log.w(TAG, "grouping failed", error)
                mainHandler.post {
                    result.error(
                        "group_failed",
                        error.message ?: error.javaClass.simpleName,
                        null
                    )
                }
            } finally {
                groupBusy.set(false)
            }
        }
    }

    private fun handleSimilarity(call: MethodCall, result: MethodChannel.Result) {
        if (!ensureLibraryLoaded().isSuccess) {
            result.error("native_unavailable", "Акустический движок недоступен", null)
            return
        }
        val left = call.argument<String>("left").orEmpty()
        val right = call.argument<String>("right").orEmpty()
        if (left.isEmpty() || right.isEmpty()) {
            result.success(0.0)
            return
        }
        executor.execute {
            try {
                val score = nativeSimilarity(left, right)
                mainHandler.post { result.success(score.toDouble()) }
            } catch (error: Throwable) {
                Log.w(TAG, "similarity failed", error)
                mainHandler.post { result.success(0.0) }
            }
        }
    }

    private fun fingerprintPath(
        path: String,
        fallbackUri: String?,
        maxSeconds: Int,
        epoch: Long
    ): Map<String, Any> {
        val sources = linkedSetOf<String>()
        if (path.isNotEmpty()) sources.add(path)
        if (!fallbackUri.isNullOrEmpty() && fallbackUri != path) {
            sources.add(fallbackUri)
        }
        var lastError: Throwable? = null
        for (source in sources) {
            if (cancelRequested.get() || cancelEpoch.get() != epoch) {
                throw CancelledException()
            }
            try {
                return decodeFingerprintSource(source, maxSeconds, epoch)
            } catch (cancelled: CancelledException) {
                throw cancelled
            } catch (error: Throwable) {
                lastError = error
                Log.w(TAG, "cannot fingerprint $source", error)
                if (cancelRequested.get() || cancelEpoch.get() != epoch) {
                    throw CancelledException()
                }
            }
        }
        throw lastError ?: IllegalArgumentException("Нет источника аудио")
    }

    private fun decodeFingerprintSource(
        path: String,
        maxSeconds: Int,
        epoch: Long
    ): Map<String, Any> {
        val extractor = MediaExtractor()
        var codec: MediaCodec? = null
        var codecStarted = false
        var handle = 0L

        try {
            openExtractor(extractor, path)

            var trackIndex = -1
            var inputFormat: MediaFormat? = null
            for (index in 0 until extractor.trackCount) {
                val candidate = extractor.getTrackFormat(index)
                val mime = candidate.getString(MediaFormat.KEY_MIME) ?: continue
                if (mime.startsWith("audio/")) {
                    trackIndex = index
                    inputFormat = candidate
                    break
                }
            }
            if (trackIndex < 0 || inputFormat == null) {
                throw IllegalArgumentException("В файле нет аудиодорожки")
            }
            extractor.selectTrack(trackIndex)

            val mime = inputFormat.getString(MediaFormat.KEY_MIME)
                ?: throw IllegalArgumentException("Не удалось определить формат аудио")
            val sampleRate = inputFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            if (sampleRate <= 0) {
                throw IllegalArgumentException("Некорректная частота дискретизации")
            }
            val sourceDurationMs = if (inputFormat.containsKey(MediaFormat.KEY_DURATION)) {
                (inputFormat.getLong(MediaFormat.KEY_DURATION) / 1000L).toInt()
            } else {
                0
            }

            val decoder = MediaCodec.createDecoderByType(mime)
            codec = decoder
            decoder.configure(inputFormat, null, null, 0)
            decoder.start()
            codecStarted = true

            handle = nativeCreate()
            if (handle == 0L) {
                throw IllegalStateException("Не удалось создать акустическую сессию")
            }
            if (!nativeStart(handle, sampleRate, 1)) {
                throw IllegalStateException("Не удалось запустить акустическую сессию")
            }

            val maxFrames = maxSeconds.toLong() * sampleRate.toLong()
            var writtenFrames = 0L
            var inputDone = false
            var outputDone = false
            var outputFormat: MediaFormat = inputFormat
            val bufferInfo = MediaCodec.BufferInfo()

            while (!outputDone) {
                if (cancelRequested.get() || cancelEpoch.get() != epoch) {
                    throw CancelledException()
                }

                if (!inputDone) {
                    val inputIndex = decoder.dequeueInputBuffer(MAX_DECODE_TIMEOUT_US)
                    if (inputIndex >= 0) {
                        val inputBuffer = decoder.getInputBuffer(inputIndex)
                            ?: throw IllegalStateException("Нет входного буфера декодера")
                        inputBuffer.clear()
                        val sampleSize = extractor.readSampleData(inputBuffer, 0)
                        if (sampleSize < 0) {
                            decoder.queueInputBuffer(
                                inputIndex,
                                0,
                                0,
                                0L,
                                MediaCodec.BUFFER_FLAG_END_OF_STREAM
                            )
                            inputDone = true
                        } else {
                            decoder.queueInputBuffer(
                                inputIndex,
                                0,
                                sampleSize,
                                extractor.sampleTime.coerceAtLeast(0L),
                                0
                            )
                            extractor.advance()
                        }
                    }
                }

                when (val outputIndex = decoder.dequeueOutputBuffer(
                    bufferInfo,
                    MAX_DECODE_TIMEOUT_US
                )) {
                    MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        outputFormat = decoder.outputFormat
                    }

                    MediaCodec.INFO_TRY_AGAIN_LATER -> Unit

                    else -> {
                        if (outputIndex >= 0) {
                            if (bufferInfo.size > 0) {
                                val outputBuffer = decoder.getOutputBuffer(outputIndex)
                                if (outputBuffer != null) {
                                    outputBuffer.position(bufferInfo.offset)
                                    outputBuffer.limit(bufferInfo.offset + bufferInfo.size)
                                    val pcm = outputToMono16(outputBuffer, outputFormat)
                                    if (pcm.isNotEmpty()) {
                                        val remaining = maxFrames - writtenFrames
                                        if (remaining > 0) {
                                            val take = min(pcm.size.toLong(), remaining).toInt()
                                            val chunk = if (take == pcm.size) {
                                                pcm
                                            } else {
                                                pcm.copyOf(take)
                                            }
                                            if (!nativeFeed(handle, chunk)) {
                                                throw IllegalStateException(
                                                    "Не удалось обработать аудио"
                                                )
                                            }
                                            writtenFrames += take.toLong()
                                        }
                                    }
                                }
                            }
                            decoder.releaseOutputBuffer(outputIndex, false)
                            if ((bufferInfo.flags and
                                    MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0
                            ) {
                                outputDone = true
                            }
                            if (writtenFrames >= maxFrames) {
                                outputDone = true
                            }
                        }
                    }
                }
            }

            val encoded = nativeFinish(handle)
                ?: throw IllegalStateException("Акустический отпечаток пуст")
            val decodedMs = if (sampleRate > 0) {
                (writtenFrames * 1000L / sampleRate).toInt()
            } else {
                0
            }
            return mapOf(
                "fingerprint" to encoded,
                "durationMs" to if (sourceDurationMs > 0) sourceDurationMs else decodedMs,
                "decodedMs" to decodedMs,
                "sampleRate" to sampleRate,
                "channels" to 1
            )
        } finally {
            if (handle != 0L) {
                runCatching { nativeDestroy(handle) }
            }
            if (codecStarted) {
                runCatching { codec?.stop() }
            }
            runCatching { codec?.release() }
            runCatching { extractor.release() }
        }
    }

    private fun openExtractor(extractor: MediaExtractor, path: String) {
        when {
            path.startsWith("content://") -> {
                extractor.setDataSource(context, Uri.parse(path), null)
            }

            path.startsWith("file://") -> {
                val filePath = Uri.parse(path).path
                    ?: throw IllegalArgumentException("Некорректный путь к файлу")
                openExtractorFile(extractor, filePath)
            }

            else -> openExtractorFile(extractor, path)
        }
    }

    private fun openExtractorFile(extractor: MediaExtractor, path: String) {
        val file = File(path)
        if (!file.exists() || !file.canRead()) {
            throw IllegalArgumentException("Файл недоступен для чтения")
        }
        extractor.setDataSource(file.absolutePath)
    }

    /**
     * Convert MediaCodec output to mono 16-bit PCM.
     *
     * MediaCodec normally emits 16-bit PCM. Float output is converted as well,
     * and multichannel output is averaged so Chromaprint always receives mono.
     */
    private fun outputToMono16(buffer: ByteBuffer, format: MediaFormat): ShortArray {
        val encoding = if (format.containsKey(MediaFormat.KEY_PCM_ENCODING)) {
            format.getInteger(MediaFormat.KEY_PCM_ENCODING)
        } else {
            AudioFormat.ENCODING_PCM_16BIT
        }
        val channels = if (format.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
            format.getInteger(MediaFormat.KEY_CHANNEL_COUNT).coerceAtLeast(1)
        } else {
            1
        }
        buffer.order(ByteOrder.LITTLE_ENDIAN)

        return when (encoding) {
            AudioFormat.ENCODING_PCM_FLOAT -> {
                val floats = buffer.asFloatBuffer()
                val frames = floats.remaining() / channels
                val output = ShortArray(frames)
                var index = 0
                for (frame in 0 until frames) {
                    var sum = 0.0
                    for (channel in 0 until channels) {
                        sum += floats.get(index++)
                    }
                    val mono = (sum / channels * 32767.0)
                        .coerceIn(-32768.0, 32767.0)
                    output[frame] = mono.toInt().toShort()
                }
                output
            }

            AudioFormat.ENCODING_PCM_8BIT -> {
                val frames = buffer.remaining() / channels
                val output = ShortArray(frames)
                for (frame in 0 until frames) {
                    var sum = 0
                    for (channel in 0 until channels) {
                        sum += (buffer.get().toInt() and 0xFF) - 128
                    }
                    output[frame] = ((sum / channels) * 256).toShort()
                }
                output
            }

            else -> {
                val shorts = buffer.asShortBuffer()
                val frames = shorts.remaining() / channels
                val output = ShortArray(frames)
                var index = 0
                for (frame in 0 until frames) {
                    var sum = 0
                    for (channel in 0 until channels) {
                        sum += shorts.get(index++).toInt()
                    }
                    output[frame] = (sum / channels).toShort()
                }
                output
            }
        }
    }

    private class CancelledException : RuntimeException()

    private external fun nativeCreate(): Long
    private external fun nativeStart(handle: Long, sampleRate: Int, channels: Int): Boolean
    private external fun nativeFeed(handle: Long, samples: ShortArray): Boolean
    private external fun nativeFinish(handle: Long): String?
    private external fun nativeDestroy(handle: Long)
    private external fun nativeGroup(
        fingerprints: String,
        durations: String,
        threshold: Float,
        maxShift: Int
    ): IntArray
    private external fun nativeSimilarity(left: String, right: String): Float
    private external fun nativeVersion(): String?
}
