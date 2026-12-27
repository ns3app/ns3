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
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : AudioServiceActivity() {
    private var pendingPermissionResult: MethodChannel.Result? = null
    private var pendingAudioPermissionResult: MethodChannel.Result? = null
    private var channel: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val methodChannel =
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.music.ns3/paths")
        channel = methodChannel
        methodChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "filesDir" -> result.success(filesDir.absolutePath)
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
                val projection = arrayOf(
                    MediaStore.Audio.Media._ID,
                    MediaStore.Audio.Media.TITLE,
                    MediaStore.Audio.Media.ARTIST,
                    MediaStore.Audio.Media.ALBUM,
                    MediaStore.Audio.Media.DURATION,
                )
                val selection = "${MediaStore.Audio.Media.IS_MUSIC} != 0"
                val sort = "${MediaStore.Audio.Media.DATE_ADDED} DESC"
                contentResolver.query(
                    MediaStore.Audio.Media.EXTERNAL_CONTENT_URI,
                    projection,
                    selection,
                    null,
                    sort,
                )?.use { cursor ->
                    val idCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media._ID)
                    val titleCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.TITLE)
                    val artistCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.ARTIST)
                    val albumCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.ALBUM)
                    val durCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.DURATION)
                    while (cursor.moveToNext()) {
                        val id = cursor.getLong(idCol)
                        val dur = cursor.getLong(durCol)
                        if (dur < 5000L) continue
                        val rawTitle = cursor.getString(titleCol)?.trim() ?: ""
                        val rawArtist = cursor.getString(artistCol)?.trim() ?: ""
                        val rawAlbum = cursor.getString(albumCol)?.trim() ?: ""
                        val contentUri = ContentUris.withAppendedId(
                            MediaStore.Audio.Media.EXTERNAL_CONTENT_URI,
                            id,
                        ).toString()
                        items.add(
                            mapOf(
                                "id" to "local:$contentUri",
                                "name" to if (rawTitle.isNotEmpty()) rawTitle else "Audio $id",
                                "artists" to if (rawArtist == "<unknown>") "" else rawArtist,
                                "album_name" to if (rawAlbum == "<unknown>") "" else rawAlbum,
                                "duration_ms" to dur,
                                "images" to "",
                            ),
                        )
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
