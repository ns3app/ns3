package com.music.ns3

import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.BaseDataSource
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSourceException
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.HttpDataSource
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.drm.DefaultDrmSessionManager
import androidx.media3.exoplayer.drm.DrmSessionManager
import androidx.media3.exoplayer.drm.DrmSessionManagerProvider
import androidx.media3.exoplayer.hls.HlsMediaSource
import androidx.media3.exoplayer.source.ConcatenatingMediaSource2
import androidx.media3.exoplayer.source.MediaSource
import androidx.media3.exoplayer.upstream.DefaultLoadErrorHandlingPolicy
import androidx.media3.exoplayer.upstream.LoadErrorHandlingPolicy
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayInputStream
import java.io.IOException
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URI
import java.util.Locale
import java.util.UUID
import java.util.zip.GZIPInputStream
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger

/**
 * Native Widevine HLS player for Apple Music full tracks.
 *
 * Everything stays online and in memory:
 * - master/media playlists are fetched and rewritten in memory (relative URLs
 *   absolutized, init segment tenc KIDs patched);
 * - rewritten playlists and the patched init segment are served through a
 *   virtual in-memory Media3 DataSource;
 * - real segment URLs are streamed directly from Apple's CDN;
 * - nothing is written to the app cache or media files;
 * - DRM license requests are bound per track and sent with the credentials
 *   supplied in [load]'s keyRequestProperties.
 */
