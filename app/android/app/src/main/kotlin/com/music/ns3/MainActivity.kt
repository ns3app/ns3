package com.music.ns3

import android.app.NotificationManager
import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioManager
import android.media.audiofx.AudioEffect
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.MediaStore
import android.provider.Settings
import androidx.core.content.FileProvider
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : AudioServiceActivity() {
    private var pendingPermissionResult: MethodChannel.Result? = null
    private var pendingAudioPermissionResult: MethodChannel.Result? = null
    private var pendingImageResult: MethodChannel.Result? = null
    private var channel: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val methodChannel =
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.music.ns3/paths")
        channel = methodChannel
        methodChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "filesDir" -> result.success(filesDir.absolutePath)
                "cacheDir" -> result.success(cacheDir.absolutePath)
                "shareImage" -> {
                    val path = call.argument<String>("path") ?: ""
                    val text = call.argument<String>("text") ?: ""
                    result.success(shareImage(path, text))
                }
                "systemInfo" -> result.success(systemInfo())
                "requestNotificationPermission" -> requestNotificationPermission(result)
                "notificationStatus" -> result.success(notificationStatus())
                "openNotificationSettings" -> {
                    log("info", "opening notification settings")
                    openSettings(
                        Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                            .putExtra(Settings.EXTRA_APP_PACKAGE, packageName),
                    )
                    result.success(null)
                }
                "isIgnoringBatteryOptimizations" ->
                    result.success(isIgnoringBatteryOptimizations())
                "openBatteryOptimizationSettings" -> {
                    log("info", "opening battery optimization settings")
                    openSettings(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                    result.success(null)
                }
                "requestIgnoreBatteryOptimizations" -> {
                    requestIgnoreBatteryOptimizations()
                    result.success(null)
                }
                "getMediaVolume" -> result.success(getMediaVolume())
                "setMediaVolume" -> {
                    val value = (call.argument<Double>("volume") ?: 0.5).coerceIn(0.0, 1.0)
                    setMediaVolume(value)
                    result.success(getMediaVolume())
                }
                "openAudioOutput" -> {
                    openAudioOutput()
                    result.success(null)
                }
                "audioPermissionStatus" -> result.success(audioPermissionGranted())
                "requestAudioPermission" -> requestAudioPermission(result)
                "listDeviceAudio" -> listDeviceAudio(result)
                "broadcastAudioEffectSession" -> {
                    val sessionId = call.argument<Int>("sessionId") ?: 0
                    val open = call.argument<Boolean>("open") ?: true
                    broadcastAudioEffectSession(sessionId, open)
                    result.success(null)
                }
                "pickProfileImage" -> pickProfileImage(result)
                else -> result.notImplemented()
            }
        }
        log(
            "info",
            "MainActivity ready on ${Build.MANUFACTURER} ${Build.MODEL} " +
                "(Android ${Build.VERSION.RELEASE}, SDK ${Build.VERSION.SDK_INT})",
        )
    }

    /** Forward native events to the Dart-side AppLog. */
    private fun log(level: String, message: String) {
        try {
            channel?.invokeMethod("nativeLog", mapOf("level" to level, "message" to message))
        } catch (_: Exception) {}
    }

    private fun requestNotificationPermission(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < 33 || notificationPermissionGranted()) {
            result.success(notificationStatus())
            return
        }
        pendingPermissionResult?.success(notificationStatus())
        pendingPermissionResult = result
        log("info", "requesting POST_NOTIFICATIONS permission")
        requestPermissions(
            arrayOf(android.Manifest.permission.POST_NOTIFICATIONS),
            1001,
        )
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == 1001) {
            log("info", "POST_NOTIFICATIONS result: ${notificationStatus()}")
            pendingPermissionResult?.success(notificationStatus())
            pendingPermissionResult = null
        } else if (requestCode == 1002) {
            val granted = audioPermissionGranted()
            log("info", "audio storage permission result: $granted")
            pendingAudioPermissionResult?.success(granted)
            pendingAudioPermissionResult = null
        }
    }

    @Suppress("DEPRECATION")
    private fun pickProfileImage(result: MethodChannel.Result) {
        pendingImageResult?.success(null)
        pendingImageResult = result
        try {
            val intent = if (Build.VERSION.SDK_INT >= 33) {
                Intent(MediaStore.ACTION_PICK_IMAGES).apply {
                    type = "image/*"
                }
            } else {
                Intent(Intent.ACTION_GET_CONTENT).apply {
                    type = "image/*"
                    addCategory(Intent.CATEGORY_OPENABLE)
                }
            }
            startActivityForResult(intent, 1003)
        } catch (_: Exception) {
            try {
                val fallback = Intent(Intent.ACTION_GET_CONTENT).apply {
                    type = "image/*"
                    addCategory(Intent.CATEGORY_OPENABLE)
                }
                startActivityForResult(fallback, 1003)
            } catch (e: Exception) {
                log("warn", "pickProfileImage launch failed: ${e.message}")
                pendingImageResult?.success(null)
                pendingImageResult = null
            }
        }
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != 1003) return
        val callback = pendingImageResult ?: return
        pendingImageResult = null
        val uri = if (resultCode == RESULT_OK) data?.data else null
        if (uri == null) {
            callback.success(null)
            return
        }
        Thread {
            val bytes = try {
                val maxBytes = 20 * 1024 * 1024
                contentResolver.openInputStream(uri)?.use { input ->
                    val out = java.io.ByteArrayOutputStream()
                    val buf = ByteArray(16 * 1024)
                    var total = 0
                    while (true) {
                        val read = input.read(buf)
                        if (read <= 0) break
                        total += read
                        if (total > maxBytes) {
                            throw IllegalStateException("Photo too large")
                        }
                        out.write(buf, 0, read)
                    }
                    out.toByteArray()
                }
            } catch (e: Exception) {
                log("warn", "pickProfileImage read failed: ${e.message}")
                null
            }
            runOnUiThread { callback.success(bytes) }
        }.start()
    }

    private fun audioPermissionName(): String =
        if (Build.VERSION.SDK_INT >= 33) {
            android.Manifest.permission.READ_MEDIA_AUDIO
        } else {
            android.Manifest.permission.READ_EXTERNAL_STORAGE
        }

    private fun audioPermissionGranted(): Boolean =
        checkSelfPermission(audioPermissionName()) == PackageManager.PERMISSION_GRANTED

    private fun requestAudioPermission(result: MethodChannel.Result) {
        if (audioPermissionGranted()) {
            result.success(true)
            return
        }
        pendingAudioPermissionResult?.success(false)
        pendingAudioPermissionResult = result
        requestPermissions(arrayOf(audioPermissionName()), 1002)
    }

    private fun listDeviceAudio(result: MethodChannel.Result) {
        if (!audioPermissionGranted()) {
            result.success(emptyList<Map<String, Any>>())
            return
        }
        Thread {
            val items = ArrayList<Map<String, Any>>()
            try {
                val baseProjection = arrayOf(
                    MediaStore.Audio.Media._ID,
                    MediaStore.Audio.Media.TITLE,
                    MediaStore.Audio.Media.ARTIST,
                    MediaStore.Audio.Media.ALBUM,
                    MediaStore.Audio.Media.DURATION,
                    MediaStore.Audio.Media.DATA,
                    MediaStore.Audio.Media.DISPLAY_NAME,
                    MediaStore.Audio.Media.SIZE,
                    MediaStore.Audio.Media.MIME_TYPE,
                    MediaStore.Audio.Media.GENRE,
                    MediaStore.Audio.Media.TRACK,
                    MediaStore.Audio.Media.YEAR,
                    MediaStore.Audio.Media.COMPOSER,
                    MediaStore.Audio.Media.DATE_ADDED,
                    MediaStore.Audio.Media.DATE_MODIFIED,
                )
                val optionalProjection = arrayOf(
                    "album_artist",
                    "disc_number",
                    "num_tracks",
                )
                val selection = "${MediaStore.Audio.Media.IS_MUSIC} != 0"
                val sort = "${MediaStore.Audio.Media.DATE_ADDED} DESC"
                fun queryAudio(columns: Array<String>) =
                    contentResolver.query(
                        MediaStore.Audio.Media.EXTERNAL_CONTENT_URI,
                        columns,
                        selection,
                        null,
                        sort,
                    )
                val cursor = if (Build.VERSION.SDK_INT < 30) {
                    queryAudio(baseProjection)
                } else {
                    val extended = baseProjection + optionalProjection
                    val withIsrc = extended + "isrc"
                    try {
                        queryAudio(withIsrc)
                    } catch (e: Exception) {
                        log("warn", "MediaStore isrc column unavailable: ${e.message}")
                        try {
                            queryAudio(extended)
                        } catch (e2: Exception) {
                            log(
                                "warn",
                                "MediaStore extended columns unavailable: ${e2.message}",
                            )
                            queryAudio(baseProjection)
                        }
                    }
                }
                cursor?.use { cursor ->
                    val idCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media._ID)
                    val titleCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.TITLE)
                    val artistCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.ARTIST)
                    val albumCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.ALBUM)
                    val durCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.DURATION)
                    val dataCol = cursor.getColumnIndex(MediaStore.Audio.Media.DATA)
                    val displayCol = cursor.getColumnIndex(MediaStore.Audio.Media.DISPLAY_NAME)
                    val sizeCol = cursor.getColumnIndex(MediaStore.Audio.Media.SIZE)
                    val mimeCol = cursor.getColumnIndex(MediaStore.Audio.Media.MIME_TYPE)
                    val genreCol = cursor.getColumnIndex(MediaStore.Audio.Media.GENRE)
                    val trackCol = cursor.getColumnIndex(MediaStore.Audio.Media.TRACK)
                    val yearCol = cursor.getColumnIndex(MediaStore.Audio.Media.YEAR)
                    val composerCol = cursor.getColumnIndex(MediaStore.Audio.Media.COMPOSER)
                    val dateAddedCol = cursor.getColumnIndex(MediaStore.Audio.Media.DATE_ADDED)
                    val dateModifiedCol = cursor.getColumnIndex(MediaStore.Audio.Media.DATE_MODIFIED)
                    val isrcCol = cursor.getColumnIndex("isrc")
                    val albumArtistCol = cursor.getColumnIndex("album_artist")
                    val discCol = cursor.getColumnIndex("disc_number")
                    val numTracksCol = cursor.getColumnIndex("num_tracks")

                    fun textAt(index: Int): String {
                        if (index < 0) return ""
                        val value = cursor.getString(index)?.trim() ?: ""
                        return if (value == "<unknown>") "" else value
                    }

                    fun longAt(index: Int): Long {
                        if (index < 0) return 0L
                        return try {
                            cursor.getLong(index)
                        } catch (_: Exception) {
                            0L
                        }
                    }

                    while (cursor.moveToNext()) {
                        val id = cursor.getLong(idCol)
                        val dur = cursor.getLong(durCol)
                        if (dur < 5000L) continue
                        val rawTitle = textAt(titleCol)
                        val rawArtist = textAt(artistCol)
                        val rawAlbum = textAt(albumCol)
                        val contentUri = ContentUris.withAppendedId(
                            MediaStore.Audio.Media.EXTERNAL_CONTENT_URI,
                            id,
                        ).toString()
                        val filePath = textAt(dataCol)
                        val fileName = textAt(displayCol)
                        val trackValue = longAt(trackCol).toInt()
                        val yearValue = longAt(yearCol).toInt()
                        val item = HashMap<String, Any>()
                        item["id"] = "local:$contentUri"
                        item["name"] = if (rawTitle.isNotEmpty()) rawTitle else "Audio $id"
                        item["artists"] = rawArtist
                        item["album_name"] = rawAlbum
                        item["duration_ms"] = dur
                        item["images"] = ""
                        item["source"] = "local"
                        if (filePath.isNotEmpty()) item["file_path"] = filePath
                        if (fileName.isNotEmpty()) item["display_name"] = fileName
                        item["size_bytes"] = longAt(sizeCol)
                        val mime = textAt(mimeCol)
                        if (mime.isNotEmpty()) item["mime_type"] = mime
                        val genre = textAt(genreCol)
                        if (genre.isNotEmpty()) item["genre"] = genre
                        val composer = textAt(composerCol)
                        if (composer.isNotEmpty()) item["composer"] = composer
                        val albumArtist = textAt(albumArtistCol)
                        if (albumArtist.isNotEmpty()) item["album_artist"] = albumArtist
                        val isrc = textAt(isrcCol)
                        if (isrc.isNotEmpty()) item["isrc"] = isrc
                        if (trackValue > 0) {
                            item["track_number"] = trackValue % 1000
                            val total = trackValue / 1000
                            if (total > 0) item["total_tracks"] = total
                        }
                        val numTracks = longAt(numTracksCol).toInt()
                        if (numTracks > 0 && !item.containsKey("total_tracks")) {
                            item["total_tracks"] = numTracks
                        }
                        val disc = longAt(discCol).toInt()
                        if (disc > 0) {
                            item["disc_number"] = disc % 1000
                            val totalDiscs = disc / 1000
                            if (totalDiscs > 0) item["total_discs"] = totalDiscs
                        }
                        if (yearValue > 0) item["release_date"] = yearValue.toString()
                        item["date_added_ms"] = longAt(dateAddedCol) * 1000L
                        item["date_modified_ms"] = longAt(dateModifiedCol) * 1000L
                        items.add(item)
                    }
                }
            } catch (e: Exception) {
                log("error", "listDeviceAudio failed: ${e.message}")
            }
            runOnUiThread { result.success(items) }
        }.start()
    }

    private fun notificationPermissionGranted(): Boolean =
        Build.VERSION.SDK_INT < 33 ||
            checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED

    private fun notificationStatus(): Map<String, Any> {
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        return mapOf(
            "granted" to notificationPermissionGranted(),
            "enabled" to manager.areNotificationsEnabled(),
        )
    }

    private fun systemInfo(): Map<String, Any> {
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val info = HashMap<String, Any>()
        info["manufacturer"] = Build.MANUFACTURER
        info["model"] = Build.MODEL
        info["device"] = Build.DEVICE
        info["release"] = Build.VERSION.RELEASE
        info["sdk"] = Build.VERSION.SDK_INT
        info["notificationsGranted"] = notificationPermissionGranted()
        info["notificationsEnabled"] = manager.areNotificationsEnabled()
        info["ignoringBatteryOptimizations"] = isIgnoringBatteryOptimizations()
        return info
    }

    private fun isIgnoringBatteryOptimizations(): Boolean {
        val manager = getSystemService(Context.POWER_SERVICE) as PowerManager
        return manager.isIgnoringBatteryOptimizations(packageName)
    }

    private fun requestIgnoreBatteryOptimizations() {
        if (isIgnoringBatteryOptimizations()) {
            log("info", "battery optimization already unrestricted")
            return
        }
        log("info", "requesting battery optimization exemption")
        val intent = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS)
            .setData(Uri.parse("package:$packageName"))
        try {
            startActivity(intent)
        } catch (_: Exception) {
            openSettings(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
        }
    }

    private fun getMediaVolume(): Double {
        return try {
            val audio = getSystemService(Context.AUDIO_SERVICE) as AudioManager
            val max = audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
            val current = audio.getStreamVolume(AudioManager.STREAM_MUSIC)
            current.toDouble() / max.toDouble()
        } catch (_: Exception) {
            1.0
        }
    }

    private fun setMediaVolume(normalized: Double) {
        try {
            val audio = getSystemService(Context.AUDIO_SERVICE) as AudioManager
            val max = audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
            val target = Math.round(normalized * max).toInt().coerceIn(0, max)
            audio.setStreamVolume(AudioManager.STREAM_MUSIC, target, 0)
        } catch (_: Exception) {}
    }

    private fun broadcastAudioEffectSession(sessionId: Int, open: Boolean) {
        if (sessionId <= 0) return
        try {
            val action = if (open) {
                AudioEffect.ACTION_OPEN_AUDIO_EFFECT_CONTROL_SESSION
            } else {
                AudioEffect.ACTION_CLOSE_AUDIO_EFFECT_CONTROL_SESSION
            }
            val intent = Intent(action).apply {
                putExtra(AudioEffect.EXTRA_AUDIO_SESSION, sessionId)
                putExtra(AudioEffect.EXTRA_PACKAGE_NAME, packageName)
                putExtra(AudioEffect.EXTRA_CONTENT_TYPE, AudioEffect.CONTENT_TYPE_MUSIC)
            }
            sendBroadcast(intent)
            log("debug", "audio effect session ${if (open) "open" else "close"} id=$sessionId")
        } catch (e: Exception) {
            log("warn", "audio effect broadcast failed: ${e.message}")
        }
    }

    private fun openAudioOutput() {
        val candidates = listOf(
            Intent("com.android.settings.panel.action.MEDIA_OUTPUT")
                .putExtra("com.android.settings.panel.extra.PACKAGE_NAME", packageName),
            Intent("com.android.systemui.action.LAUNCH_MEDIA_OUTPUT_DIALOG")
                .putExtra("extra_package_name", packageName),
            Intent(Settings.ACTION_BLUETOOTH_SETTINGS),
            Intent(Settings.ACTION_SOUND_SETTINGS),
        )
        for (intent in candidates) {
            try {
                startActivity(intent)
                return
            } catch (_: Exception) {}
        }
    }

    private fun shareImage(path: String, text: String): Boolean {
        if (path.isEmpty()) return false
        return try {
            val sharedDir = File(cacheDir, "shared").canonicalFile
            val file = File(path).canonicalFile
            if (!file.exists() || !file.path.startsWith(sharedDir.path + File.separator)) {
                log("warn", "shareImage rejected path: $path")
                return false
            }
            val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
            val intent = Intent(Intent.ACTION_SEND).apply {
                type = "image/png"
                putExtra(Intent.EXTRA_STREAM, uri)
                if (text.isNotEmpty()) putExtra(Intent.EXTRA_TEXT, text)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            startActivity(Intent.createChooser(intent, if (text.isNotEmpty()) text else "Share"))
            true
        } catch (e: Exception) {
            log("warn", "shareImage failed: ${e.message}")
            false
        }
    }

    private fun openSettings(intent: Intent) {
        try {
            startActivity(intent)
        } catch (_: Exception) {
            try {
                startActivity(
                    Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                        .setData(Uri.parse("package:$packageName")),
                )
            } catch (_: Exception) {}
        }
    }
}
