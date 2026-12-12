package com.example.audio_player

import android.app.Activity
import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.ContentUris
import android.content.Intent
import android.content.IntentSender
import android.net.Uri
import android.os.Build
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.system.Os
import android.system.OsConstants
import java.io.File
import java.io.FileInputStream
import java.io.InputStream
import java.security.MessageDigest
import org.json.JSONArray
import org.json.JSONObject
import com.ryanheise.audioservice.AudioServiceActivity
import com.example.audio_player.widget.WidgetState
import com.example.audio_player.widget.WidgetBridge
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : AudioServiceActivity() {

    /** Ожидающий ответ Dart-вызова deleteTrack (ждём подтверждения в диалоге). */
    private var pendingDeleteResult: MethodChannel.Result? = null
    private var pendingBatchDeleteResult: MethodChannel.Result? = null
    private var pendingBatchDeleteIds: List<Long> = emptyList()
    private var pendingFolderResult: MethodChannel.Result? = null
    private var mediaToolsChannel: MethodChannel? = null

    @Volatile
    private var organizerBusy = false

    @Volatile
    private var organizerCancelRequested = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, DELETE_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "deleteTrack" -> {
                        val path = call.argument<String>("path")
                        val id = (call.argument<Number>("id") ?: -1).toLong()
                        if (path == null && id <= 0) {
                            result.success(false)
                        } else if (Build.VERSION.SDK_INT >= 30) {
                            // ФИКС (High): раньше result.success(true) отправлялся
                            // СРАЗУ после запуска системного диалога, поэтому Dart
                            // убирал трек из библиотеки/очереди даже при «Отмена».
                            // Теперь ответ уходит только из onActivityResult.
                            onDeleteRequested(id, path, result)
                        } else {
                            result.success(deleteImmediately(id, path))
                        }
                    }
                    "deleteTracks" -> {
                        val ids = call.argument<List<Number>>("ids")
                            ?.map { it.toLong() }
                            ?: emptyList()
                        val paths = call.argument<List<String>>("paths")
                            ?: emptyList()
                        if (Build.VERSION.SDK_INT >= 30) {
                            onDeleteBatchRequested(ids, paths, result)
                        } else {
                            result.success(deleteImmediatelyBatch(ids, paths))
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        val mediaTools = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            MEDIA_TOOLS_CHANNEL,
        )
        mediaToolsChannel = mediaTools
        mediaTools.setMethodCallHandler { call, result ->
            when (call.method) {
                "hashUri" -> {
                    val uri = call.argument<String>("uri")
                    if (uri.isNullOrEmpty()) {
                        result.success(null)
                    } else {
                        Thread {
                            val hash = hashContentUri(uri)
                            runOnUiThread {
                                try {
                                    result.success(hash)
                                } catch (_: Exception) {
                                }
                            }
                        }.start()
                    }
                }
                "pickFolder" -> pickOrganizerFolder(result)
                "copyTracks" -> {
                    val treeUri = call.argument<String>("treeUri")
                    val rawFiles = call.argument<List<*>>("files") ?: emptyList<Any>()
                    if (treeUri.isNullOrEmpty() || rawFiles.isEmpty()) {
                        result.success(
                            mapOf(
                                "ok" to false,
                                "error" to "empty",
                                "copied" to emptyList<Any>(),
                                "failed" to emptyList<Any>(),
                            ),
                        )
                    } else {
                        startOrganizerCopy(treeUri, rawFiles, result)
                    }
                }
                "cancelOrganizer" -> {
                    organizerCancelRequested = true
                    result.success(true)
                }
                "verifyOrganizerCopies" -> {
                    val files = call.argument<List<*>>("files").orEmpty()
                    Thread {
                        val valid = verifyOrganizerCopies(files)
                        runOnUiThread { result.success(valid) }
                    }.start()
                }
                "writeQuarantineManifest" -> {
                    val treeUri = call.argument<String>("treeUri")
                    val rawEntries =
                        call.argument<List<*>>("entries") ?: emptyList<Any>()
                    if (treeUri.isNullOrEmpty() || rawEntries.isEmpty()) {
                        result.success(mapOf("ok" to false, "error" to "empty"))
                    } else {
                        Thread {
                            val response = try {
                                writeQuarantineManifest(treeUri, rawEntries)
                            } catch (e: Exception) {
                                mapOf(
                                    "ok" to false,
                                    "error" to (e.message ?: "manifest_failed"),
                                )
                            }
                            runOnUiThread {
                                try {
                                    result.success(response)
                                } catch (_: Exception) {
                                }
                            }
                        }.start()
                    }
                }
                "readQuarantineManifest" -> {
                    val treeUri = call.argument<String>("treeUri")
                    if (treeUri.isNullOrEmpty()) {
                        result.success(mapOf("ok" to false, "error" to "empty"))
                    } else {
                        Thread {
                            val response = try {
                                readQuarantineManifest(treeUri)
                            } catch (e: Exception) {
                                mapOf(
                                    "ok" to false,
                                    "error" to (e.message ?: "manifest_failed"),
                                )
                            }
                            runOnUiThread {
                                try {
                                    result.success(response)
                                } catch (_: Exception) {
                                }
                            }
                        }.start()
                    }
                }
                "apiLevel" -> result.success(Build.VERSION.SDK_INT)
                else -> result.notImplemented()
            }
        }
        val acousticChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            AcousticFingerprintBridge.CHANNEL,
        )
        val acousticBridge = AcousticFingerprintBridge(applicationContext) {
            try {
                acousticChannel.invokeMethod("cancelRequested", null)
            } catch (_: Exception) {
            }
        }
        acousticChannel.setMethodCallHandler(acousticBridge)
        val widgetChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, WIDGET_CHANNEL)
        WidgetBridge.channel = widgetChannel
        widgetChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "update" -> {
                    WidgetState.update(
                        title = call.argument<String>("title") ?: "NeonWave",
                        artist = call.argument<String>("artist") ?: "",
                        playing = call.argument<Boolean>("playing") ?: false,
                        favorite = call.argument<Boolean>("favorite") ?: false,
                        shuffle = call.argument<Boolean>("shuffle") ?: false,
                        repeat = (call.argument<Number>("repeat") ?: 0).toInt(),
                        positionMs = (call.argument<Number>("positionMs") ?: 0).toInt(),
                        durationMs = (call.argument<Number>("durationMs") ?: 0).toInt(),
                        artBytes = call.argument<ByteArray>("artBytes"),
                    )
                    WidgetState.pushAll(this)
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, RESCUE_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "load" -> result.success(loadRescueState())
                    "save" -> {
                        val state = call.argument<String>("state")
                        val savedAt = (call.argument<Number>("savedAt") ?: 0).toLong()
                        result.success(
                            state != null && state.isNotEmpty() &&
                                writeRescueState(state, savedAt)
                        )
                    }
                    "log" -> {
                        val file = diagnosticFile()
                        result.success(
                            if (file.exists()) file.readText() else ""
                        )
                    }
                    else -> result.notImplemented()
                }
            }
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, WAVE_CHANNEL)
            .setStreamHandler(AudioVisualizerBridge())

        val bridge = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, BRIDGE_CHANNEL)
        bridgeChannel = bridge
        bridge.setMethodCallHandler { call, result ->
            when (call.method) {
                "getPendingAutoplay" -> {
                    val pending = pendingAutoplay
                    pendingAutoplay = null
                    result.success(pending)
                }
                else -> result.notImplemented()
            }
        }
        // Холодный старт с командой: Dart заберёт через getPendingAutoplay.
        extractAutoplay(intent)?.let { pendingAutoplay = it }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        extractAutoplay(intent)?.let { args ->
            pendingAutoplay = args
            try {
                bridgeChannel?.invokeMethod("autoplay", args)
            } catch (_: Exception) {
            }
        }
    }

    private fun extractAutoplay(intent: Intent?): Map<String, Any?>? {
        if (intent?.action != ACTION_AUTOPLAY) return null
        return mapOf(
            "playlist" to intent.getStringExtra("playlist"),
            "source" to (intent.getStringExtra("source") ?: ""),
        )
    }

    /** Android 11+ (API 30+): системный диалог; ответ придёт в onActivityResult. */
    private fun onDeleteRequested(id: Long, path: String?, result: MethodChannel.Result) {
        val uri = getMediaUri(id, path)
        if (uri == null) {
            result.success(false)
            return
        }
        if (pendingDeleteResult != null || pendingBatchDeleteResult != null) {
            // Уже открыт один диалог — второй запрос не поддерживаем.
            result.success(false)
            return
        }
        try {
            pendingDeleteResult = result
            val pendingIntent = MediaStore.createDeleteRequest(contentResolver, listOf(uri))
            startIntentSenderForResult(
                pendingIntent.intentSender,
                DELETE_REQUEST_CODE,
                null,
                0,
                0,
                0,
            )
        } catch (e: Exception) {
            pendingDeleteResult = null
            result.success(false)
        }
    }

    /** Android 11+: request one system confirmation for the selected files. */
    private fun onDeleteBatchRequested(
        ids: List<Long>,
        paths: List<String>,
        result: MethodChannel.Result,
    ) {
        if (pendingDeleteResult != null || pendingBatchDeleteResult != null) {
            result.success(emptyList<Long>())
            return
        }
        val resolved = ids.mapIndexedNotNull { index, id ->
            val path = paths.getOrNull(index)
            getMediaUri(id, path)?.let { id to it }
        }
        if (resolved.isEmpty()) {
            result.success(emptyList<Long>())
            return
        }
        try {
            val request = MediaStore.createDeleteRequest(
                contentResolver,
                resolved.map { it.second },
            )
            pendingBatchDeleteIds = resolved.map { it.first }
            pendingBatchDeleteResult = result
            startIntentSenderForResult(
                request.intentSender,
                DELETE_REQUEST_CODE,
                null,
                0,
                0,
                0,
            )
        } catch (_: Exception) {
            pendingBatchDeleteIds = emptyList()
            pendingBatchDeleteResult = null
            result.success(emptyList<Long>())
        }
    }

    private fun pickOrganizerFolder(result: MethodChannel.Result) {
        if (pendingFolderResult != null) {
            result.success(null)
            return
        }
        try {
            pendingFolderResult = result
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                addFlags(Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
            }
            startActivityForResult(intent, FOLDER_REQUEST_CODE)
        } catch (_: Exception) {
            pendingFolderResult = null
            result.success(null)
        }
    }

    private fun describeTree(uri: Uri): Map<String, Any?> {
        return try {
            val documentId = DocumentsContract.getTreeDocumentId(uri)
            val path = if (documentId.contains(':')) {
                documentId.substringAfter(':')
            } else {
                documentId
            }
            val name = path.substringAfterLast('/').ifEmpty { path }
            mapOf("uri" to uri.toString(), "name" to name, "path" to path)
        } catch (_: Exception) {
            mapOf(
                "uri" to uri.toString(),
                "name" to (uri.lastPathSegment ?: ""),
                "path" to "",
            )
        }
    }

    private fun startOrganizerCopy(
        treeUri: String,
        rawFiles: List<*>,
        result: MethodChannel.Result,
    ) {
        if (organizerBusy) {
            result.success(
                mapOf(
                    "ok" to false,
                    "error" to "busy",
                    "copied" to emptyList<Any>(),
                    "failed" to emptyList<Any>(),
                ),
            )
            return
        }
        organizerBusy = true
        organizerCancelRequested = false
        Thread {
            val report = try {
                copyFilesToTree(treeUri, rawFiles)
            } catch (e: Exception) {
                mapOf(
                    "ok" to false,
                    "error" to (e.message ?: "copy_failed"),
                    "copied" to emptyList<Any>(),
                    "failed" to emptyList<Any>(),
                )
            }
            runOnUiThread {
                organizerBusy = false
                try {
                    result.success(report)
                } catch (_: Exception) {
                }
            }
        }.start()
    }

    private fun copyFilesToTree(
        treeUriString: String,
        rawFiles: List<*>,
    ): Map<String, Any?> {
        val copied = mutableListOf<Map<String, Any?>>()
        val skipped = mutableListOf<Map<String, Any?>>()
        val failed = mutableListOf<Map<String, Any?>>()
        val treeUri = Uri.parse(treeUriString)
        val hasWritePermission = contentResolver.persistedUriPermissions.any {
            it.uri == treeUri && it.isWritePermission
        }
        if (!hasWritePermission) {
            return mapOf(
                "ok" to false,
                "error" to "permission",
                "copied" to copied,
                "skipped" to skipped,
                "failed" to failed,
            )
        }

        val parentDocumentId = try {
            DocumentsContract.getTreeDocumentId(treeUri)
        } catch (e: Exception) {
            return mapOf(
                "ok" to false,
                "error" to "tree",
                "copied" to copied,
                "skipped" to skipped,
                "failed" to failed,
            )
        }
        val parentUri = DocumentsContract.buildDocumentUriUsingTree(
            treeUri,
            parentDocumentId,
        )
        val existing = try {
            childEntries(treeUri, parentDocumentId)
        } catch (_: Exception) {
            mutableMapOf<String, ExistingChild>()
        }

        val total = rawFiles.size
        val totalBytes = rawFiles.sumOf {
            ((it as? Map<*, *>)?.get("size") as? Number)?.toLong() ?: 0L
        }
        var done = 0
        var bytesDone = 0L
        val sourceMediaUris by lazy {
            rawFiles.map { raw ->
                val item = raw as? Map<*, *> ?: return@map null
                val id = (item["id"] as? Number)?.toLong() ?: return@map null
                getMediaUri(id, item["path"] as? String)
            }
        }
        val sourceIdentities by lazy {
            rawFiles.map { (it as? Map<*, *>)?.let(::sourceIdentity) }
        }
        val sourceMediaUriSet by lazy { sourceMediaUris.toSet() }
        val sourceIdentitySet by lazy { sourceIdentities.toSet() }
        sendOrganizerProgress(0, total, "", 0L, totalBytes)

        for ((index, raw) in rawFiles.withIndex()) {
            if (organizerCancelRequested) break
            val item = raw as? Map<*, *> ?: continue
            val id = (item["id"] as? Number)?.toLong() ?: -1L
            val rawName = (item["name"] as? String)
                ?: (item["path"] as? String)?.substringAfterLast('/')
                ?: "track"
            val expectedSize = (item["size"] as? Number)?.toLong() ?: 0L
            val sanitized = sanitizeName(rawName)

            // SAF и MediaStore могут ссылаться на один файл разными URI.
            // В обработанную партию попадают только независимые копии.
            val existingMatch = existing[sanitized.lowercase()]
            val existingIdentity = existingMatch?.let { documentIdentity(it.uri) }
            val existingMediaUri = existingMatch?.let { mediaUriForDocument(it.uri) }
            val sameSource = (existingIdentity != null &&
                existingIdentity == sourceIdentities[index]) ||
                (existingMediaUri != null && existingMediaUri == sourceMediaUris[index])
            if (sameSource) {
                failed.add(mapOf("id" to id, "name" to sanitized,
                    "error" to "Источник уже находится в папке назначения"))
                done++
                sendOrganizerProgress(done, total, sanitized, bytesDone, totalBytes)
                continue
            }
            if (expectedSize > 0 && existingMatch != null &&
                existingMatch.size == expectedSize && existingIdentity != null &&
                null !in sourceIdentitySet && existingIdentity !in sourceIdentitySet &&
                (existingMediaUri == null || existingMediaUri !in sourceMediaUriSet)
            ) {
                var sourceHash: ByteArray? = null
                val sameContent = try {
                    sourceHash = digestOfSource(item)
                    digestOf(existingMatch.uri).contentEquals(sourceHash)
                } catch (_: OrganizerCancelled) {
                    break
                } catch (_: Exception) {
                    false
                }
                if (sameContent) {
                    skipped.add(
                        mapOf(
                            "id" to id,
                            "name" to existingMatch.name,
                            "uri" to existingMatch.uri.toString(),
                            "bytes" to expectedSize,
                            "sha256" to (sourceHash?.toHex() ?: ""),
                        ),
                    )
                    bytesDone += expectedSize
                    done++
                    sendOrganizerProgress(
                        done,
                        total,
                        existingMatch.name,
                        bytesDone,
                        totalBytes,
                    )
                    continue
                }
            }

            val displayName = uniqueName(sanitized, existing)
            var destination: Uri? = null
            var bytes = 0L

            try {
                checkOrganizerCancelled()
                val created = DocumentsContract.createDocument(
                    contentResolver,
                    parentUri,
                    mimeFor(displayName),
                    displayName,
                ) ?: throw IllegalStateException("Не удалось создать файл")
                destination = created

                val sourceDigest = MessageDigest.getInstance("SHA-256")
                var lastReport = 0L
                val input = openSource(item)
                    ?: throw IllegalStateException("Нет доступа к источнику")
                input.use { source ->
                    val output = contentResolver.openOutputStream(created, "w")
                        ?: throw IllegalStateException("Нет доступа к папке")
                    output.use { target ->
                        val buffer = ByteArray(128 * 1024)
                        while (true) {
                            checkOrganizerCancelled()
                            val read = source.read(buffer)
                            if (read <= 0) break
                            target.write(buffer, 0, read)
                            sourceDigest.update(buffer, 0, read)
                            bytes += read
                            bytesDone += read
                            if (bytes - lastReport >= 512 * 1024) {
                                lastReport = bytes
                                sendOrganizerProgress(
                                    done,
                                    total,
                                    displayName,
                                    bytesDone,
                                    totalBytes,
                                )
                            }
                        }
                    }
                }

                if (expectedSize > 0 && bytes != expectedSize) {
                    throw IllegalStateException("Размер копии не совпал")
                }
                val sourceHash = sourceDigest.digest()
                if (!digestOf(created).contentEquals(sourceHash)) {
                    throw IllegalStateException("SHA-256 копии не совпал")
                }
                checkOrganizerCancelled()

                existing[displayName.lowercase()] =
                    ExistingChild(displayName, bytes, created)
                requestMediaScan(treeUri, created)
                copied.add(
                    mapOf(
                        "id" to id,
                        "name" to displayName,
                        "uri" to created.toString(),
                        "bytes" to bytes,
                        "sha256" to sourceHash.toHex(),
                    ),
                )
            } catch (e: Exception) {
                val target = destination
                if (target != null) {
                    try {
                        DocumentsContract.deleteDocument(contentResolver, target)
                    } catch (_: Exception) {
                    }
                }
                bytesDone -= bytes
                if (e is OrganizerCancelled) break
                failed.add(
                    mapOf(
                        "id" to id,
                        "name" to displayName,
                        "error" to (e.message ?: "ошибка копирования"),
                    ),
                )
            }

            done++
            sendOrganizerProgress(done, total, displayName, bytesDone, totalBytes)
        }

        return mapOf(
            "ok" to true,
            "cancelled" to organizerCancelRequested,
            "copied" to copied,
            "skipped" to skipped,
            "failed" to failed,
            "total" to total,
            "bytes" to bytesDone,
        )
    }

    /**
     * Дописывает записи в manifest.json выбранной папки карантина.
     *
     * Журнал приложения остаётся основным: manifest нужен для переносимости
     * (оригинальный путь, URI копии, размер, SHA-256 и дата). Существующие
     * записи сохраняются, дубликаты по URI не добавляются.
     */
    private fun writeQuarantineManifest(
        treeUriString: String,
        rawEntries: List<*>,
    ): Map<String, Any?> {
        val treeUri = Uri.parse(treeUriString)
        val hasWritePermission = contentResolver.persistedUriPermissions.any {
            it.uri == treeUri && it.isWritePermission
        }
        if (!hasWritePermission) {
            return mapOf("ok" to false, "error" to "permission")
        }
        val parentDocumentId = try {
            DocumentsContract.getTreeDocumentId(treeUri)
        } catch (_: Exception) {
            return mapOf("ok" to false, "error" to "tree")
        }
        val parentUri = DocumentsContract.buildDocumentUriUsingTree(
            treeUri,
            parentDocumentId,
        )
        val existing = try {
            childEntries(treeUri, parentDocumentId)
        } catch (_: Exception) {
            mutableMapOf<String, ExistingChild>()
        }
        val manifestChild = existing["manifest.json"]
        val entries = JSONArray()
        val seen = mutableSetOf<String>()

        if (manifestChild != null) {
            try {
                val text = contentResolver.openInputStream(manifestChild.uri)
                    ?.bufferedReader(Charsets.UTF_8)
                    ?.use { it.readText() }
                if (!text.isNullOrEmpty()) {
                    val old = JSONObject(text).optJSONArray("entries")
                    if (old != null) {
                        for (index in 0 until old.length()) {
                            val item = old.optJSONObject(index) ?: continue
                            val uri = item.optString("uri")
                            if (uri.isEmpty() || !seen.add(uri)) continue
                            entries.put(item)
                        }
                    }
                }
            } catch (_: Exception) {
                // Повреждённый manifest заменяем новым, копии не трогаем.
            }
        }

        for (raw in rawEntries) {
            val item = raw as? Map<*, *> ?: continue
            val uri = item["uri"]?.toString().orEmpty()
            if (uri.isEmpty() || !seen.add(uri)) continue
            entries.put(
                JSONObject()
                    .put("uri", uri)
                    .put(
                        "originalPath",
                        item["originalPath"]?.toString() ?: "",
                    )
                    .put(
                        "originalUri",
                        item["originalUri"]?.toString() ?: "",
                    )
                    .put("fileName", item["fileName"]?.toString() ?: "")
                    .put(
                        "size",
                        (item["size"] as? Number)?.toLong() ?: 0L,
                    )
                    .put("sha256", item["sha256"]?.toString() ?: "")
                    .put(
                        "movedAt",
                        (item["movedAt"] as? Number)?.toLong()
                            ?: System.currentTimeMillis(),
                    ),
            )
        }

        val payload = JSONObject()
            .put("schema", 1)
            .put("updatedAt", System.currentTimeMillis())
            .put("entries", entries)
        val bytes = payload.toString(2).toByteArray(Charsets.UTF_8)
        val target = manifestChild?.uri ?: DocumentsContract.createDocument(
            contentResolver,
            parentUri,
            "application/json",
            "manifest.json",
        ) ?: throw IllegalStateException("Не удалось создать manifest.json")
        val bytesWritten = try {
            var output = try {
                contentResolver.openOutputStream(target, "wt")
            } catch (_: Exception) {
                null
            }
            if (output == null) {
                output = contentResolver.openOutputStream(target, "w")
            }
            output?.use {
                it.write(bytes)
            } ?: throw IllegalStateException("Нет доступа к manifest.json")
            bytes.size
        } catch (e: Exception) {
            throw IllegalStateException(
                e.message ?: "Не удалось записать manifest.json",
            )
        }
        return mapOf("ok" to true, "entries" to entries.length(), "bytes" to bytesWritten)
    }

    private fun ByteArray.toHex(): String =
        joinToString("") { (it.toInt() and 0xff).toString(16).padStart(2, '0') }

    /**
     * Читает manifest.json из корня выбранной папки карантина. Используется
     * для восстановления журнала на новом устройстве/после сброса данных.
     */
    private fun readQuarantineManifest(
        treeUriString: String,
    ): Map<String, Any?> {
        val treeUri = Uri.parse(treeUriString)
        val hasReadPermission = contentResolver.persistedUriPermissions.any {
            it.uri == treeUri && it.isReadPermission
        }
        if (!hasReadPermission) {
            return mapOf("ok" to false, "error" to "permission")
        }
        val parentDocumentId = try {
            DocumentsContract.getTreeDocumentId(treeUri)
        } catch (_: Exception) {
            return mapOf("ok" to false, "error" to "tree")
        }
        val existing = try {
            childEntries(treeUri, parentDocumentId)
        } catch (_: Exception) {
            return mapOf("ok" to false, "error" to "tree")
        }
        val manifestChild = existing["manifest.json"]
            ?: return mapOf("ok" to false, "error" to "missing")
        val text = try {
            contentResolver.openInputStream(manifestChild.uri)
                ?.bufferedReader(Charsets.UTF_8)
                ?.use { it.readText() }
        } catch (_: Exception) {
            null
        }
        if (text.isNullOrEmpty()) {
            return mapOf("ok" to false, "error" to "corrupt")
        }
        val payload = try {
            JSONObject(text)
        } catch (_: Exception) {
            return mapOf("ok" to false, "error" to "corrupt")
        }
        val rawEntries = payload.optJSONArray("entries")
            ?: return mapOf("ok" to true, "entries" to emptyList<Any>())
        val entries = mutableListOf<Map<String, Any?>>()
        for (index in 0 until rawEntries.length()) {
            val item = rawEntries.optJSONObject(index) ?: continue
            val uri = item.optString("uri").ifEmpty {
                item.optString("quarantineUri")
            }
            if (uri.isEmpty()) continue
            entries.add(
                mapOf(
                    "uri" to uri,
                    "originalPath" to item.optString("originalPath"),
                    "originalUri" to item.optString("originalUri"),
                    "fileName" to item.optString("fileName"),
                    "size" to item.optLong("size"),
                    "sha256" to item.optString("sha256"),
                    "movedAt" to item.optLong("movedAt"),
                ),
            )
        }
        return mapOf("ok" to true, "entries" to entries)
    }

    private fun openSource(item: Map<*, *>): InputStream? {
        val uriString = item["uri"] as? String
        if (!uriString.isNullOrEmpty()) {
            try {
                contentResolver.openInputStream(Uri.parse(uriString))?.let {
                    return it
                }
            } catch (_: Exception) {
            }
        }
        val path = item["path"] as? String
        if (!path.isNullOrEmpty()) {
            try {
                return FileInputStream(File(path))
            } catch (_: Exception) {
            }
        }
        return null
    }

    private class OrganizerCancelled : Exception()

    private fun checkOrganizerCancelled() {
        if (organizerCancelRequested) throw OrganizerCancelled()
    }

    private fun documentIdentity(uri: Uri): Pair<Long, Long>? = try {
        contentResolver.openFileDescriptor(uri, "r")?.use { descriptor ->
            val stat = Os.fstat(descriptor.fileDescriptor)
            if (OsConstants.S_ISREG(stat.st_mode)) stat.st_dev to stat.st_ino else null
        }
    } catch (_: Exception) {
        null
    }

    private fun mediaUriForDocument(uri: Uri): Uri? {
        if (Build.VERSION.SDK_INT < 29) return null
        return try {
            val media = MediaStore.getMediaUri(this, uri) ?: return null
            getMediaUri(ContentUris.parseId(media), null)
        } catch (_: Exception) {
            null
        }
    }

    private fun sourceIdentity(item: Map<*, *>): Pair<Long, Long>? {
        val uri = (item["uri"] as? String)?.takeIf { it.isNotEmpty() }
        if (uri != null) return documentIdentity(Uri.parse(uri))
        val path = (item["path"] as? String)?.takeIf { it.isNotEmpty() } ?: return null
        return try {
            val stat = Os.stat(path)
            if (OsConstants.S_ISREG(stat.st_mode)) stat.st_dev to stat.st_ino else null
        } catch (_: Exception) {
            null
        }
    }

    private fun verifyOrganizerCopies(files: List<*>): List<Long> {
        val sources = files.filterIsInstance<Map<*, *>>().mapNotNull { item ->
            val id = (item["id"] as? Number)?.toLong() ?: return@mapNotNull null
            val source = getMediaUri(id, item["path"] as? String) ?: return@mapNotNull null
            Triple(id, source, item)
        }
        val identities = sources.map { documentIdentity(it.second) }.toSet()
        val sourceUris = sources.map { it.second }.toSet()
        return sources.mapNotNull { (id, source, item) ->
            val copy = (item["copyUri"] as? String)?.takeIf { it.isNotEmpty() }
                ?.let(Uri::parse) ?: return@mapNotNull null
            val expected = item["sha256"] as? String ?: return@mapNotNull null
            try {
                val identity = documentIdentity(copy)
                val mediaUri = mediaUriForDocument(copy)
                if (identity == null || null in identities || identity in identities ||
                    (mediaUri != null && mediaUri in sourceUris)
                ) return@mapNotNull null
                if (digestOf(copy, cancellable = false).toHex() == expected &&
                    digestOf(source, cancellable = false).toHex() == expected
                ) id else null
            } catch (_: Exception) {
                null
            }
        }
    }

    private fun digestOf(uri: Uri, cancellable: Boolean = true): ByteArray {
        val digest = MessageDigest.getInstance("SHA-256")
        val input = contentResolver.openInputStream(uri)
            ?: throw IllegalStateException("Копия недоступна для проверки")
        input.use { source ->
            val buffer = ByteArray(128 * 1024)
            while (true) {
                if (cancellable) checkOrganizerCancelled()
                val read = source.read(buffer)
                if (read <= 0) break
                digest.update(buffer, 0, read)
            }
        }
        return digest.digest()
    }

    private fun digestOfSource(item: Map<*, *>): ByteArray {
        val digest = MessageDigest.getInstance("SHA-256")
        val input = openSource(item)
            ?: throw IllegalStateException("Нет доступа к источнику")
        input.use { source ->
            val buffer = ByteArray(128 * 1024)
            while (true) {
                checkOrganizerCancelled()
                val read = source.read(buffer)
                if (read <= 0) break
                digest.update(buffer, 0, read)
            }
        }
        return digest.digest()
    }

    private data class ExistingChild(
        val name: String,
        val size: Long,
        val uri: Uri,
    )

    private fun childEntries(
        treeUri: Uri,
        parentDocumentId: String,
    ): MutableMap<String, ExistingChild> {
        val children = mutableMapOf<String, ExistingChild>()
        val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(
            treeUri,
            parentDocumentId,
        )
        val projection = arrayOf(
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_SIZE,
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
        )
        contentResolver.query(
            childrenUri,
            projection,
            null,
            null,
            null,
        )?.use { cursor ->
            while (cursor.moveToNext()) {
                val name = cursor.getString(0) ?: continue
                val size = if (cursor.isNull(1)) -1L else cursor.getLong(1)
                val documentId = cursor.getString(2) ?: continue
                children[name.lowercase()] = ExistingChild(
                    name,
                    size,
                    DocumentsContract.buildDocumentUriUsingTree(
                        treeUri,
                        documentId,
                    ),
                )
            }
        }
        return children
    }

    private fun sanitizeName(raw: String): String {
        val cleaned = raw.replace(Regex("""[\\/:*?"<>|]"""), "_").trim()
        if (cleaned.isEmpty()) return "track"
        if (cleaned.length <= 180) return cleaned
        val dot = cleaned.lastIndexOf('.')
        return if (dot > 0) {
            cleaned.substring(0, 160) + cleaned.substring(dot)
        } else {
            cleaned.take(180)
        }
    }

    private fun uniqueName(
        original: String,
        existing: MutableMap<String, ExistingChild>,
    ): String {
        val dot = original.lastIndexOf('.')
        val base = if (dot > 0) original.substring(0, dot) else original
        val extension = if (dot > 0) original.substring(dot) else ""
        var candidate = original
        var counter = 2
        while (existing.containsKey(candidate.lowercase())) {
            candidate = "$base ($counter)$extension"
            counter++
        }
        // Резервируем имя до завершения копирования; размер -1 не даёт
        // ошибочно пропустить другой файл с тем же именем.
        existing[candidate.lowercase()] = ExistingChild(candidate, -1L, Uri.EMPTY)
        return candidate
    }

    /**
     * Просим MediaStore проиндексировать копию, созданную через SAF.
     * Работает только для основного хранилища; для SD-карты индексация
     * произойдёт при следующем системном сканировании.
     */
    private fun requestMediaScan(treeUri: Uri, documentUri: Uri) {
        try {
            val documentId = DocumentsContract.getDocumentId(documentUri)
            if (!documentId.startsWith("primary:")) return
            val relativePath = documentId.substringAfter(':')
            if (relativePath.isEmpty()) return
            val file = File(
                android.os.Environment.getExternalStorageDirectory(),
                relativePath,
            )
            if (!file.exists()) return
            android.media.MediaScannerConnection.scanFile(
                this,
                arrayOf(file.absolutePath),
                null,
                null,
            )
        } catch (_: Exception) {
        }
    }

    private fun mimeFor(name: String): String {
        return when (name.substringAfterLast('.', "").lowercase()) {
            "mp3" -> "audio/mpeg"
            "flac" -> "audio/flac"
            "wav" -> "audio/x-wav"
            "ogg", "opus" -> "audio/ogg"
            "m4a", "aac" -> "audio/mp4"
            "wma" -> "audio/x-ms-wma"
            else -> "application/octet-stream"
        }
    }

    private fun sendOrganizerProgress(
        done: Int,
        total: Int,
        current: String,
        bytesDone: Long,
        bytesTotal: Long,
    ) {
        val channel = mediaToolsChannel ?: return
        runOnUiThread {
            try {
                channel.invokeMethod(
                    "organizerProgress",
                    mapOf(
                        "done" to done,
                        "total" to total,
                        "current" to current,
                        "bytesDone" to bytesDone,
                        "bytesTotal" to bytesTotal,
                    ),
                )
            } catch (_: Exception) {
            }
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == FOLDER_REQUEST_CODE) {
            val pending = pendingFolderResult
            pendingFolderResult = null
            val uri = data?.data
            if (resultCode == Activity.RESULT_OK && uri != null) {
                try {
                    contentResolver.takePersistableUriPermission(
                        uri,
                        Intent.FLAG_GRANT_READ_URI_PERMISSION or
                            Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
                    )
                } catch (_: Exception) {
                }
                pending?.success(describeTree(uri))
            } else {
                pending?.success(null)
            }
            return
        }
        if (requestCode == DELETE_REQUEST_CODE) {
            val batch = pendingBatchDeleteResult
            if (batch != null) {
                val ids = if (resultCode == android.app.Activity.RESULT_OK) {
                    pendingBatchDeleteIds
                } else {
                    emptyList()
                }
                pendingBatchDeleteResult = null
                pendingBatchDeleteIds = emptyList()
                batch.success(ids)
                return
            }
            val pending = pendingDeleteResult
            pendingDeleteResult = null
            pending?.success(resultCode == android.app.Activity.RESULT_OK)
        }
    }

    override fun onDestroy() {
        // Скан живёт в Dart-изоляте. Если activity уничтожается, продолжать
        // его уже некому — убираем foreground-уведомление и сервис.
        AcousticScanService.stop(this)
        super.onDestroy()
    }

    /** SHA-256 содержимого content:// URI для проверки дублей. */
    private fun hashContentUri(uri: String): String? {
        return try {
            contentResolver.openInputStream(Uri.parse(uri))?.use { input ->
                val digest = MessageDigest.getInstance("SHA-256")
                val buffer = ByteArray(128 * 1024)
                while (true) {
                    val read = input.read(buffer)
                    if (read <= 0) break
                    digest.update(buffer, 0, read)
                }
                digest.digest().joinToString("") {
                    "%02x".format(it.toInt() and 0xff)
                }
            }
        } catch (_: Exception) {
            null
        }
    }

    /** Android 10 и ниже: удаляем сразу, диалога нет. */
    private fun deleteImmediately(id: Long, path: String?): Boolean {
        return try {
            val uri = getMediaUri(id, path)
            uri != null && contentResolver.delete(uri, null, null) > 0
        } catch (e: Exception) {
            false
        }
    }

    /** Android 10 and below: delete each selected MediaStore row directly. */
    private fun deleteImmediatelyBatch(ids: List<Long>, paths: List<String>): List<Long> {
        val deleted = mutableListOf<Long>()
        ids.forEachIndexed { index, id ->
            val path = paths.getOrNull(index)
            try {
                val uri = getMediaUri(id, path)
                if (uri != null && contentResolver.delete(uri, null, null) > 0) {
                    deleted.add(id)
                }
            } catch (_: Exception) {
                // Keep successfully deleted items in the result if one row fails.
            }
        }
        return deleted
    }

    /**
     * Uri записи в MediaStore. Сначала по `_ID`: `id` трека от on_audio_query —
     * это и есть MediaStore `_ID`, самый надёжный способ. Путь (колонка DATA)
     * используется только как фолбэк: она deprecated, и на части устройств
     * Android 11+ запись по DATA не находится.
     */
    private fun getMediaUri(id: Long, path: String?): android.net.Uri? {
        val collection = MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
        val selection: String
        val args: Array<String>
        if (id > 0) {
            selection = "${MediaStore.MediaColumns._ID}=?"
            args = arrayOf(id.toString())
        } else if (!path.isNullOrEmpty()) {
            selection = "${MediaStore.MediaColumns.DATA}=?"
            args = arrayOf(path)
        } else {
            return null
        }
        return try {
            contentResolver.query(
                collection,
                arrayOf(MediaStore.MediaColumns._ID),
                selection,
                args,
                null,
            )?.use { c ->
                if (c.moveToFirst()) {
                    ContentUris.withAppendedId(collection, c.getLong(0))
                } else {
                    null
                }
            }
        } catch (e: Exception) {
            null
        }
    }

    private fun stateDir(): File {
        val dir = getExternalMediaDirs()?.firstOrNull()
            ?: getExternalFilesDir(null)
            ?: filesDir
        if (!dir.exists()) dir.mkdirs()
        return dir
    }

    private fun stateFile(): File = File(stateDir(), "neonwave_rescue.json")

    private fun diagnosticFile(): File =
        File(stateDir(), "neonwave_diagnostics.log")

    private fun loadRescueState(): Map<String, Any?> {
        val diagnostics = getSharedPreferences("neonwave_diagnostics", MODE_PRIVATE)
        val launch = diagnostics.getInt("launch_count", 0) + 1
        diagnostics.edit().putInt("launch_count", launch).commit()

        val legacyPrefs = getSharedPreferences("FlutterSharedPreferences", MODE_PRIVATE)
        val legacy = mutableMapOf<String, Any?>()
        legacyPrefs.all.forEach { (rawKey, rawValue) ->
            val key = if (rawKey.startsWith("flutter.")) {
                rawKey.removePrefix("flutter.")
            } else {
                rawKey
            }
            legacy[key] = codecValue(rawValue)
        }

        val file = stateFile()
        val raw = try {
            if (file.exists()) file.readText() else null
        } catch (_: Exception) {
            null
        }
        val critical = mapOf(
            "ui_style" to legacy["ui_style"],
            "palette_mode" to legacy["palette_mode"],
            "sort_order" to legacy["sort_order"],
            "favorite_ids" to legacy["favorite_ids"],
        )
        val criticalKeys = listOf(
            "ui_style",
            "cinematic_theme",
            "palette_mode",
            "palette_custom",
            "theme_mode",
            "sort_order",
            "favorite_ids",
            "repeat_mode",
            "shuffle_mode",
            "x_boost",
        )
        val prefsSavedAt =
            (legacy["rescue_saved_at"] as? Number)?.toLong() ?: 0L
        val prefsHasAny = criticalKeys.any { legacy.containsKey(it) }
        appendDiagnostic(
            "load launch=$launch file=${file.exists()} " +
                "bytes=${if (file.exists()) file.length() else 0} " +
                "mtime=${file.lastModified()} prefsAt=$prefsSavedAt " +
                "prefsHasAny=$prefsHasAny prefs=$critical"
        )
        return mapOf(
            "state" to raw,
            "savedAt" to rescueSavedAt(raw, file),
            "prefsSavedAt" to prefsSavedAt,
            "prefsHasAny" to prefsHasAny,
            "path" to file.absolutePath,
            "launchCount" to launch,
            "legacy" to legacy,
        )
    }

    private fun writeRescueState(state: String, savedAt: Long): Boolean {
        return try {
            val file = stateFile()
            val temp = File(file.parentFile, "${file.name}.tmp")
            temp.writeText(state)
            if (!temp.renameTo(file)) {
                file.writeText(state)
                temp.delete()
            }
            file.setLastModified(savedAt)
            appendDiagnostic("save bytes=${state.length} at=$savedAt path=${file.absolutePath}")
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun rescueSavedAt(raw: String?, file: File): Long {
        val payloadTimestamp = raw?.let {
            runCatching { JSONObject(it).optLong("savedAt", 0L) }.getOrDefault(0L)
        } ?: 0L
        return payloadTimestamp.takeIf { it > 0L } ?: file.lastModified()
    }

    private fun appendDiagnostic(line: String) {
        try {
            val file = diagnosticFile()
            if (file.exists() && file.length() > 64_000) file.writeText("")
            file.appendText("${System.currentTimeMillis()} $line\n")
        } catch (_: Exception) {
        }
    }

    private fun codecValue(value: Any?): Any? = when (value) {
        is Set<*> -> value.map { it.toString() }
        else -> value
    }

    companion object {
        private const val DELETE_CHANNEL = "neonwave/deletion"
        private const val MEDIA_TOOLS_CHANNEL = "neonwave/media_tools"
        private const val WIDGET_CHANNEL = "neonwave/widgets"
        private const val WAVE_CHANNEL = "neonwave/wave"
        private const val BRIDGE_CHANNEL = "neonwave/bridge"
        private const val RESCUE_CHANNEL = "neonwave/rescue"
        private const val DELETE_REQUEST_CODE = 4831
        private const val FOLDER_REQUEST_CODE = 4832

        /** Внешняя команда автовоспроизведения (Mini-UNA): explicit intent, extra "playlist"? */
        const val ACTION_AUTOPLAY = "com.example.audio_player.AUTOPLAY"
    }

    private var bridgeChannel: MethodChannel? = null
    private var pendingAutoplay: Map<String, Any?>? = null
}