@androidx.annotation.OptIn(UnstableApi::class)
internal class AppleDrmPlayer(
    context: Context,
    private val emit: (Map<String, Any?>) -> Unit,
) : Player.Listener {

    private val appContext = context.applicationContext
    private val mainHandler = Handler(Looper.getMainLooper())
    private val prepareExecutor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "ns3-apple-drm-prepare").apply { isDaemon = true }
    }
    private val player: ExoPlayer = ExoPlayer.Builder(appContext)
        .setAudioAttributes(
            AudioAttributes.Builder()
                .setUsage(C.USAGE_MEDIA)
                .setContentType(C.AUDIO_CONTENT_TYPE_MUSIC)
                .build(),
            /* handleAudioFocus = */ true,
        )
        .setLoadControl(
            DefaultLoadControl.Builder()
                .setBufferDurationsMs(
                    /* minBufferMs = */ 15_000,
                    /* maxBufferMs = */ 60_000,
                    /* bufferForPlaybackMs = */ 600,
                    /* bufferForPlaybackAfterRebufferMs = */ 1_500,
                )
                .build(),
        )
        .setHandleAudioBecomingNoisy(true)
        .setWakeMode(C.WAKE_MODE_NETWORK)
        .build()

    @Volatile
    private var generation: Long = 0L
    private var pendingLoadResult: MethodChannel.Result? = null
    private val managerLock = Any()
    private val activeDrmManagers = LinkedHashMap<String, DefaultDrmSessionManager>()
    private var loaded = false
    private var activeAdamId = ""
    private var completedEmitted = false
    private var progressRunning = false
    private var released = false
    private var preparing = false

    private val progressRunnable = object : Runnable {
        override fun run() {
            if (!progressRunning || released) return
            if (loaded) {
                val duration = safeDuration()
                val position = player.currentPosition.coerceAtLeast(0L)
                val buffered = player.bufferedPosition.coerceAtLeast(position)
                emit(
                    mapOf(
                        "event" to "progress",
                        "positionMs" to position,
                        "bufferedMs" to buffered,
                        "durationMs" to duration,
                    ),
                )
            }
            mainHandler.postDelayed(this, PROGRESS_INTERVAL_MS)
        }
    }

    init {
        player.addListener(this)
    }

    fun load(args: Map<String, Any?>, result: MethodChannel.Result) {
        if (released) {
            result.error("released", "Native DRM player has been released", null)
            return
        }
        val masterUrl = stringArg(args, "masterUrl", "master_url", "url").trim()
        if (masterUrl.isBlank()) {
            result.error("invalid_args", "Missing Apple HLS master URL", null)
            return
        }
        val licenseServerUrl = stringArg(args, "licenseServerUrl", "license_server_url").trim()
        val psshArg = stringArg(args, "pssh").trim()
        val mediaUrlArg = stringArg(
            args,
            "mediaUrl",
            "media_url",
            "hlsMediaUrl",
            "hls_media_url",
        ).trim()
        val mediaPlaylistArg = stringArg(
            args,
            "mediaPlaylist",
            "media_playlist",
            "hlsMediaPlaylist",
            "hls_media_playlist",
        )
        val adamIdArg = stringArg(args, "adamId", "adam_id").trim()
        val keyProperties = stringMap(args["keyRequestProperties"] ?: args["key_request_properties"])
        val headers = stringMap(args["headers"])
        val positionMs = longArg(args, "positionMs", "position_ms", "initialPositionMs")
            .coerceAtLeast(0L)
        val speed = floatArg(args, "speed", 1f).coerceIn(MIN_SPEED, MAX_SPEED)
        val volume = floatArg(args, "volume", 1f).coerceIn(0f, 1f)
        val playWhenReady = boolArg(args, "playWhenReady", "play_when_ready", default = true)
        val title = stringArg(args, "title").trim()
        val artist = stringArg(args, "artist").trim()
        val coverUrl = stringArg(args, "coverUrl", "cover_url", "artworkUrl").trim()
        val isLibraryArg = boolArg(args, "isLibrary", "library", default = false)

        cancelPendingLoad("superseded")
        val gen = ++generation
        resetPlaybackState()
        preparing = true
        pendingLoadResult = result

        prepareExecutor.execute {
            try {
                val prepared = prepare(
                    generation = gen,
                    masterUrl = masterUrl,
                    licenseServerUrl = licenseServerUrl,
                    psshArg = psshArg,
                    mediaUrlArg = mediaUrlArg,
                    mediaPlaylistArg = mediaPlaylistArg,
                    adamIdArg = adamIdArg,
                    keyProperties = keyProperties,
                    headers = headers,
                    positionMs = positionMs,
                    speed = speed,
                    volume = volume,
                    playWhenReady = playWhenReady,
                    title = title,
                    artist = artist,
                    coverUrl = coverUrl,
                    isLibraryArg = isLibraryArg,
                )
                mainHandler.post {
                    if (generation != gen || pendingLoadResult !== result || released) return@post
                    pendingLoadResult = null
                    preparing = false
                    try {
                        applyPrepared(prepared)
                        emitState()
                        emitCurrentAudioSession()
                        startProgressTicker()
                        result.success(true)
                    } catch (error: Throwable) {
                        AppleDrmLog.w("apply load failed: ${error.firstLine()}")
                        resetPlaybackState()
                        result.error(
                            "load_failed",
                            safeErrorMessage(error),
                            null,
                        )
                    }
                }
            } catch (error: Throwable) {
                mainHandler.post {
                    if (generation != gen || pendingLoadResult !== result || released) return@post
                    pendingLoadResult = null
                    preparing = false
                    AppleDrmLog.w("prepare load failed: ${error.firstLine()}")
                    result.error(
                        "load_failed",
                        safeErrorMessage(error),
                        null,
                    )
                }
            }
        }
    }

    private fun prepare(
        generation: Long,
        masterUrl: String,
        licenseServerUrl: String,
        psshArg: String,
        mediaUrlArg: String,
        mediaPlaylistArg: String,
        adamIdArg: String,
        keyProperties: Map<String, String>,
        headers: Map<String, String>,
        positionMs: Long,
        speed: Float,
        volume: Float,
        playWhenReady: Boolean,
        title: String,
        artist: String,
        coverUrl: String,
        isLibraryArg: Boolean,
    ): PreparedLoad {
        val fetchHeaders = LinkedHashMap<String, String>()
        fetchHeaders.putAll(headers)
        if (!hasHeader(fetchHeaders, "User-Agent")) {
            fetchHeaders["User-Agent"] = AppleDrmCallback.APPLE_WEB_UA
        }
        AppleHostPolicy.requireAllowed(masterUrl)
        var chosenMedia: String? = null
        var chosenPlaylistUrl = ""
        var chosenPssh = ""
        var chosenGroup = ""
        var chosenBitrate = 0

        // Extension 1.1.3+ already fetched and validated the selected media
        // playlist while resolving the Widevine PSSH. Reuse that in-memory
        // playlist when its Apple URL is valid so playback avoids downloading
        // master + media playlists a second time.
        if (mediaUrlArg.isNotBlank() &&
            mediaPlaylistArg.isNotBlank() &&
            mediaPlaylistArg.length <= 1_000_000 &&
            runCatching { AppleHostPolicy.requireAllowed(mediaUrlArg) }.isSuccess &&
            mediaPlaylistArg.contains("#EXTM3U")
        ) {
            val pssh = AppleHlsManifest.widevinePssh(mediaPlaylistArg)
            if (!pssh.isNullOrBlank()) {
                chosenMedia = mediaPlaylistArg
                chosenPlaylistUrl = mediaUrlArg
                chosenPssh = pssh
                chosenGroup = "prefetched"
            }
        }

        if (chosenMedia == null) {
            val masterResponse = AppleHttp.getText(masterUrl, fetchHeaders)
            if (masterResponse.code !in 200..299) {
                throw IOException("HLS master HTTP ${masterResponse.code}")
            }
            ensureGeneration(generation)
            val masterText = String(masterResponse.body, Charsets.UTF_8)
            val variants = AppleHlsManifest.variants(masterText).sortedBy {
                AppleHlsManifest.AUDIO_GROUPS.indexOf(it.group)
            }
            if (variants.isEmpty()) {
                throw IOException("No supported Apple HLS audio variants")
            }
            val masterUri = runCatching { URI(masterUrl) }.getOrNull()
                ?: throw IOException("Invalid Apple HLS master URL")
            for (variant in variants) {
                ensureGeneration(generation)
                val playlistUrl = runCatching {
                    masterUri.resolve(variant.uri).toString()
                }.getOrNull() ?: continue
                val mediaResponse = runCatching {
                    AppleHttp.getText(playlistUrl, fetchHeaders)
                }.getOrNull() ?: continue
                if (mediaResponse.code !in 200..299) continue
                val mediaText = String(mediaResponse.body, Charsets.UTF_8)
                val pssh = AppleHlsManifest.widevinePssh(mediaText)
                if (pssh.isNullOrBlank()) continue
                chosenMedia = mediaText
                chosenPlaylistUrl = playlistUrl
                chosenPssh = pssh
                chosenGroup = variant.group
                chosenBitrate = variant.bitrateKbps
                break
            }
        }
        val mediaBody = chosenMedia
            ?: throw IOException("No Widevine PSSH found in Apple HLS variants")

        val query = AppleDrmCallback.parseQuery(licenseServerUrl)
        val queryPssh = query["pssh"].orEmpty()
        val passedPssh = queryPssh.ifBlank { psshArg }
        val adamId = adamIdArg
            .ifBlank { query["adamId"].orEmpty() }
            .ifBlank { keyProperties["adamId"].orEmpty() }
            .trim()
        if (adamId.isBlank()) {
            throw IOException("Missing Apple adamId for license request")
        }
        val library = when {
            query["library"] == "1" -> true
            query["library"] == "0" -> false
            keyProperties["library"] == "1" -> true
            keyProperties["library"] == "0" -> false
            else -> isLibraryArg
        }
        val effectivePssh = chosenPssh.ifBlank { passedPssh }.trim()
        if (effectivePssh.isBlank()) {
            throw IOException("Missing Apple Widevine PSSH")
        }

        val loadId = UUID.randomUUID().toString()
        val virtualBase = "https://apple-drm.ns3.invalid/$loadId"
        val mainUrl = "$virtualBase/main.m3u8"
        val introUrl = "$virtualBase/intro.m3u8"
        val initUrl = "$virtualBase/init.mp4"

        val rewritten = AppleHlsRewrite.rewrite(mediaBody, chosenPlaylistUrl)
        val kids = AppleHlsManifest.widevineKeyUris(rewritten)
            .mapNotNull { AppleHlsManifest.widevineKeyId(it) }
        var playlist = rewritten
        var patchedInit: ByteArray? = null
        if (kids.isNotEmpty()) {
            try {
                val initRef = extractInitRef(playlist)
                if (initRef != null) {
                    val range = initRef.range
                    val requestHeaders = LinkedHashMap(fetchHeaders)
                    if (range != null) {
                        requestHeaders["Range"] = "bytes=${range.offset}-${range.offset + range.length - 1}"
                    }
                    val initResponse = AppleHttp.getBytes(initRef.uri, requestHeaders)
                    if (initResponse.code !in 200..299) {
                        throw IOException("init segment HTTP ${initResponse.code}")
                    }
                    var bytes = initResponse.body
                    if (range != null && initResponse.code == 200 &&
                        bytes.size.toLong() >= range.offset + range.length
                    ) {
                        bytes = bytes.copyOfRange(
                            range.offset.toInt(),
                            (range.offset + range.length).toInt(),
                        )
                    }
                    if (bytes.isNotEmpty()) {
                        patchedInit = AppleHlsRewrite.patchInitSegmentKids(bytes, kids)
                        playlist = AppleHlsRewrite.replaceMapUri(playlist, initUrl)
                    }
                }
            } catch (error: Throwable) {
                AppleDrmLog.w("init segment patch skipped: ${error.firstLine()}")
                patchedInit = null
            }
        }

        ensureGeneration(generation)
        val split = AppleHlsRewrite.splitAtSecondKeyBlock(playlist)
        val files = HashMap<String, ByteArray>()
        files[mainUrl] = split.main.toByteArray(Charsets.UTF_8)
        val introBody = split.intro
        if (!introBody.isNullOrBlank()) {
            files[introUrl] = introBody.toByteArray(Charsets.UTF_8)
        }
        if (patchedInit != null) {
            files[initUrl] = patchedInit
        }

        val mainLicenseUri = AppleDrmCallback.licenseUri(adamId, effectivePssh, library)
        val introLicenseUri = AppleDrmCallback.licenseUri(
            adamId,
            AppleHlsManifest.defaultWidevineKeyUri(),
            library,
        )
        AppleDrmLog.i(
            "prepared apple stream adamId=$adamId pssh=${effectivePssh.length}B " +
                "variant=$chosenGroup ${chosenBitrate}kbps intro=${!introBody.isNullOrBlank()} " +
                "initPatched=${patchedInit != null} kids=${kids.size}",
        )
        return PreparedLoad(
            adamId = adamId,
            pssh = effectivePssh,
            isLibrary = library,
            keyRequestProperties = keyProperties,
            headers = fetchHeaders,
            files = files,
            mainUrl = mainUrl,
            introUrl = if (!introBody.isNullOrBlank()) introUrl else null,
            mainLicenseUri = mainLicenseUri,
            introLicenseUri = introLicenseUri,
            positionMs = positionMs,
            speed = speed,
            volume = volume,
            playWhenReady = playWhenReady,
            title = title,
            artist = artist,
            coverUrl = coverUrl,
        )
    }

    private fun applyPrepared(prepared: PreparedLoad) {
        releaseDrmManagers()
        val safeUpstreamHeaders = upstreamHeaders(prepared.headers)
        val upstreamFactory = DataSource.Factory {
            AppleHttpDataSource(safeUpstreamHeaders)
        }
        val dataSourceFactory = AppleVirtualDataSourceFactory(prepared.files, upstreamFactory)
        val loadErrorPolicy = AppleDrmLoadErrorHandlingPolicy()
        val drmProvider = DrmSessionManagerProvider { mediaItem ->
            val configuration = mediaItem.localConfiguration?.drmConfiguration
            if (configuration == null || configuration.scheme != C.WIDEVINE_UUID) {
                return@DrmSessionManagerProvider DrmSessionManager.DRM_UNSUPPORTED
            }
            val licenseUri = configuration.licenseUri?.toString().orEmpty()
            if (licenseUri.isBlank()) {
                return@DrmSessionManagerProvider DrmSessionManager.DRM_UNSUPPORTED
            }
            synchronized(managerLock) {
                activeDrmManagers[licenseUri]?.let { return@DrmSessionManagerProvider it }
                val query = AppleDrmCallback.parseQuery(licenseUri)
                val adamId = query["adamId"].orEmpty().ifBlank { prepared.adamId }
                val pssh = query["pssh"].orEmpty().ifBlank { prepared.pssh }
                val library = query["library"] == "1"
                AppleDrmLog.i(
                    "DRM session manager adamId=$adamId pssh=${pssh.length}B library=$library",
                )
                val manager = DefaultDrmSessionManager.Builder()
                    .setMultiSession(true)
                    .setLoadErrorHandlingPolicy(loadErrorPolicy)
                    .setUuidAndExoMediaDrmProvider(
                        C.WIDEVINE_UUID,
                        WidevineMediaDrm.PROVIDER,
                    )
                    .build(
                        AppleDrmCallback(
                            adamId = adamId,
                            pssh = pssh,
                            isLibrary = library,
                            keyRequestProperties = prepared.keyRequestProperties,
                        ),
                    )
                activeDrmManagers[licenseUri] = manager
                manager
            }
        }
        val hlsFactory = HlsMediaSource.Factory(dataSourceFactory)
            .setDrmSessionManagerProvider(drmProvider)
            .setLoadErrorHandlingPolicy(loadErrorPolicy)

        val metadataBuilder = MediaMetadata.Builder()
            .setTitle(prepared.title)
            .setArtist(prepared.artist)
        if (prepared.coverUrl.isNotBlank()) {
            runCatching { Uri.parse(prepared.coverUrl) }.getOrNull()?.let {
                metadataBuilder.setArtworkUri(it)
            }
        }
        val mainDrm = MediaItem.DrmConfiguration.Builder(C.WIDEVINE_UUID)
            .setLicenseUri(prepared.mainLicenseUri)
            .setMultiSession(true)
            .setForceDefaultLicenseUri(true)
            .build()
        val mainItem = MediaItem.Builder()
            .setUri(prepared.mainUrl)
            .setMimeType(MimeTypes.APPLICATION_M3U8)
            .setMediaId(prepared.adamId)
            .setMediaMetadata(metadataBuilder.build())
            .setDrmConfiguration(mainDrm)
            .build()
        val mainSource = hlsFactory.createMediaSource(mainItem)

        val mediaSource: MediaSource = if (prepared.introUrl != null) {
            val introDrm = MediaItem.DrmConfiguration.Builder(C.WIDEVINE_UUID)
                .setLicenseUri(prepared.introLicenseUri)
                .setMultiSession(true)
                .setForceDefaultLicenseUri(true)
                .build()
            val introItem = mainItem.buildUpon()
                .setUri(prepared.introUrl)
                .setMimeType(MimeTypes.APPLICATION_M3U8)
                .setMediaMetadata(MediaMetadata.Builder().build())
                .setDrmConfiguration(introDrm)
                .build()
            val introSource = hlsFactory.createMediaSource(introItem)
            ConcatenatingMediaSource2.Builder()
                .add(introSource)
                .add(mainSource)
                .setMediaItem(mainItem)
                .build()
        } else {
            mainSource
        }

        loaded = true
        activeAdamId = prepared.adamId
        completedEmitted = false
        player.setMediaSource(mediaSource, prepared.positionMs)
        player.setVolume(prepared.volume)
        player.setPlaybackParameters(PlaybackParameters(prepared.speed))
        player.prepare()
        player.playWhenReady = prepared.playWhenReady
    }

    fun play() {
        if (released || !loaded) return
        if (player.playbackState == Player.STATE_ENDED) {
            player.seekTo(0L)
            completedEmitted = false
        }
        player.play()
        emitState()
    }

    fun pause() {
        if (released) return
        player.pause()
        emitState()
    }

    fun seek(positionMs: Long) {
        if (released || !loaded) return
        player.seekTo(positionMs.coerceAtLeast(0L))
        completedEmitted = false
        emitState()
    }

    fun stop() {
        if (released) return
        cancelPendingLoad("cancelled")
        generation++
        resetPlaybackState()
        emitState()
    }

    fun setSpeed(speed: Float) {
        if (released) return
        val safe = speed.coerceIn(MIN_SPEED, MAX_SPEED)
        player.setPlaybackSpeed(safe)
        emitState()
    }

    fun setVolume(volume: Float) {
        if (released) return
        player.setVolume(volume.coerceIn(0f, 1f))
        emitState()
    }

    fun getState(): Map<String, Any?> {
        val state = stateSnapshot()
        val out = LinkedHashMap<String, Any?>()
        out["loaded"] = loaded
        out["preparing"] = preparing
        out.putAll(state)
        return out
    }

    fun release() {
        if (released) return
        released = true
        cancelPendingLoad("released")
        generation++
        resetPlaybackState()
        mainHandler.removeCallbacks(progressRunnable)
        progressRunning = false
        prepareExecutor.shutdownNow()
        player.removeListener(this)
        runCatching { player.release() }
    }

    private fun resetPlaybackState() {
        loaded = false
        activeAdamId = ""
        completedEmitted = false
        mainHandler.removeCallbacks(progressRunnable)
        progressRunning = false
        runCatching { player.stop() }
        runCatching { player.clearMediaItems() }
        runCatching { player.playWhenReady = false }
        releaseDrmManagers()
    }

    private fun releaseDrmManagers() {
        val managers = synchronized(managerLock) {
            val snapshot = activeDrmManagers.values.toList()
            activeDrmManagers.clear()
            snapshot
        }
        for (manager in managers) {
            runCatching { manager.release() }
        }
    }

    private fun cancelPendingLoad(reason: String) {
        val pending = pendingLoadResult
        pendingLoadResult = null
        preparing = false
        if (pending != null) {
            runCatching { pending.error(reason, "Apple DRM load $reason", null) }
        }
    }

    private fun ensureGeneration(expected: Long) {
        if (generation != expected) throw IOException("Load cancelled")
    }

    private fun startProgressTicker() {
        mainHandler.removeCallbacks(progressRunnable)
        progressRunning = true
        mainHandler.postDelayed(progressRunnable, PROGRESS_INTERVAL_MS)
    }

    private fun emitState() {
        if (released) return
        emit(stateSnapshot())
    }

    private fun stateSnapshot(): Map<String, Any?> {
        val state = when (player.playbackState) {
            Player.STATE_BUFFERING -> "loading"
            Player.STATE_READY -> "ready"
            Player.STATE_ENDED -> "completed"
            else -> "idle"
        }
        val position = if (loaded) player.currentPosition.coerceAtLeast(0L) else 0L
        val duration = safeDuration()
        val buffered = if (loaded) {
            player.bufferedPosition.coerceAtLeast(position)
        } else {
            0L
        }
        return mapOf(
            "event" to "state",
            "processingState" to state,
            "playing" to player.isPlaying,
            "playWhenReady" to player.playWhenReady,
            "positionMs" to position,
            "bufferedMs" to buffered,
            "durationMs" to duration,
            "speed" to player.playbackParameters.speed.toDouble(),
            "volume" to player.volume.toDouble(),
        )
    }

    private fun safeDuration(): Long {
        if (!loaded) return 0L
        val duration = player.duration
        return if (duration == C.TIME_UNSET || duration < 0L) 0L else duration
    }

    private fun emitCurrentAudioSession() {
        val sessionId = player.audioSessionId
        if (sessionId > 0) {
            emit(mapOf("event" to "audioSession", "sessionId" to sessionId))
        }
    }

    override fun onPlaybackStateChanged(playbackState: Int) {
        if (released) return
        if (playbackState == Player.STATE_ENDED && loaded && !completedEmitted) {
            completedEmitted = true
            emit(mapOf("event" to "completed"))
        }
        emitState()
    }

    override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
        emitState()
    }

    override fun onIsPlayingChanged(isPlaying: Boolean) {
        emitState()
    }

    override fun onIsLoadingChanged(isLoading: Boolean) {
        emitState()
    }

    override fun onPositionDiscontinuity(
        oldPosition: Player.PositionInfo,
        newPosition: Player.PositionInfo,
        reason: Int,
    ) {
        emitState()
    }

    override fun onPlaybackParametersChanged(playbackParameters: PlaybackParameters) {
        emitState()
    }

    override fun onVolumeChanged(volume: Float) {
        emitState()
    }

    override fun onAudioSessionIdChanged(audioSessionId: Int) {
        if (audioSessionId > 0) {
            emit(mapOf("event" to "audioSession", "sessionId" to audioSessionId))
        }
    }

    override fun onPlayerError(error: PlaybackException) {
        // Ignore late errors from a source that was already stopped/replaced.
        if (released || !loaded) return
        loaded = false
        mainHandler.removeCallbacks(progressRunnable)
        progressRunning = false
        val detail = errorDetail(error)
        val regionUnavailable = error.isAppleRegionUnavailable()
        val message = when {
            regionUnavailable -> "Track not available in your region"
            else -> buildString {
                append(error.errorCodeName)
                if (detail.isNotBlank()) append(": ").append(detail)
            }.take(320)
        }
        AppleDrmLog.w(
            "playback error code=${error.errorCode} ${error.errorCodeName} " +
                "regionUnavailable=$regionUnavailable",
        )
        val payload = LinkedHashMap<String, Any?>()
        payload["event"] = "error"
        payload["message"] = message
        payload["errorCode"] = error.errorCode
        payload["adamId"] = activeAdamId
        if (regionUnavailable) {
            payload["kind"] = "region_unavailable"
        }
        emit(payload)
        emitState()
    }

    private fun errorDetail(error: Throwable): String {
        val messages = ArrayList<String>()
        val seen = HashSet<Throwable>()
        var current: Throwable? = error
        while (current != null && seen.add(current)) {
            val line = current.firstLine()
            if (line.isNotBlank() && messages.none { it.contains(line) }) {
                messages.add(line)
            }
            current = current.cause
        }
        if (messages.isEmpty()) return ""
        val preferred = messages.firstOrNull {
            val lower = it.lowercase()
            lower.contains("apple license refused") ||
                lower.contains("session has ended") ||
                lower.contains("session is unavailable") ||
                lower.contains("sign in again") ||
                lower.contains("2002") ||
                lower.contains("media-user-token") ||
                lower.contains("not authorized") ||
                lower.contains("unauthorized")
        }
        return (preferred ?: messages.last()).take(240)
    }

    private fun extractInitRef(playlist: String): InitRef? {
        val line = playlist.lineSequence()
            .firstOrNull { it.trimStart().startsWith("#EXT-X-MAP") }
            ?: return null
        val uri = URI_ATTR.find(line)?.groupValues?.getOrNull(1)
            ?.takeIf { it.isNotBlank() } ?: return null
        val rangeMatch = BYTERANGE_ATTR.find(line)
        val range = if (rangeMatch != null) {
            val length = rangeMatch.groupValues[1].toLongOrNull() ?: 0L
            val offset = rangeMatch.groupValues[2].toLongOrNull() ?: 0L
            if (length > 0L) InitRange(offset, length) else null
        } else {
            null
        }
        return InitRef(uri, range)
    }

    private fun upstreamHeaders(headers: Map<String, String>): Map<String, String> {
        val out = LinkedHashMap<String, String>()
        for ((key, value) in headers) {
            if (key.isBlank() || value.isBlank()) continue
            if (!AppleHostPolicy.isSafeUpstreamHeader(key)) continue
            // AppleHttpDataSource supplies its own user agent.
            if (key.equals("User-Agent", ignoreCase = true)) continue
            out[key] = value
        }
        return out
    }

    private fun hasHeader(headers: Map<String, String>, name: String): Boolean =
        headers.keys.any { it.equals(name, ignoreCase = true) }

    private fun safeErrorMessage(error: Throwable): String {
        return (error.message ?: error.javaClass.simpleName)
            .lineSequence().firstOrNull().orEmpty().take(200)
    }

    private fun stringArg(args: Map<String, Any?>, vararg keys: String): String {
        for (key in keys) {
            val value = args[key] ?: continue
            if (value is String) return value
            if (value != null) return value.toString()
        }
        return ""
    }

    private fun longArg(
        args: Map<String, Any?>,
        vararg keys: String,
    ): Long = longArg(args, keys.toList(), 0L)

    private fun longArg(
        args: Map<String, Any?>,
        keys: List<String>,
        default: Long,
    ): Long {
        for (key in keys) {
            val value = args[key] ?: continue
            if (value is Number) return value.toLong()
            if (value is String) value.toLongOrNull()?.let { return it }
        }
        return default
    }

    private fun floatArg(args: Map<String, Any?>, key: String, default: Float): Float {
        val value = args[key] ?: return default
        if (value is Number) return value.toFloat()
        if (value is String) value.toFloatOrNull()?.let { return it }
        return default
    }

    private fun boolArg(
        args: Map<String, Any?>,
        vararg keys: String,
        default: Boolean,
    ): Boolean {
        for (key in keys) {
            val value = args[key] ?: continue
            return when (value) {
                is Boolean -> value
                is Number -> value.toInt() != 0
                is String -> value.equals("true", true) || value == "1"
                else -> default
            }
        }
        return default
    }

    private fun stringMap(value: Any?): Map<String, String> {
        if (value !is Map<*, *>) return emptyMap()
        val out = LinkedHashMap<String, String>()
        for ((key, entry) in value) {
            if (key == null || entry == null) continue
            val name = key.toString()
            if (name.isBlank()) continue
            out[name] = entry.toString()
        }
        return out
    }

    private data class PreparedLoad(
        val adamId: String,
        val pssh: String,
        val isLibrary: Boolean,
        val keyRequestProperties: Map<String, String>,
        val headers: Map<String, String>,
        val files: Map<String, ByteArray>,
        val mainUrl: String,
        val introUrl: String?,
        val mainLicenseUri: String,
        val introLicenseUri: String,
        val positionMs: Long,
        val speed: Float,
        val volume: Float,
        val playWhenReady: Boolean,
        val title: String,
        val artist: String,
        val coverUrl: String,
    )

    private data class InitRange(val offset: Long, val length: Long)

    private data class InitRef(val uri: String, val range: InitRange?)

    companion object {
        const val MIN_SPEED = 0.5f
        const val MAX_SPEED = 2.0f
        private const val PROGRESS_INTERVAL_MS = 250L
        private val URI_ATTR = Regex("URI=\"([^\"]+)\"")
        private val BYTERANGE_ATTR = Regex("BYTERANGE=\"(\\d+)@(\\d+)\"")
    }
}

