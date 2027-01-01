package com.music.ns3

import android.app.Dialog
import android.app.NotificationManager
import android.graphics.Color
import android.graphics.Typeface
import android.view.Gravity
import android.view.ViewGroup
import android.webkit.CookieManager
import android.webkit.JavascriptInterface
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.Button
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioManager
import android.media.audiofx.AudioEffect
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.MediaStore
import android.provider.Settings
import androidx.core.content.FileProvider
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayInputStream
import java.io.File
import java.net.URLDecoder
import java.util.UUID

class MainActivity : AudioServiceActivity() {
    private var pendingPermissionResult: MethodChannel.Result? = null
    private var pendingAudioPermissionResult: MethodChannel.Result? = null
    private var pendingImageResult: MethodChannel.Result? = null
    private var channel: MethodChannel? = null
    private var drmMethodChannel: MethodChannel? = null
    private var drmPlayer: AppleDrmPlayer? = null
    private var drmEventSink: EventChannel.EventSink? = null
    private var pendingAppleMusicAuthResult: MethodChannel.Result? = null
    private var appleMusicAuthDialog: Dialog? = null
    private var appleMusicAuthStage: FrameLayout? = null
    private var appleMusicAuthMainWebView: WebView? = null
    private var appleMusicAuthPopupWebView: WebView? = null
    private val appleMusicAuthWebViews = linkedSetOf<WebView>()
    @Volatile
    private var appleMusicAuthNonce: String = ""
    @Volatile
    private var appleMusicAuthHtml: String = ""

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        AppleDrmLog.sink = { level, message -> log(level, message) }
        val methodChannel =
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.music.ns3/paths")
        channel = methodChannel
        methodChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "filesDir" -> result.success(filesDir.absolutePath)
                "cacheDir" -> result.success(cacheDir.absolutePath)
                "authorizeAppleMusic" ->
                    authorizeAppleMusic(
                        call.argument<String>("developerToken").orEmpty(),
                        result,
                    )
                "writeOwnerSecrets" -> {
                    val json = call.argument<String>("json").orEmpty()
                    if (json.isBlank()) {
                        result.error(
                            "owner_export",
                            "No owner session to export",
                            null,
                        )
                    } else {
                        val path = writeOwnerSecrets(json)
                        if (path == null) {
                            result.error(
                                "owner_export",
                                "Could not write owner session file",
                                null,
                            )
                        } else {
                            result.success(path)
                        }
                    }
                }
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
                    val raw = call.argument<Double>("volume") ?: 0.5
                    val value = if (raw.isFinite()) raw.coerceIn(0.0, 1.0) else 0.5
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
                "openExternalUrl" -> {
                    val raw = call.argument<String>("url").orEmpty().trim()
                    val opened = try {
                        val uri = Uri.parse(raw)
                        val scheme = uri.scheme?.lowercase()
                        if (scheme != "https" && scheme != "http") {
                            false
                        } else {
                            val intent = Intent(Intent.ACTION_VIEW, uri).apply {
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(intent)
                            true
                        }
                    } catch (_: Throwable) {
                        false
                    }
                    result.success(opened)
                }
                else -> result.notImplemented()
            }
        }
        val drmChannel =
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.music.ns3/drmPlayer")
        drmMethodChannel = drmChannel
        drmChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "load" -> {
                    @Suppress("UNCHECKED_CAST")
                    val args = call.arguments as? Map<String, Any?> ?: emptyMap()
                    ensureDrmPlayer().load(args, result)
                }
                "play" -> {
                    drmPlayer?.play()
                    result.success(null)
                }
                "pause" -> {
                    drmPlayer?.pause()
                    result.success(null)
                }
                "seek" -> {
                    val positionMs =
                        (call.argument<Number>("positionMs") ?: call.argument<Number>("position_ms"))
                            ?.toLong()
                            ?: 0L
                    drmPlayer?.seek(positionMs)
                    result.success(null)
                }
                "stop" -> {
                    drmPlayer?.stop()
                    result.success(null)
                }
                "setSpeed" -> {
                    val speed = call.argument<Number>("speed")?.toFloat() ?: 1f
                    drmPlayer?.setSpeed(speed)
                    result.success(null)
                }
                "setVolume" -> {
                    val volume = call.argument<Number>("volume")?.toFloat() ?: 1f
                    drmPlayer?.setVolume(volume)
                    result.success(null)
                }
                "release" -> {
                    drmPlayer?.release()
                    drmPlayer = null
                    result.success(null)
                }
                "getState" -> {
                    val player = drmPlayer
                    result.success(player?.getState() ?: idleDrmState())
                }
                else -> result.notImplemented()
            }
        }
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "com.music.ns3/drmPlayerEvents")
            .setStreamHandler(
                object : EventChannel.StreamHandler {
                    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                        drmEventSink = events
                    }

                    override fun onCancel(arguments: Any?) {
                        drmEventSink = null
                    }
                },
            )
        log(
            "info",
            "MainActivity ready on ${Build.MANUFACTURER} ${Build.MODEL} " +
                "(Android ${Build.VERSION.RELEASE}, SDK ${Build.VERSION.SDK_INT})",
        )
    }

    override fun onDestroy() {
        pendingPermissionResult?.let {
            try {
                it.success(mapOf("granted" to false, "enabled" to false))
            } catch (_: Exception) {}
        }
        pendingPermissionResult = null
        pendingAudioPermissionResult?.let {
            try {
                it.success(false)
            } catch (_: Exception) {}
        }
        pendingAudioPermissionResult = null
        pendingImageResult?.let {
            try {
                it.success(null)
            } catch (_: Exception) {}
        }
        pendingImageResult = null
        cancelAppleMusicAuthorization()
        channel?.setMethodCallHandler(null)
        channel = null
        drmMethodChannel?.setMethodCallHandler(null)
        drmMethodChannel = null
        drmPlayer?.release()
        drmPlayer = null
        drmEventSink = null
        AppleDrmLog.sink = null
        super.onDestroy()
    }

    /**
     * Best-effort removal of exports written by older builds to public
     * Download/MediaStore. Owner credentials must stay app-private.
     */
    private fun cleanupLegacyOwnerExport(fileName: String) {
        runCatching {
            getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS)
                ?.let { File(it, fileName) }
                ?.takeIf { it.exists() }
                ?.delete()
        }
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return
        runCatching {
            val collection = MediaStore.Downloads.EXTERNAL_CONTENT_URI
            contentResolver.query(
                collection,
                arrayOf(MediaStore.MediaColumns._ID),
                "${MediaStore.Downloads.DISPLAY_NAME} = ?",
                arrayOf(fileName),
                null,
            )?.use { cursor ->
                while (cursor.moveToNext()) {
                    val existing = ContentUris.withAppendedId(collection, cursor.getLong(0))
                    runCatching { contentResolver.delete(existing, null, null) }
                }
            }
        }
    }

    /**
     * Writes the owner session export to app-private no-backup storage. The
     * file is never placed in shared/public storage and is excluded from
     * Android backup because it contains Apple credentials.
     */
    private fun writeOwnerSecrets(json: String): String? {
        val fileName = "ns3-owner-secrets.json"
        cleanupLegacyOwnerExport(fileName)
        return try {
            val dir = noBackupFilesDir
            if (!dir.exists() && !dir.mkdirs()) return null
            val file = File(dir, fileName)
            val temp = File(dir, "$fileName.tmp")
            temp.writeText(json, Charsets.UTF_8)
            runCatching {
                temp.setReadable(false, false)
                temp.setWritable(false, false)
                temp.setExecutable(false, false)
                temp.setReadable(true, true)
                temp.setWritable(true, true)
            }
            if (file.exists() && !file.delete()) {
                runCatching { temp.delete() }
                return null
            }
            if (!temp.renameTo(file)) {
                runCatching { temp.delete() }
                return null
            }
            file.absolutePath
        } catch (_: Exception) {
            null
        }
    }

    private fun authorizeAppleMusic(
        developerToken: String,
        result: MethodChannel.Result,
    ) {
        if (developerToken.isBlank()) {
            result.error("apple_music_auth", "Developer token is empty", null)
            return
        }
        if (isDestroyed || isFinishing) {
            result.error("unavailable", "App is not available right now", null)
            return
        }
        if (pendingAppleMusicAuthResult != null) {
            result.error("busy", "Apple Music authorization is already open", null)
            return
        }

        pendingAppleMusicAuthResult = result
        val dialog = Dialog(this)
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(Color.WHITE)
        }
        val header = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(authDp(16), authDp(8), authDp(8), authDp(8))
        }
        val title = TextView(this).apply {
            text = "Connect Apple Music"
            textSize = 18f
            setTextColor(Color.rgb(30, 30, 30))
            setTypeface(typeface, Typeface.BOLD)
        }
        header.addView(
            title,
            LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f),
        )
        val cancel = Button(this).apply {
            text = "Cancel"
            setOnClickListener {
                finishAppleMusicAuthorization(null, "Apple Music connection cancelled")
            }
        }
        header.addView(
            cancel,
            LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ),
        )

        val stage = FrameLayout(this)
        root.addView(
            header,
            LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ),
        )
        root.addView(
            stage,
            LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                0,
                1f,
            ),
        )
        appleMusicAuthStage = stage
        appleMusicAuthDialog = dialog
        dialog.setContentView(root)
        dialog.setCancelable(true)
        dialog.setCanceledOnTouchOutside(false)
        dialog.setOnCancelListener {
            finishAppleMusicAuthorization(null, "Apple Music connection cancelled")
        }
        dialog.setOnDismissListener {
            if (pendingAppleMusicAuthResult != null) {
                finishAppleMusicAuthorization(null, "Apple Music connection cancelled")
            }
        }

        val nonce = UUID.randomUUID().toString()
        appleMusicAuthNonce = nonce
        appleMusicAuthHtml = appleMusicAuthPage(developerToken.trim(), nonce)

        val webView = try {
            WebView(this)
        } catch (_: Exception) {
            finishAppleMusicAuthorization(
                null,
                "Android System WebView is unavailable",
            )
            return
        }
        appleMusicAuthMainWebView = webView
        configureAppleMusicAuthMainWebView(webView)
        stage.addView(
            webView,
            FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            ),
        )
        try {
            dialog.show()
        } catch (_: Exception) {
            finishAppleMusicAuthorization(
                null,
                "Could not open Apple Music sign-in",
            )
            return
        }
        dialog.window?.setLayout(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.MATCH_PARENT,
        )
        dialog.window?.setSoftInputMode(
            android.view.WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE,
        )
        webView.loadUrl(APPLE_AUTH_PAGE_URL)
    }

    private fun configureAppleMusicBaseSettings(webView: WebView) {
        webView.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            javaScriptCanOpenWindowsAutomatically = true
            allowFileAccess = false
            allowContentAccess = false
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP) {
                mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
            }
        }
        CookieManager.getInstance().setAcceptCookie(true)
        CookieManager.getInstance().setAcceptThirdPartyCookies(webView, true)
    }

    private fun configureAppleMusicAuthMainWebView(webView: WebView) {
        configureAppleMusicBaseSettings(webView)
        webView.settings.setSupportMultipleWindows(true)
        webView.addJavascriptInterface(AppleMusicAuthBridge(appleMusicAuthNonce), APPLE_AUTH_BRIDGE)
        webView.webViewClient = object : WebViewClient() {
            override fun shouldInterceptRequest(
                view: WebView,
                request: WebResourceRequest,
            ): WebResourceResponse? {
                if (isAppleAuthHost(request.url)) {
                    return appleAuthAssetResponse(request.url, includePage = true)
                }
                return null
            }

            override fun shouldOverrideUrlLoading(
                view: WebView,
                request: WebResourceRequest,
            ): Boolean = !isAppleAuthPageUrl(request.url)

            @Deprecated("Deprecated in Java")
            override fun shouldOverrideUrlLoading(view: WebView, url: String): Boolean =
                !isAppleAuthPageUrl(Uri.parse(url))

            override fun onPageStarted(
                view: WebView,
                url: String?,
                favicon: android.graphics.Bitmap?,
            ) {
                tryCompleteAppleMusicAuthFromUrl(
                    Uri.parse(url ?: return),
                    "main-page",
                )
            }

            override fun onRenderProcessGone(
                view: WebView,
                detail: RenderProcessGoneDetail,
            ): Boolean {
                finishAppleMusicAuthorization(
                    null,
                    "Apple Music sign-in stopped unexpectedly",
                )
                return true
            }
        }
        webView.webChromeClient = object : WebChromeClient() {
            override fun onCreateWindow(
                view: WebView,
                isDialog: Boolean,
                isUserGesture: Boolean,
                resultMsg: android.os.Message,
            ): Boolean = openAppleMusicAuthPopup(resultMsg)

            override fun onCloseWindow(window: WebView) {
                if (window !== appleMusicAuthMainWebView) {
                    closeAppleMusicAuthPopup(window)
                }
            }

            override fun onPermissionRequest(request: android.webkit.PermissionRequest) {
                if (request.resources.contains(
                        android.webkit.PermissionRequest.RESOURCE_PROTECTED_MEDIA_ID,
                    )
                ) {
                    request.grant(
                        arrayOf(android.webkit.PermissionRequest.RESOURCE_PROTECTED_MEDIA_ID),
                    )
                } else {
                    request.deny()
                }
            }
        }
        appleMusicAuthWebViews.add(webView)
    }

    private fun openAppleMusicAuthPopup(resultMsg: android.os.Message): Boolean {
        if (isDestroyed || isFinishing) return false
        val stage = appleMusicAuthStage ?: return false
        val transport = resultMsg.obj as? WebView.WebViewTransport ?: return false
        appleMusicAuthPopupWebView?.let { closeAppleMusicAuthPopup(it) }

        val popup = try {
            WebView(this)
        } catch (_: Exception) {
            return false
        }
        configureAppleMusicBaseSettings(popup)
        popup.addJavascriptInterface(
            AppleMusicAuthBridge(appleMusicAuthNonce),
            APPLE_AUTH_BRIDGE,
        )
        popup.settings.setSupportMultipleWindows(false)
        popup.settings.loadWithOverviewMode = true
        popup.settings.useWideViewPort = true
        popup.webViewClient = object : WebViewClient() {
            override fun shouldInterceptRequest(
                view: WebView,
                request: WebResourceRequest,
            ): WebResourceResponse? {
                if (isAppleAuthHost(request.url)) {
                    tryCompleteAppleMusicAuthFromUrl(
                        request.url,
                        "popup-intercept",
                    )
                    return appleAuthAssetResponse(request.url, includePage = false)
                }
                return null
            }

            override fun shouldOverrideUrlLoading(
                view: WebView,
                request: WebResourceRequest,
            ): Boolean =
                request.isForMainFrame &&
                    tryCompleteAppleMusicAuthFromUrl(
                        request.url,
                        "popup-override",
                    )

            @Deprecated("Deprecated in Java")
            override fun shouldOverrideUrlLoading(view: WebView, url: String): Boolean =
                tryCompleteAppleMusicAuthFromUrl(
                    Uri.parse(url),
                    "popup-override",
                )

            override fun onPageStarted(
                view: WebView,
                url: String?,
                favicon: android.graphics.Bitmap?,
            ) {
                val uri = Uri.parse(url ?: return)
                if (tryCompleteAppleMusicAuthFromUrl(uri, "popup-start")) {
                    runCatching { view.stopLoading() }
                    return
                }
                if (isAppleAuthDomain(uri)) {
                    injectAppleMusicTokenCapture(view)
                }
            }

            override fun onPageFinished(view: WebView, url: String?) {
                val uri = Uri.parse(url ?: "")
                if (tryCompleteAppleMusicAuthFromUrl(uri, "popup-finish")) return
                if (isAppleAuthDomain(uri)) {
                    injectAppleMusicTokenCapture(view)
                    return
                }
                if (isAppleAuthHost(uri)) {
                    closeAppleMusicAuthPopup(view)
                }
            }

            override fun onRenderProcessGone(
                view: WebView,
                detail: RenderProcessGoneDetail,
            ): Boolean {
                closeAppleMusicAuthPopup(view)
                Handler(Looper.getMainLooper()).post {
                    finishAppleMusicAuthorization(
                        null,
                        "Apple Music sign-in stopped unexpectedly",
                    )
                }
                return true
            }
        }
        popup.webChromeClient = object : WebChromeClient() {
            override fun onCloseWindow(window: WebView) {
                closeAppleMusicAuthPopup(window)
            }
        }
        appleMusicAuthPopupWebView = popup
        appleMusicAuthWebViews.add(popup)
        stage.addView(
            popup,
            FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            ),
        )
        transport.webView = popup
        resultMsg.sendToTarget()
        return true
    }

    private fun closeAppleMusicAuthPopup(window: WebView) {
        if (window === appleMusicAuthMainWebView) return
        if (appleMusicAuthPopupWebView === window) {
            appleMusicAuthPopupWebView = null
        }
        appleMusicAuthWebViews.remove(window)
        (window.parent as? ViewGroup)?.removeView(window)
        runCatching { window.stopLoading() }
        Handler(Looper.getMainLooper()).post {
            runCatching { window.destroy() }
        }
    }

    private fun isAppleAuthDomain(uri: Uri): Boolean {
        if (!uri.scheme.equals("https", ignoreCase = true)) return false
        val host = uri.host?.lowercase() ?: return false
        return host == "apple.com" || host.endsWith(".apple.com")
    }

    private fun isAppleTokenChar(ch: Char): Boolean =
        ch.isLetterOrDigit() ||
            ch == '+' ||
            ch == '/' ||
            ch == '=' ||
            ch == '_' ||
            ch == '-' ||
            ch == '.'

    private fun normalizedAppleMusicUserToken(raw: String?): String {
        val text = raw?.trim().orEmpty()
        if (text.isEmpty()) return ""
        fun valid(value: String): Boolean =
            value.length in 16..20000 && value.all(::isAppleTokenChar)
        if (valid(text)) return text
        val unquoted = text.trim('"', '\'')
        if (unquoted != text && valid(unquoted)) return unquoted
        if (text.contains('%')) {
            val decoded = runCatching {
                URLDecoder.decode(text.replace("+", "%2B"), "UTF-8").trim()
            }.getOrNull()
            if (decoded != null && valid(decoded)) return decoded
        }
        // Older auth captures sometimes lost base64 "+" to form decoding,
        // which turns it into spaces. Recover it when the rest is valid.
        val withPlus = text.replace(' ', '+')
        if (valid(withPlus)) return withPlus
        val compact = text.filterNot { it.isWhitespace() }
        if (valid(compact)) return compact
        return ""
    }

    private fun isPlausibleMusicUserToken(token: String): Boolean =
        normalizedAppleMusicUserToken(token).isNotEmpty()

    private fun authTokenShape(token: String): String {
        if (token.isBlank()) return "missing"
        val valid = isPlausibleMusicUserToken(token)
        val padding = token.length - token.trimEnd('=').length
        return "len=${token.length} valid=$valid padding=$padding"
    }

    /**
     * Captures the Music User Token as soon as Apple's authorization page exposes it.
     *
     * MusicKit normally hands the token back to the opener page with postMessage. That
     * hand-off is fragile inside Android WebView (popups have a separate WebView and
     * renderer), so also read the token from the authorization URL, the fallback
     * sessionStorage entry, and Apple's getMusicUserToken response. The final popup
     * callback navigates to the appassets referrer URL with `#<base64 JSON>`.
     */
    private fun tryCompleteAppleMusicAuthFromUrl(uri: Uri, source: String): Boolean {
        if (!isAppleAuthDomain(uri) && !isAppleAuthHost(uri)) return false
        val rawToken = extractAppleMusicTokenFromUrl(uri) ?: return false
        val token = normalizedAppleMusicUserToken(rawToken)
        if (token.isEmpty()) return false
        AppleDrmLog.i(
            "auth token captured source=$source host=${uri.host.orEmpty()} " +
                "shape=${authTokenShape(token)}",
        )
        Handler(Looper.getMainLooper()).post {
            finishAppleMusicAuthorization(token, null)
        }
        return true
    }

    private fun extractAppleMusicTokenFromUrl(uri: Uri): String? {
        val encodedQuery = uri.encodedQuery
        if (!encodedQuery.isNullOrEmpty()) {
            val direct = extractRawQueryParameter(encodedQuery, "musicUserToken")
            if (isPlausibleMusicUserToken(direct.orEmpty())) return direct!!.trim()
            val ap = extractRawQueryParameter(encodedQuery, "ap")
            val fromAp = ap?.let {
                decodeAppleMusicTokenData(decodeTokenComponent(it))
            }
            if (!fromAp.isNullOrBlank()) return fromAp
        }
        val encodedFragment = uri.encodedFragment
        if (!encodedFragment.isNullOrEmpty()) {
            val fromFragmentQuery =
                extractRawQueryParameter(encodedFragment, "musicUserToken")
            if (isPlausibleMusicUserToken(fromFragmentQuery.orEmpty())) {
                return fromFragmentQuery!!.trim()
            }
            val apFragment = extractRawQueryParameter(encodedFragment, "ap")
            val fromFragmentAp = apFragment?.let {
                decodeAppleMusicTokenData(decodeTokenComponent(it))
            }
            if (!fromFragmentAp.isNullOrBlank()) return fromFragmentAp
            var candidate = encodedFragment
            val queryIndex = candidate.indexOf('?')
            if (queryIndex >= 0) candidate = candidate.substring(0, queryIndex)
            candidate = decodeTokenComponent(candidate).trim()
            if (candidate.startsWith("?")) candidate = candidate.removePrefix("?")
            if (candidate.startsWith("ap=")) candidate = candidate.removePrefix("ap=")
            if (candidate.isNotEmpty()) {
                val token = decodeAppleMusicTokenData(candidate)
                if (!token.isNullOrBlank()) return token
            }
        }
        return null
    }

    /** Preserve base64 literal `+` instead of treating it as a decoded space. */
    private fun decodeTokenComponent(value: String): String =
        Uri.decode(value.replace("+", "%2B"))

    private fun extractRawQueryParameter(encoded: String, name: String): String? {
        for (part in encoded.split("&")) {
            val separator = part.indexOf('=')
            val rawKey = if (separator >= 0) part.substring(0, separator) else part
            if (decodeTokenComponent(rawKey) == name) {
                val rawValue = if (separator >= 0) part.substring(separator + 1) else ""
                return decodeTokenComponent(rawValue)
            }
        }
        return null
    }

    private fun decodeAppleMusicTokenData(encoded: String): String? {
        val candidate = encoded.trim()
        if (candidate.length < 16) return null
        val allowed = candidate.all { ch ->
            ch.isLetterOrDigit() ||
                ch == '+' ||
                ch == '/' ||
                ch == '=' ||
                ch == '_' ||
                ch == '-'
        }
        if (!allowed) return null
        val bytes = runCatching {
            android.util.Base64.decode(candidate, android.util.Base64.DEFAULT)
        }.recoverCatching {
            android.util.Base64.decode(candidate, android.util.Base64.URL_SAFE)
        }.getOrNull() ?: return null
        val json = runCatching {
            org.json.JSONObject(String(bytes, Charsets.UTF_8))
        }.getOrNull() ?: return null
        if (!json.has("itre") && !json.has("cid")) return null
        val token = json.optString("musicUserToken").trim()
        if (!isPlausibleMusicUserToken(token)) return null
        return token
    }

    private fun injectAppleMusicTokenCapture(webView: WebView) {
        val nonce = appleMusicAuthNonce
        if (nonce.isEmpty()) return
        val nonceLiteral = org.json.JSONObject.quote(nonce)
        val script = """
            (function () {
              try {
                var nonce = $nonceLiteral;
                function validToken(token) {
                  if (typeof token !== "string") return "";
                  var value = token.trim();
                  if (value.length < 16 || value.length > 20000) return "";
                  if (/^[A-Za-z0-9+/=_.-]+$/.test(value)) return value;
                  if (value.indexOf("%") >= 0) {
                    try {
                      var decoded = decodeURIComponent(value).trim();
                      if (decoded.length >= 16 && decoded.length <= 20000 &&
                          /^[A-Za-z0-9+/=_.-]+$/.test(decoded)) return decoded;
                    } catch (_) {}
                  }
                  var spaced = value.replace(/ /g, "+");
                  if (spaced.length >= 16 && spaced.length <= 20000 &&
                      /^[A-Za-z0-9+/=_.-]+$/.test(spaced)) return spaced;
                  return "";
                }
                function reportToken(token, source) {
                  var value = validToken(token);
                  if (!value || window.__ns3AppleTokenReported) return;
                  try {
                    if (window.Ns3AppleMusicAuth) {
                      if (window.Ns3AppleMusicAuth.completeWithSource) {
                        window.Ns3AppleMusicAuth.completeWithSource(
                          value,
                          nonce,
                          String(source || "js")
                        );
                      } else if (window.Ns3AppleMusicAuth.complete) {
                        window.Ns3AppleMusicAuth.complete(value, nonce);
                      }
                      window.__ns3AppleTokenReported = true;
                    }
                  } catch (_) {}
                }
                function queryValue(query, name) {
                  if (!query) return "";
                  var parts = String(query).split("&");
                  for (var i = 0; i < parts.length; i++) {
                    var part = parts[i];
                    var eq = part.indexOf("=");
                    var key = eq >= 0 ? part.slice(0, eq) : part;
                    var value = eq >= 0 ? part.slice(eq + 1) : "";
                    try { key = decodeURIComponent(key); } catch (_) {}
                    if (key === name) {
                      try { return decodeURIComponent(value); } catch (_) { return value; }
                    }
                  }
                  return "";
                }
                function tokenFromBase64(value) {
                  if (!value) return "";
                  try {
                    var parsed = JSON.parse(atob(String(value)));
                    if (!parsed || typeof parsed !== "object") return "";
                    if (!("itre" in parsed || "cid" in parsed)) return "";
                    return validToken(parsed.musicUserToken);
                  } catch (_) {
                    return "";
                  }
                }
                function tokenFromLocation() {
                  try {
                    var href = String(window.location.href || "");
                    var noHash = href.split("#")[0];
                    var q = noHash.indexOf("?");
                    if (q >= 0) {
                      var query = noHash.slice(q + 1);
                      var fromQuery = validToken(queryValue(query, "musicUserToken"));
                      if (fromQuery) {
                        return { token: fromQuery, source: "location-query" };
                      }
                      var fromQueryAp = tokenFromBase64(queryValue(query, "ap"));
                      if (fromQueryAp) {
                        return { token: fromQueryAp, source: "location-query-ap" };
                      }
                    }
                    var h = href.indexOf("#");
                    if (h >= 0) {
                      var fragment = href.slice(h + 1);
                      var fromFragment = validToken(
                        queryValue(fragment, "musicUserToken")
                      );
                      if (fromFragment) {
                        return { token: fromFragment, source: "location-fragment-query" };
                      }
                      var fragmentAp = tokenFromBase64(queryValue(fragment, "ap"));
                      if (fragmentAp) {
                        return { token: fragmentAp, source: "location-fragment-ap" };
                      }
                      try { fragment = decodeURIComponent(fragment); } catch (_) {}
                      if (fragment.indexOf("ap=") === 0) fragment = fragment.slice(3);
                      var fromBase64 = tokenFromBase64(fragment);
                      if (fromBase64) {
                        return { token: fromBase64, source: "location-fragment-base64" };
                      }
                    }
                  } catch (_) {}
                  return null;
                }
                function checkStorage() {
                  try {
                    var value = window.sessionStorage.getItem("ap");
                    if (value) {
                      var token = tokenFromBase64(value);
                      if (token) reportToken(token, "storage-ap");
                    }
                  } catch (_) {}
                }
                var initial = tokenFromLocation();
                if (initial) reportToken(initial.token, initial.source);
                checkStorage();
                if (window.__ns3AppleCaptureInstalled) return;
                window.__ns3AppleCaptureInstalled = true;
                try {
                  var originalSetItem = Storage.prototype.setItem;
                  Storage.prototype.setItem = function (key, value) {
                    originalSetItem.apply(this, arguments);
                    try {
                      if (String(key) === "ap") {
                        var token = tokenFromBase64(value);
                        if (token) reportToken(token, "storage-set-ap");
                      }
                    } catch (_) {}
                  };
                } catch (_) {}
                try {
                  if (typeof window.fetch === "function") {
                    var originalFetch = window.fetch;
                    window.fetch = function (input, init) {
                      var url = "";
                      try {
                        url = typeof input === "string"
                          ? input
                          : (input && input.url ? input.url : "");
                      } catch (_) {}
                      var promise = originalFetch.apply(this, arguments);
                      if (url && url.indexOf("getMusicUserToken") >= 0) {
                        try {
                          promise.then(function (response) {
                            try {
                              response.clone().json().then(function (data) {
                                try {
                                  var token = validToken(
                                    data && data.musicUserToken
                                  );
                                  if (token) {
                                    reportToken(token, "getMusicUserToken");
                                  }
                                } catch (_) {}
                              }).catch(function () {});
                            } catch (_) {}
                          }).catch(function () {});
                        } catch (_) {}
                      }
                      return promise;
                    };
                  }
                } catch (_) {}
                try {
                  window.setInterval(function () {
                    var current = tokenFromLocation();
                    if (current) reportToken(current.token, current.source);
                    checkStorage();
                  }, 250);
                } catch (_) {}
              } catch (_) {}
            })();
        """.trimIndent()
        webView.evaluateJavascript(script, null)
    }

    private fun isAppleAuthHost(uri: Uri): Boolean =
        uri.scheme.equals("https", ignoreCase = true) &&
            uri.host.equals(APPLE_AUTH_HOST, ignoreCase = true)

    private fun isAppleAuthPageUrl(uri: Uri): Boolean {
        if (uri.scheme.equals("about", ignoreCase = true)) return true
        val path = uri.path.orEmpty()
        return isAppleAuthHost(uri) &&
            (path == "/assets/musickit/index.html" || path == "/")
    }

    private fun appleAuthAssetResponse(uri: Uri, includePage: Boolean): WebResourceResponse {
        val path = uri.path.orEmpty()
        val html = when {
            includePage &&
                (path == "/assets/musickit/index.html" || path == "/" || path.isEmpty()) ->
                appleMusicAuthHtml
            !includePage -> "<!doctype html><html><head><meta charset=\"utf-8\">" +
                "<title>ns3</title></head><body></body></html>"
            else -> ""
        }
        if (html.isEmpty()) {
            return WebResourceResponse(
                "text/plain",
                "utf-8",
                404,
                "Not Found",
                mapOf("Cache-Control" to "no-store"),
                ByteArrayInputStream(ByteArray(0)),
            )
        }
        val bytes = html.toByteArray(Charsets.UTF_8)
        return WebResourceResponse(
            "text/html",
            "utf-8",
            200,
            "OK",
            mapOf(
                "Cache-Control" to "no-store",
                "Content-Length" to bytes.size.toString(),
            ),
            ByteArrayInputStream(bytes),
        )
    }

    private fun appleMusicAuthPage(developerToken: String, nonce: String): String {
        val tokenLiteral = org.json.JSONObject.quote(developerToken)
        val nonceLiteral = org.json.JSONObject.quote(nonce)
        return """
            <!doctype html>
            <html>
            <head>
              <meta name="viewport" content="width=device-width, initial-scale=1">
              <meta charset="utf-8">
              <title>Connect Apple Music</title>
              <style>
                body { font-family: sans-serif; margin: 24px; color: #202124; }
                h2 { margin: 8px 0 12px; font-size: 22px; }
                p { line-height: 1.5; color: #555; }
                button { margin-top: 20px; padding: 14px 18px; border: 0;
                         border-radius: 12px; background: #fa2d48; color: white;
                         font-size: 16px; font-weight: 600; width: 100%; }
                button:disabled { opacity: .5; }
                #status { min-height: 24px; margin-top: 16px; }
              </style>
            </head>
            <body>
              <h2>Sign in to Apple Music</h2>
              <p>Continue to Apple Music and allow ns3 to access your Apple Music account.</p>
              <button id="connect" type="button" disabled onclick="connectAppleMusic()">
                Continue with Apple Music
              </button>
              <p id="status">Loading Apple Music sign-in…</p>
              <script>
                try {
                  window.localStorage.clear();
                  window.sessionStorage.clear();
                  document.cookie.split(";").forEach(function (entry) {
                    const name = entry.split("=")[0].trim();
                    if (name) {
                      document.cookie = name + "=; expires=Thu, 01 Jan 1970 00:00:00 GMT; path=/";
                    }
                  });
                } catch (_) {}
                let musicKit = null;
                let initializing = false;
                let connected = false;
                let scriptLoading = false;
                let scriptAttempts = 0;
                const authNonce = $nonceLiteral;
                function validToken(token) {
                  if (typeof token !== "string") return "";
                  const value = token.trim();
                  if (value.length < 16 || value.length > 20000) return "";
                  if (/^[A-Za-z0-9+/=_.-]+$/.test(value)) return value;
                  if (value.indexOf("%") >= 0) {
                    try {
                      const decoded = decodeURIComponent(value).trim();
                      if (decoded.length >= 16 && decoded.length <= 20000 &&
                          /^[A-Za-z0-9+/=_.-]+$/.test(decoded)) return decoded;
                    } catch (_) {}
                  }
                  const spaced = value.replace(/ /g, "+");
                  if (spaced.length >= 16 && spaced.length <= 20000 &&
                      /^[A-Za-z0-9+/=_.-]+$/.test(spaced)) return spaced;
                  return "";
                }
                function messageToken(data) {
                  try {
                    if (typeof data === "string") {
                      try {
                        data = JSON.parse(data);
                      } catch (_) {
                        return "";
                      }
                    }
                    if (!data || typeof data !== "object") return "";
                    if (Array.isArray(data)) {
                      for (let i = 0; i < data.length; i++) {
                        const item = messageToken(data[i]);
                        if (item) return item;
                      }
                      return "";
                    }
                    if (typeof data.userToken === "string") {
                      const direct = validToken(data.userToken);
                      if (direct) return direct;
                    }
                    if (data.params) {
                      const fromParams = messageToken(data.params);
                      if (fromParams) return fromParams;
                    }
                    if (typeof data.result === "string") {
                      const fromString = validToken(data.result);
                      if (fromString) return fromString;
                    }
                    if (data.result) {
                      const fromResult = messageToken(data.result);
                      if (fromResult) return fromResult;
                    }
                  } catch (_) {}
                  return "";
                }
                window.addEventListener("message", function (event) {
                  try {
                    const origin = String((event && event.origin) || "");
                    if (!/^https:\/\/([a-z0-9-]+\.)*apple\.com$/i.test(origin)) return;
                    const token = messageToken(event.data);
                    if (!token || connected || !window.Ns3AppleMusicAuth) return;
                    connected = true;
                    try {
                      window.localStorage.clear();
                      window.sessionStorage.clear();
                    } catch (_) {}
                    showStatus("Connected. Returning to ns3…");
                    if (window.Ns3AppleMusicAuth.completeWithSource) {
                      window.Ns3AppleMusicAuth.completeWithSource(
                        token,
                        authNonce,
                        "opener-message"
                      );
                    } else {
                      window.Ns3AppleMusicAuth.complete(token, authNonce);
                    }
                    if (event.stopImmediatePropagation) event.stopImmediatePropagation();
                  } catch (_) {}
                }, false);
                try {
                  if (typeof window.fetch === "function") {
                    const originalFetch = window.fetch.bind(window);
                    window.fetch = function (input, init) {
                      try {
                        const url = typeof input === "string"
                          ? input
                          : (input && input.url ? String(input.url) : "");
                        if (url.indexOf("api.music.apple.com/v1/me/storefront") >= 0) {
                          // Developer tokens scraped from the Apple Music web
                          // app are restricted to apple.com origins, so the
                          // WebView's appassets origin is refused here. The app
                          // only needs the Music User Token, not MusicKit's
                          // storefront lookup, so satisfy that check locally.
                          const payload = {
                            data: [{
                              id: "us",
                              type: "storefronts",
                              attributes: { name: "United States" }
                            }]
                          };
                          return Promise.resolve({
                            ok: true,
                            status: 200,
                            statusText: "OK",
                            json: function () { return Promise.resolve(payload); },
                            text: function () { return Promise.resolve(JSON.stringify(payload)); }
                          });
                        }
                      } catch (_) {}
                      return originalFetch(input, init);
                    };
                  }
                } catch (_) {}
                function showStatus(text) {
                  const status = document.getElementById("status");
                  if (status) status.textContent = text;
                }
                function setButton(label, disabled) {
                  const button = document.getElementById("connect");
                  if (!button) return;
                  button.textContent = label;
                  button.disabled = disabled;
                }
                function showLoadFailure() {
                  showStatus("Apple Music sign-in could not load. Check your connection and try again.");
                  setButton("Retry", false);
                }
                function loadMusicKitScript() {
                  if (window.MusicKit) {
                    initializeMusicKit();
                    return;
                  }
                  if (scriptLoading) return;
                  scriptLoading = true;
                  setButton("Loading…", true);
                  showStatus("Loading Apple Music sign-in…");
                  const previous = document.getElementById("musickit-script");
                  if (previous) previous.remove();
                  const script = document.createElement("script");
                  script.id = "musickit-script";
                  script.async = true;
                  scriptAttempts += 1;
                  script.src = "https://js-cdn.music.apple.com/musickit/v3/musickit.js" +
                    (scriptAttempts > 1 ? "?retry=" + scriptAttempts : "");
                  script.onload = function () {
                    scriptLoading = false;
                    if (window.MusicKit) {
                      initializeMusicKit();
                    } else {
                      showLoadFailure();
                    }
                  };
                  script.onerror = function () {
                    scriptLoading = false;
                    showLoadFailure();
                  };
                  document.head.appendChild(script);
                }
                async function initializeMusicKit() {
                  if (musicKit || initializing || connected) return !!musicKit;
                  if (!window.MusicKit) {
                    showLoadFailure();
                    return false;
                  }
                  initializing = true;
                  try {
                    const configured = await window.MusicKit.configure({
                      developerToken: $tokenLiteral,
                      app: { name: "ns3", build: "1.0.0" }
                    });
                    musicKit = window.MusicKit.getInstance() || configured || null;
                    if (!musicKit) throw new Error("MusicKit unavailable");
                    initializing = false;
                    setButton("Continue with Apple Music", false);
                    showStatus("Tap Continue to sign in and approve ns3.");
                    return true;
                  } catch (_) {
                    initializing = false;
                    setButton("Retry", false);
                    showStatus("Apple Music sign-in could not initialize. Tap to try again.");
                    return false;
                  }
                }
                async function connectAppleMusic() {
                  if (!musicKit) {
                    if (!window.MusicKit) {
                      loadMusicKitScript();
                      return;
                    }
                    const ready = await initializeMusicKit();
                    if (!ready || !musicKit) return;
                  }
                  if (!musicKit || connected) return;
                  setButton("Connecting…", true);
                  showStatus("Waiting for Apple Music authorization…");
                  try {
                    const result = await musicKit.authorize();
                    if (connected) return;
                    const userToken =
                      typeof result === "string" && result.length > 0
                        ? result
                        : (musicKit.musicUserToken || "");
                    if (!userToken) throw new Error("Token unavailable");
                    if (!window.Ns3AppleMusicAuth) throw new Error("Bridge unavailable");
                    try {
                      window.localStorage.clear();
                      window.sessionStorage.clear();
                    } catch (_) {}
                    showStatus("Connected. Returning to ns3…");
                    window.Ns3AppleMusicAuth.complete(userToken, authNonce);
                    connected = true;
                  } catch (error) {
                    setButton("Try again", false);
                    var detail = "";
                    if (error === 0) {
                      detail = "The sign-in window closed before approval finished.";
                    } else if (error === 1) {
                      detail = "Apple Music authorization was declined.";
                    } else if (error === -1) {
                      detail = "Apple Music authorization is unavailable right now.";
                    } else if (error && error.name) {
                      detail = String(error.name) + (error.message ? ": " + String(error.message) : "");
                    } else if (error && error.message) {
                      detail = String(error.message);
                    } else if (typeof error === "string" && error.length > 0) {
                      detail = error;
                    }
                    if (detail.length > 160) detail = detail.slice(0, 160);
                    showStatus(detail
                      ? "Authorization did not complete. " + detail + " You can try again."
                      : "Authorization did not complete. You can try again.");
                  }
                }
                document.addEventListener("musickitloaded", initializeMusicKit);
                setButton("Loading…", true);
                showStatus("Loading Apple Music sign-in…");
                loadMusicKitScript();
              </script>
            </body>
            </html>
        """.trimIndent()
    }

    private inner class AppleMusicAuthBridge(private val nonce: String) {
        @JavascriptInterface
        fun complete(userToken: String?, nonce: String?) {
            completeWithSource(userToken, nonce, "js-bridge")
        }

        @JavascriptInterface
        fun completeWithSource(userToken: String?, nonce: String?, source: String?) {
            if (nonce != appleMusicAuthNonce || nonce != this.nonce) return
            val token = normalizedAppleMusicUserToken(userToken)
            if (token.isEmpty()) {
                AppleDrmLog.w(
                    "auth bridge rejected token shape=" +
                        authTokenShape(userToken?.trim().orEmpty()),
                )
                return
            }
            val cleanSource = source?.trim()
                ?.takeIf { it.isNotEmpty() && it.length <= 48 }
                ?: "js-bridge"
            AppleDrmLog.i(
                "auth token captured source=$cleanSource shape=${authTokenShape(token)}",
            )
            finishAppleMusicAuthorization(token, null)
        }
    }

    private fun cancelAppleMusicAuthorization() {
        finishAppleMusicAuthorization(null, "Apple Music connection cancelled")
    }

    private fun finishAppleMusicAuthorization(userToken: String?, error: String?) {
        runOnUiThread {
            val result = pendingAppleMusicAuthResult ?: return@runOnUiThread
            pendingAppleMusicAuthResult = null
            val dialog = appleMusicAuthDialog
            appleMusicAuthDialog = null
            dialog?.setOnDismissListener(null)
            if (!userToken.isNullOrBlank()) {
                result.success(userToken)
            } else {
                result.error(
                    "apple_music_auth",
                    error ?: "Apple Music authorization did not complete",
                    null,
                )
            }
            if (!userToken.isNullOrBlank()) {
                runCatching { CookieManager.getInstance().flush() }
            }
            runCatching { dialog?.dismiss() }
            destroyAppleMusicAuthWebViews()
        }
    }

    private fun destroyAppleMusicAuthWebViews() {
        appleMusicAuthNonce = ""
        appleMusicAuthHtml = ""
        appleMusicAuthMainWebView = null
        appleMusicAuthPopupWebView = null
        val views = appleMusicAuthWebViews.toList()
        appleMusicAuthWebViews.clear()
        for (webView in views) {
            try {
                webView.stopLoading()
                webView.removeJavascriptInterface(APPLE_AUTH_BRIDGE)
                (webView.parent as? ViewGroup)?.removeView(webView)
                // Destroy on a later main-loop turn: Chromium may still be
                // unwinding the page/bridge callback that triggered teardown.
                Handler(Looper.getMainLooper()).post {
                    runCatching { webView.destroy() }
                }
            } catch (_: Exception) {}
        }
        appleMusicAuthStage?.removeAllViews()
        appleMusicAuthStage = null
    }

    companion object {
        private const val APPLE_AUTH_HOST = "appassets.androidplatform.net"
        private const val APPLE_AUTH_PAGE_URL =
            "https://$APPLE_AUTH_HOST/assets/musickit/index.html"
        private const val APPLE_AUTH_BRIDGE = "Ns3AppleMusicAuth"
    }

    private fun authDp(value: Int): Int =
        (value * resources.displayMetrics.density).toInt()

    private fun ensureDrmPlayer(): AppleDrmPlayer =
        drmPlayer ?: AppleDrmPlayer(this) { event -> emitDrmEvent(event) }.also {
            drmPlayer = it
        }

    private fun emitDrmEvent(event: Map<String, Any?>) {
        runOnUiThread {
            if (isDestroyed || isFinishing) return@runOnUiThread
            try {
                drmEventSink?.success(event)
            } catch (_: Exception) {}
        }
    }

    private fun idleDrmState(): Map<String, Any?> = mapOf(
        "loaded" to false,
        "preparing" to false,
        "event" to "state",
        "processingState" to "idle",
        "playing" to false,
        "playWhenReady" to false,
        "positionMs" to 0L,
        "bufferedMs" to 0L,
        "durationMs" to 0L,
        "speed" to 1.0,
        "volume" to 1.0,
    )

    /** Forward native events to the Dart-side AppLog safely on the main thread. */
    private fun log(level: String, message: String) {
        runOnUiThread {
            if (isDestroyed || isFinishing) return@runOnUiThread
            try {
                channel?.invokeMethod(
                    "nativeLog",
                    mapOf("level" to level, "message" to message),
                )
            } catch (_: Exception) {}
        }
    }

    private fun requestNotificationPermission(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < 33 || notificationPermissionGranted()) {
            result.success(notificationStatus())
            return
        }
        if (pendingPermissionResult != null) {
            result.error("busy", "Notification permission request already active", null)
            return
        }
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
        if (pendingImageResult != null) {
            result.error("busy", "Image picker is already open", null)
            return
        }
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
                val maxBytes = 8 * 1024 * 1024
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
            } catch (e: Throwable) {
                log("warn", "pickProfileImage read failed: ${e.message}")
                null
            }
            runOnUiThread {
                if (!isDestroyed && !isFinishing) {
                    try {
                        callback.success(bytes)
                    } catch (_: Exception) {}
                }
            }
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
        if (pendingAudioPermissionResult != null) {
            result.error("busy", "Audio permission request already active", null)
            return
        }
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
                    MediaStore.Audio.Media.TRACK,
                    MediaStore.Audio.Media.YEAR,
                    MediaStore.Audio.Media.COMPOSER,
                    MediaStore.Audio.Media.DATE_ADDED,
                    MediaStore.Audio.Media.DATE_MODIFIED,
                )
                val optionalProjection = arrayOf(
                    "genre",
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
                    val genreCol = cursor.getColumnIndex("genre")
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
                        val discRaw = textAt(discCol)
                        if (discRaw.isNotEmpty()) {
                            if (discRaw.contains('/')) {
                                val parts = discRaw.split('/', limit = 2)
                                val d = parts[0].trim().toIntOrNull() ?: 0
                                val totalD = parts.getOrNull(1)?.trim()?.toIntOrNull() ?: 0
                                if (d > 0) item["disc_number"] = d
                                if (totalD > 0) item["total_discs"] = totalD
                            } else {
                                val disc = discRaw.toIntOrNull() ?: 0
                                if (disc > 0) {
                                    item["disc_number"] = disc % 1000
                                    val totalDiscs = disc / 1000
                                    if (totalDiscs > 0) item["total_discs"] = totalDiscs
                                }
                            }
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
            runOnUiThread {
                if (!isDestroyed && !isFinishing) {
                    try {
                        result.success(items)
                    } catch (_: Exception) {}
                }
            }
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
            if (!file.isFile || !file.path.startsWith(sharedDir.path + File.separator)) {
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