/**
 * Stops Media3 from retrying permanent Apple license refusals (region/rights
 * unavailability). Other transient errors keep the default retry behavior.
 */
@androidx.annotation.OptIn(UnstableApi::class)
internal class AppleDrmLoadErrorHandlingPolicy : DefaultLoadErrorHandlingPolicy() {
    override fun getRetryDelayMsFor(
        loadErrorInfo: LoadErrorHandlingPolicy.LoadErrorInfo,
    ): Long {
        if (loadErrorInfo.exception.isAppleRegionUnavailable()) return C.TIME_UNSET
        return super.getRetryDelayMsFor(loadErrorInfo)
    }
}

@androidx.annotation.OptIn(UnstableApi::class)
internal class AppleVirtualDataSourceFactory(
    private val files: Map<String, ByteArray>,
    private val upstreamFactory: DataSource.Factory,
) : DataSource.Factory {
    override fun createDataSource(): DataSource =
        AppleVirtualDataSource(files, upstreamFactory.createDataSource())
}

/**
 * Minimal Apple-only HTTP DataSource for HLS media segments.
 *
 * Unlike Media3's DefaultHttpDataSource, redirects are followed manually:
 * every hop must stay HTTPS on an Apple-owned host, at most five redirects
 * are allowed, and only non-sensitive headers are ever attached.
 */
@androidx.annotation.OptIn(UnstableApi::class)
internal class AppleHttpDataSource(
    private val defaultHeaders: Map<String, String>,
) : BaseDataSource(/* isNetwork = */ true) {
    private var dataSpec: DataSpec? = null
    private var connection: HttpURLConnection? = null
    private var inputStream: InputStream? = null
    private var currentUri: Uri = Uri.EMPTY
    private var responseHeaders: Map<String, List<String>> = emptyMap()
    private var bytesRemaining: Long = C.LENGTH_UNSET.toLong()
    private var opened = false

    override fun getUri(): Uri = currentUri

    override fun getResponseHeaders(): Map<String, List<String>> = responseHeaders

    override fun open(dataSpec: DataSpec): Long {
        this.dataSpec = dataSpec
        transferInitializing(dataSpec)
        val headers = LinkedHashMap<String, String>()
        for ((key, value) in defaultHeaders) {
            if (key.isBlank() || value.isBlank()) continue
            if (!AppleHostPolicy.isSafeUpstreamHeader(key)) continue
            headers[key] = value
        }
        for ((key, value) in dataSpec.httpRequestHeaders) {
            if (key.isBlank() || value.isBlank()) continue
            if (!AppleHostPolicy.isSafeUpstreamHeader(key)) continue
            headers[key] = value
        }
        if (!headers.keys.any { it.equals("User-Agent", ignoreCase = true) }) {
            headers["User-Agent"] = AppleDrmCallback.APPLE_WEB_UA
        }

        var current = AppleHostPolicy.requireAllowed(dataSpec.uri.toString())
        var redirects = 0
        val initialOrigin = originKey(current)
        val range = rangeHeaderValue(dataSpec)
        while (true) {
            val validated = AppleHostPolicy.requireAllowed(current.toString())
            val active = validated.toURL().openConnection() as HttpURLConnection
            val redirectLocation: String?
            val code: Int
            try {
                active.requestMethod = "GET"
                active.instanceFollowRedirects = false
                active.connectTimeout = 15_000
                active.readTimeout = 30_000
                active.setRequestProperty("Accept-Encoding", "identity")
                for ((key, value) in headers) {
                    if (key.isBlank() || value.isBlank()) continue
                    runCatching { active.setRequestProperty(key, value) }
                }
                if (range != null) active.setRequestProperty("Range", range)
                code = active.responseCode
                redirectLocation = active.getHeaderField("Location")
            } catch (error: IOException) {
                runCatching { active.disconnect() }
                throw HttpDataSource.HttpDataSourceException(
                    error,
                    dataSpec,
                    HttpDataSource.HttpDataSourceException.TYPE_OPEN,
                )
            }
            if (code in 300..399 && code != 304) {
                val location = redirectLocation?.trim().orEmpty()
                runCatching { active.disconnect() }
                if (location.isEmpty()) {
                    throw HttpDataSource.HttpDataSourceException(
                        "Apple media redirect missing Location (HTTP $code)",
                        dataSpec,
                        HttpDataSource.HttpDataSourceException.TYPE_OPEN,
                    )
                }
                if (redirects >= MAX_SEGMENT_REDIRECTS) {
                    throw HttpDataSource.HttpDataSourceException(
                        "Too many Apple media redirects",
                        dataSpec,
                        HttpDataSource.HttpDataSourceException.TYPE_OPEN,
                    )
                }
                val next = runCatching { validated.resolve(location) }.getOrNull()
                    ?: throw HttpDataSource.HttpDataSourceException(
                        "Invalid Apple media redirect",
                        dataSpec,
                        HttpDataSource.HttpDataSourceException.TYPE_OPEN,
                    )
                AppleHostPolicy.requireAllowed(next.toString())
                if (originKey(next) != initialOrigin) {
                    val filtered = AppleHostPolicy.stripSensitiveHeaders(headers)
                    headers.clear()
                    headers.putAll(filtered)
                }
                current = next
                redirects++
                continue
            }

            val parsedHeaders = LinkedHashMap<String, List<String>>()
            for ((key, values) in active.headerFields.orEmpty()) {
                if (key == null) continue
                parsedHeaders[key] = values ?: emptyList()
            }
            responseHeaders = parsedHeaders
            currentUri = Uri.parse(validated.toString())
            this.connection = active
            if (code !in 200..299) {
                val errorBody = try {
                    active.errorStream?.use { stream ->
                        val buffer = ByteArray(4096)
                        var total = 0
                        while (total < buffer.size) {
                            val count = stream.read(buffer, total, buffer.size - total)
                            if (count < 0) break
                            total += count
                        }
                        buffer.copyOf(total)
                    } ?: ByteArray(0)
                } catch (_: IOException) {
                    ByteArray(0)
                }
                runCatching { active.disconnect() }
                this.connection = null
                throw HttpDataSource.InvalidResponseCodeException(
                    code,
                    active.responseMessage.orEmpty(),
                    null,
                    responseHeaders,
                    dataSpec,
                    errorBody,
                )
            }

            var stream: InputStream = active.inputStream ?: ByteArrayInputStream(ByteArray(0))
            try {
                val encoding = active.contentEncoding.orEmpty()
                if (encoding.contains("gzip", ignoreCase = true)) {
                    stream = GZIPInputStream(stream)
                }
                if (dataSpec.position > 0L && code == 200) {
                    skipFully(stream, dataSpec.position)
                }
            } catch (error: IOException) {
                runCatching { stream.close() }
                runCatching { active.disconnect() }
                this.connection = null
                throw HttpDataSource.HttpDataSourceException(
                    error,
                    dataSpec,
                    HttpDataSource.HttpDataSourceException.TYPE_OPEN,
                )
            }
            inputStream = stream
            bytesRemaining = if (dataSpec.length != C.LENGTH_UNSET.toLong() && dataSpec.length >= 0L) {
                dataSpec.length
            } else {
                C.LENGTH_UNSET.toLong()
            }
            opened = true
            transferStarted(dataSpec)
            return bytesRemaining
        }
    }

    override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
        if (length == 0) return 0
        if (bytesRemaining == 0L) return C.RESULT_END_OF_INPUT
        val stream = inputStream ?: return C.RESULT_END_OF_INPUT
        val toRead = if (bytesRemaining == C.LENGTH_UNSET.toLong()) {
            length
        } else {
            minOf(length.toLong(), bytesRemaining).toInt()
        }
        if (toRead <= 0) return C.RESULT_END_OF_INPUT
        val count = try {
            stream.read(buffer, offset, toRead)
        } catch (error: IOException) {
            throw HttpDataSource.HttpDataSourceException(
                error,
                dataSpec ?: DataSpec(Uri.EMPTY),
                HttpDataSource.HttpDataSourceException.TYPE_READ,
            )
        }
        if (count == -1) return C.RESULT_END_OF_INPUT
        if (bytesRemaining != C.LENGTH_UNSET.toLong()) bytesRemaining -= count
        bytesTransferred(count)
        return count
    }

    override fun close() {
        val spec = dataSpec
        dataSpec = null
        val stream = inputStream
        inputStream = null
        val active = connection
        connection = null
        try {
            stream?.close()
        } catch (error: IOException) {
            if (spec != null) {
                throw HttpDataSource.HttpDataSourceException(
                    error,
                    spec,
                    HttpDataSource.HttpDataSourceException.TYPE_CLOSE,
                )
            }
        } finally {
            runCatching { active?.disconnect() }
            if (opened) {
                opened = false
                transferEnded()
            }
        }
    }

    private fun originKey(uri: URI): String {
        val port = if (uri.port == -1) 443 else uri.port
        return "${uri.scheme.orEmpty().lowercase(Locale.US)}://" +
            "${uri.host.orEmpty().lowercase(Locale.US)}:$port"
    }

    private fun rangeHeaderValue(dataSpec: DataSpec): String? {
        val position = dataSpec.position
        val length = dataSpec.length
        if (length == 0L) return null
        if (position <= 0L && (length == C.LENGTH_UNSET.toLong() || length < 0L)) {
            return null
        }
        return if (length == C.LENGTH_UNSET.toLong() || length < 0L) {
            "bytes=$position-"
        } else {
            "bytes=$position-${position + length - 1}"
        }
    }

    private fun skipFully(stream: InputStream, bytes: Long) {
        var remaining = bytes
        val scratch = ByteArray(16 * 1024)
        while (remaining > 0L) {
            val read = stream.read(
                scratch,
                0,
                minOf(remaining, scratch.size.toLong()).toInt(),
            )
            if (read < 0) throw IOException("Unexpected end of Apple media stream")
            remaining -= read
        }
    }

    private companion object {
        const val MAX_SEGMENT_REDIRECTS = 5
    }
}

@androidx.annotation.OptIn(UnstableApi::class)
internal class AppleVirtualDataSource(
    private val files: Map<String, ByteArray>,
    private val upstream: DataSource,
) : BaseDataSource(/* isNetwork = */ false) {
    private var dataSpec: DataSpec? = null
    private var virtualContent: ByteArray? = null
    private var virtualOffset = 0
    private var virtualRemaining = 0L

    override fun getUri(): Uri = dataSpec?.uri ?: Uri.EMPTY

    override fun open(dataSpec: DataSpec): Long {
        this.dataSpec = dataSpec
        val content = files[dataSpec.uri.toString()]
        if (content == null) {
            // Real media segments must come from an HTTPS Apple host. Virtual
            // in-memory playlist/init URLs never reach this branch.
            AppleHostPolicy.requireAllowed(dataSpec.uri.toString())
            virtualContent = null
            virtualRemaining = 0L
            return upstream.open(dataSpec)
        }
        transferInitializing(dataSpec)
        if (dataSpec.position < 0L || dataSpec.position > content.size.toLong()) {
            throw DataSourceException(DataSourceException.POSITION_OUT_OF_RANGE)
        }
        virtualContent = content
        virtualOffset = dataSpec.position.toInt()
        val available = content.size.toLong() - dataSpec.position
        val requested = dataSpec.length
        virtualRemaining = if (requested == C.LENGTH_UNSET.toLong() || requested < 0L) {
            available
        } else {
            minOf(available, requested)
        }
        transferStarted(dataSpec)
        return virtualRemaining
    }

    override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
        val content = virtualContent
        if (content != null) {
            if (length == 0) return 0
            if (virtualRemaining <= 0L) return C.RESULT_END_OF_INPUT
            val toRead = minOf(length.toLong(), virtualRemaining).toInt()
            if (toRead <= 0) return C.RESULT_END_OF_INPUT
            System.arraycopy(content, virtualOffset, buffer, offset, toRead)
            virtualOffset += toRead
            virtualRemaining -= toRead
            bytesTransferred(toRead)
            return toRead
        }
        return upstream.read(buffer, offset, length)
    }

    override fun close() {
        val wasVirtual = virtualContent != null
        virtualContent = null
        virtualRemaining = 0L
        dataSpec = null
        try {
            if (wasVirtual) {
                transferEnded()
            } else {
                upstream.close()
            }
        } catch (error: IOException) {
            throw error
        }
    }
}
