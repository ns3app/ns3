package com.music.ns3

import android.net.Uri
import androidx.media3.common.C
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.datasource.HttpDataSource
import androidx.media3.exoplayer.drm.ExoMediaDrm
import androidx.media3.exoplayer.drm.HttpMediaDrmCallback
import androidx.media3.exoplayer.drm.MediaDrmCallback
import androidx.media3.exoplayer.drm.MediaDrmCallbackException
import androidx.media3.exoplayer.mediacodec.MediaCodecUtil
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URI
import java.net.URL
import java.net.URLDecoder
import java.net.URLEncoder
import java.util.Locale
import java.util.UUID
import java.util.zip.GZIPInputStream

/**
 * Strict HTTPS + Apple-host policy for all native Apple network requests.
 * Credentials and media URLs are only sent to Apple-owned domains, and
 * sensitive headers are stripped when a redirect crosses origins.
 */
internal object AppleHostPolicy {
    private val APPLE_DOMAINS = listOf("apple.com", "itunes.com", "mzstatic.com")

    fun isAppleHost(host: String?): Boolean {
        val normalized = host.orEmpty().trim().trimEnd('.').lowercase(Locale.US)
        if (normalized.isEmpty()) return false
        return APPLE_DOMAINS.any { domain ->
            normalized == domain || normalized.endsWith(".$domain")
        }
    }

    fun requireAllowed(raw: String): URI {
        val uri = runCatching { URI(raw) }.getOrNull()
            ?: throw IOException("Invalid Apple URL")
        val scheme = uri.scheme.orEmpty()
        val port = uri.port
        if (!scheme.equals("https", ignoreCase = true) ||
            !uri.userInfo.isNullOrEmpty() ||
            (port != -1 && port != 443) ||
            !isAppleHost(uri.host)
        ) {
            throw IOException("Blocked non-Apple or insecure URL")
        }
        return uri
    }

    fun isSensitiveHeader(name: String): Boolean {
        val lower = name.trim().lowercase(Locale.US)
        return lower == "authorization" ||
            lower == "cookie" ||
            lower == "media-user-token" ||
            lower == "x-apple-music-user-token" ||
            lower == "music-user-token" ||
            lower.contains("authorization") ||
            lower.contains("cookie") ||
            lower.contains("token")
    }

    fun stripSensitiveHeaders(headers: Map<String, String>): Map<String, String> {
        val out = LinkedHashMap<String, String>()
        for ((key, value) in headers) {
            if (key.isBlank() || value.isBlank()) continue
            if (isSensitiveHeader(key)) continue
            out[key] = value
        }
        return out
    }

    /** Headers that are safe to attach as Media3 default request properties. */
    fun isSafeUpstreamHeader(name: String): Boolean {
        val lower = name.trim().lowercase(Locale.US)
        return lower == "user-agent" ||
            lower == "accept" ||
            lower == "accept-language"
    }
}

internal object UriCompat {
    fun encode(value: String): String =
        URLEncoder.encode(value, "UTF-8").replace("+", "%20")

    fun decode(value: String): String =
        runCatching { URLDecoder.decode(value, "UTF-8") }.getOrDefault(value)
}

internal data class AppleHttpResponse(
    val code: Int,
    val body: ByteArray,
    val contentType: String,
)

/**
 * Permanent Apple Music license refusal. [regionUnavailable] marks tracks
 * Apple refuses for the account's storefront/rights (failureType 3077 /
 * status -1002); those must not be retried by Media3.
 */
internal class AppleDrmRefusalException(
    message: String,
    val regionUnavailable: Boolean = false,
) : IllegalStateException(message)

/** Walks the cause chain to detect Apple region/rights refusals. */
internal fun Throwable.isAppleRegionUnavailable(): Boolean {
    var current: Throwable? = this
    val seen = HashSet<Throwable>()
    while (current != null && seen.add(current)) {
        if (current is AppleDrmRefusalException && current.regionUnavailable) {
            return true
        }
        val text = current.message.orEmpty()
        if (text.contains("failureType=3077", ignoreCase = true) ||
            text.contains("status=-1002", ignoreCase = true)
        ) {
            return true
        }
        current = current.cause
    }
    return false
}

/** Small HttpURLConnection wrapper used only for non-DRM HLS/init fetches. */
internal object AppleHttp {
    private const val CONNECT_TIMEOUT_MS = 15_000
    private const val READ_TIMEOUT_MS = 30_000
    private const val MAX_TEXT_BYTES = 16 * 1024 * 1024
    private const val MAX_BINARY_BYTES = 32 * 1024 * 1024
    private const val MAX_REDIRECTS = 5

    fun getText(
        url: String,
        headers: Map<String, String>,
        maxBytes: Int = MAX_TEXT_BYTES,
    ): AppleHttpResponse = get(url, headers, range = null, maxBytes = maxBytes)

    fun getBytes(
        url: String,
        headers: Map<String, String>,
        range: String? = null,
        maxBytes: Int = MAX_BINARY_BYTES,
    ): AppleHttpResponse = get(url, headers, range, maxBytes)

    private fun originKey(uri: URI): String {
        val port = if (uri.port == -1) 443 else uri.port
        return "${uri.scheme.orEmpty().lowercase(Locale.US)}://" +
            "${uri.host.orEmpty().lowercase(Locale.US)}:$port"
    }

    private fun get(
        initialUrl: String,
        headers: Map<String, String>,
        range: String?,
        maxBytes: Int,
    ): AppleHttpResponse {
        var current = initialUrl
        var redirects = 0
        var initialOrigin = ""
        var requestHeaders = LinkedHashMap<String, String>()
        for ((key, value) in headers) {
            if (key.isBlank() || value.isBlank()) continue
            requestHeaders[key] = value
        }
        while (true) {
            val validated = AppleHostPolicy.requireAllowed(current)
            val origin = originKey(validated)
            if (initialOrigin.isEmpty()) {
                initialOrigin = origin
            } else if (origin != initialOrigin) {
                // Never forward credentials to a different origin on redirect.
                requestHeaders = LinkedHashMap(
                    AppleHostPolicy.stripSensitiveHeaders(requestHeaders),
                )
            }
            val connection = (validated.toURL().openConnection() as HttpURLConnection).apply {
                requestMethod = "GET"
                instanceFollowRedirects = false
                connectTimeout = CONNECT_TIMEOUT_MS
                readTimeout = READ_TIMEOUT_MS
                setRequestProperty("Accept-Encoding", "identity")
                for ((key, value) in requestHeaders) {
                    if (key.isBlank() || value.isBlank()) continue
                    runCatching { setRequestProperty(key, value) }
                }
                if (!range.isNullOrBlank()) setRequestProperty("Range", range)
            }
            val code: Int
            val responseHeaders: Map<String, List<String>>
            try {
                code = connection.responseCode
                responseHeaders = connection.headerFields.orEmpty()
            } catch (error: IOException) {
                runCatching { connection.disconnect() }
                throw error
            }
            if (code in 300..399 && code != 304) {
                val location = responseHeaders.entries
                    .firstOrNull { it.key?.equals("Location", ignoreCase = true) == true }
                    ?.value?.firstOrNull()
                runCatching { connection.disconnect() }
                if (location.isNullOrBlank()) {
                    throw IOException("Apple redirect missing Location (HTTP $code)")
                }
                if (redirects >= MAX_REDIRECTS) {
                    throw IOException("Too many Apple redirects")
                }
                val next = runCatching { validated.resolve(location.trim()).toString() }.getOrNull()
                    ?: throw IOException("Invalid Apple redirect location")
                AppleHostPolicy.requireAllowed(next)
                current = next
                redirects++
                continue
            }
            val contentType = connection.contentType.orEmpty()
            val encoding = connection.contentEncoding.orEmpty()
            val stream: InputStream? = if (code in 200..299) {
                connection.inputStream
            } else {
                connection.errorStream
            }
            val body = try {
                if (stream == null) {
                    ByteArray(0)
                } else {
                    val wrapped = if (encoding.contains("gzip", ignoreCase = true)) {
                        GZIPInputStream(stream)
                    } else {
                        stream
                    }
                    readLimitedBytes(wrapped, maxBytes)
                }
            } finally {
                runCatching { stream?.close() }
                runCatching { connection.disconnect() }
            }
            return AppleHttpResponse(code, body, contentType)
        }
    }
}

internal fun readLimitedBytes(input: InputStream, maxBytes: Int): ByteArray {
    input.use { stream ->
        val out = ByteArrayOutputStream()
        val buffer = ByteArray(16 * 1024)
        var total = 0
        while (true) {
            val read = stream.read(buffer)
            if (read < 0) break
            if (read == 0) continue
            total += read
            if (total > maxBytes) {
                throw IOException("response too large")
            }
            out.write(buffer, 0, read)
        }
        return out.toByteArray()
    }
}

@UnstableApi
internal class AppleDrmCallback(
    private val adamId: String,
    private val pssh: String,
    private val isLibrary: Boolean,
    /** Non-sensitive request headers from the extension's key_request_properties. */
    private val keyRequestProperties: Map<String, String>,
    private val defaultUserAgent: String = APPLE_WEB_UA,
) : MediaDrmCallback {

    private fun headerValue(name: String): String {
        for ((key, value) in keyRequestProperties) {
            if (key.equals(name, ignoreCase = true) && value.isNotBlank()) return value.trim()
        }
        return ""
    }

    private fun mediaUserToken(): String {
        val direct = headerValue("media-user-token")
        val parsedDirect = extractToken(direct)
        if (parsedDirect.isNotBlank()) return parsedDirect
        val xApple = headerValue("X-Apple-Music-User-Token")
        val parsedXApple = extractToken(xApple)
        if (parsedXApple.isNotBlank()) return parsedXApple
        val cookie = headerValue("Cookie")
        val parsedCookie = extractToken(cookie)
        if (parsedCookie.isNotBlank()) return parsedCookie
        return ""
    }

    /** Non-sensitive token diagnostics; never include token values in logs. */
    private fun tokenShape(token: String): String {
        if (token.isBlank()) return "missing"
        val valid = token.all { ch ->
            ch.isLetterOrDigit() ||
                ch == '+' ||
                ch == '/' ||
                ch == '=' ||
                ch == '_' ||
                ch == '-' ||
                ch == '.'
        }
        val padding = token.length - token.trimEnd('=').length
        return "len=${token.length} valid=$valid padding=$padding"
    }

    private fun licenseEndpoint(): String {
        val configured = headerValue("licenseEndpoint")
        if (configured.isBlank()) return LICENSE_ENDPOINT
        val uri = runCatching { URI(configured.trim()) }.getOrNull() ?: return LICENSE_ENDPOINT
        val allowed = uri.scheme.equals("https", ignoreCase = true) &&
            uri.userInfo.isNullOrEmpty() &&
            (uri.port == -1 || uri.port == 443) &&
            AppleHostPolicy.isAppleHost(uri.host)
        return if (allowed) configured.trim() else LICENSE_ENDPOINT
    }

    private fun normalizeToken(raw: String): String {
        val text = raw.trim()
        if (text.isEmpty()) return ""
        // Apple Web Music User Tokens use the "0." prefix and can include
        // base64 characters plus trailing "=" padding.
        val pattern = Regex("^[A-Za-z0-9+/=_.-]+$")
        fun valid(value: String): Boolean =
            value.length in 16..20000 && pattern.matches(value)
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
        val spaced = text.replace(' ', '+')
        if (valid(spaced)) return spaced
        val compact = text.filterNot { it.isWhitespace() }
        if (valid(compact)) return compact
        return ""
    }

    private fun extractToken(raw: String): String {
        val text = raw.trim()
        if (text.isEmpty()) return ""
        val parts = text.split(';')
        for (part in parts) {
            val index = part.indexOf('=')
            if (index <= 0) continue
            val key = part.substring(0, index).trim()
            if (key == "media-user-token") {
                return normalizeToken(part.substring(index + 1))
            }
        }
        if (text.contains(';')) return ""
        // A direct header value is the raw Music User Token, which uses the
        // Apple web "0." shape and often has trailing "=" padding. Accept it
        // as-is rather than confusing it with a cookie string.
        return normalizeToken(text)
    }

    override fun executeKeyRequest(uuid: UUID, request: ExoMediaDrm.KeyRequest): ByteArray {
        if (uuid != C.WIDEVINE_UUID) {
            throw failure(uuid, IllegalStateException("Unsupported DRM scheme: $uuid"))
        }
        if (adamId.isBlank() || pssh.isBlank()) {
            throw failure(
                uuid,
                IllegalStateException("Missing Apple license parameters"),
            )
        }
        val mediaToken = mediaUserToken()
        if (mediaToken.isBlank()) {
            AppleDrmLog.w(
                "license blocked adamId=$adamId reason=missing-media-user-token",
            )
            throw failure(
                uuid,
                IllegalStateException("Apple Music session is unavailable."),
            )
        }
        val challenge = android.util.Base64.encodeToString(
            request.data,
            android.util.Base64.NO_WRAP,
        )
        val payload = JSONObject()
            .put("challenge", challenge)
            .put("key-system", KEY_SYSTEM)
            .put("uri", pssh)
            .put("adamId", adamId)
            .put("isLibrary", isLibrary)
            .put("user-initiated", true)
            .toString()
            .toByteArray(Charsets.UTF_8)

        val origin = headerValue("Origin").ifBlank { APPLE_WEB_ORIGIN }
        val referer = headerValue("Referer").ifBlank { "$APPLE_WEB_ORIGIN/" }
        val userAgent = headerValue("User-Agent").ifBlank { defaultUserAgent }
        val authorization = headerValue("Authorization")
        val endpoint = licenseEndpoint()
        val endpointHost = safeHost(endpoint)
        AppleDrmLog.i(
            "license request adamId=$adamId endpointHost=$endpointHost " +
                "token=${tokenShape(mediaToken)} auth=${authorization.isNotBlank()} " +
                "xAppleHeaderToken=${mediaToken.isNotBlank()} renewal=true",
        )

        val connection = try {
            (URL(endpoint).openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                doOutput = true
                instanceFollowRedirects = false
                connectTimeout = 15_000
                readTimeout = 30_000
                setRequestProperty("Accept", "application/json")
                setRequestProperty("Content-Type", "application/json")
                setRequestProperty("Origin", origin)
                setRequestProperty("Referer", referer)
                setRequestProperty("User-Agent", userAgent)
                setRequestProperty("X-Apple-Renewal", "true")
                if (authorization.isNotBlank()) {
                    setRequestProperty("Authorization", authorization)
                }
                if (mediaToken.isNotBlank()) {
                    setRequestProperty("X-Apple-Music-User-Token", mediaToken)
                    setRequestProperty("media-user-token", mediaToken)
                    setRequestProperty("Cookie", "media-user-token=$mediaToken")
                }
            }
        } catch (error: Exception) {
            throw failure(uuid, IllegalStateException("Could not open license request", error))
        }

        val responseCode: Int
        val responseText: String
        try {
            connection.outputStream.use { output ->
                output.write(payload)
                output.flush()
            }
            responseCode = connection.responseCode
            val stream = if (responseCode in 200..299) {
                connection.inputStream
            } else {
                connection.errorStream
            }
            responseText = stream?.let { input ->
                String(readLimitedBytes(input, 4 * 1024 * 1024), Charsets.UTF_8)
            }.orEmpty()
        } catch (error: Exception) {
            throw failure(uuid, IllegalStateException("License request failed", error))
        } finally {
            runCatching { connection.disconnect() }
        }

        val parsed = runCatching { JSONObject(responseText) }.getOrNull()
        if (responseCode !in 200..299) {
            val detail = refusalDetail(parsed)
            val regionUnavailable = isRegionRefusal(parsed, detail)
            val status = if (responseCode == 401 || responseCode == 403) {
                "not authorized (HTTP $responseCode)"
            } else {
                "HTTP $responseCode"
            }
            AppleDrmLog.w(
                "license $status adamId=$adamId regionUnavailable=$regionUnavailable " +
                    "${detail.take(160)}".trim(),
            )
            throw failure(
                uuid,
                AppleDrmRefusalException(
                    "Apple license request $status" +
                        if (detail.isBlank()) "" else ": $detail",
                    regionUnavailable = regionUnavailable,
                ),
            )
        }
        if (parsed == null) {
            throw failure(uuid, IllegalStateException("License response was not valid JSON"))
        }
        val license = jsonText(parsed, "license")
        if (license.isBlank()) {
            val detail = refusalDetail(parsed)
            val regionUnavailable = isRegionRefusal(parsed, detail)
            AppleDrmLog.w(
                "license refused adamId=$adamId regionUnavailable=$regionUnavailable " +
                    "${detail.take(160)}".trim(),
            )
            throw failure(
                uuid,
                AppleDrmRefusalException(
                    "Apple license refused" + if (detail.isBlank()) "" else ": $detail",
                    regionUnavailable = regionUnavailable,
                ),
            )
        }
        val licenseBytes = try {
            android.util.Base64.decode(license, android.util.Base64.DEFAULT)
        } catch (error: Exception) {
            throw failure(uuid, IllegalStateException("License could not be decoded", error))
        }
        if (licenseBytes.isEmpty()) {
            throw failure(uuid, IllegalStateException("License was empty"))
        }
        AppleDrmLog.i("license acquired adamId=$adamId bytes=${licenseBytes.size}")
        return licenseBytes
    }

    override fun executeProvisionRequest(
        uuid: UUID,
        request: ExoMediaDrm.ProvisionRequest,
    ): ByteArray {
        checkProvisionRequest(request)
        AppleDrmLog.w(
            "Widevine provisioning requested endpoint=${safeHost(request.defaultUrl)} " +
                "bytes=${request.data.size}",
        )
        return provisionDelegate.executeProvisionRequest(uuid, request)
    }

    private val provisionDelegate by lazy {
        HttpMediaDrmCallback(
            LICENSE_ENDPOINT,
            DefaultHttpDataSource.Factory()
                .setConnectTimeoutMs(15_000)
                .setReadTimeoutMs(30_000),
        )
    }

    private fun failure(uuid: UUID, cause: Throwable): MediaDrmCallbackException {
        val dataSpec = DataSpec.Builder().setUri(LICENSE_ENDPOINT).build()
        return MediaDrmCallbackException(dataSpec, Uri.EMPTY, emptyMap(), 0L, cause)
    }

    private fun refusalDetail(parsed: JSONObject?): String {
        if (parsed == null) return ""
        return listOf(
            jsonText(parsed, "failureType").let { if (it.isBlank()) "" else "failureType=$it" },
            jsonText(parsed, "status").let { if (it.isBlank()) "" else "status=$it" },
            jsonText(parsed, "customerMessage"),
            jsonText(parsed, "message"),
        ).filter { it.isNotBlank() }.joinToString(" ")
    }

    /**
     * Apple returns failureType 3077 / status -1002 when a track is not
     * licensed for the account's storefront/region. Retrying the same license
     * request can never succeed, so treat it as a permanent refusal.
     */
    private fun isRegionRefusal(parsed: JSONObject?, detail: String): Boolean {
        if (parsed != null) {
            if (jsonText(parsed, "failureType") == "3077") return true
            if (jsonText(parsed, "status") == "-1002") return true
        }
        return detail.contains("no longer available", ignoreCase = true)
    }

    private fun jsonText(obj: JSONObject, name: String): String {
        val value = obj.opt(name) ?: return ""
        if (value == JSONObject.NULL) return ""
        return value.toString().trim()
    }

    private fun safeHost(url: String): String = runCatching {
        URL(url).host.orEmpty()
    }.getOrDefault("")

    companion object {
        const val LICENSE_ENDPOINT =
            "https://play.itunes.apple.com/WebObjects/MZPlay.woa/wa/acquireWebPlaybackLicense"
        const val KEY_SYSTEM = "com.widevine.alpha"
        const val APPLE_WEB_ORIGIN = "https://music.apple.com"
        const val APPLE_WEB_UA =
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) " +
                "Chrome/120.0.0.0 Safari/537.36"

        fun licenseUri(adamId: String, pssh: String, isLibrary: Boolean = false): String =
            "$LICENSE_ENDPOINT?adamId=${UriCompat.encode(adamId)}" +
                "&pssh=${UriCompat.encode(pssh)}" +
                "&library=${if (isLibrary) "1" else "0"}"

        fun parseQuery(uri: String): Map<String, String> {
            val query = uri.substringAfter('?', "")
            if (query.isBlank()) return emptyMap()
            val out = LinkedHashMap<String, String>()
            for (part in query.split('&')) {
                if (part.isBlank()) continue
                val index = part.indexOf('=')
                if (index <= 0) continue
                val key = UriCompat.decode(part.substring(0, index))
                val value = UriCompat.decode(part.substring(index + 1))
                out[key] = value
            }
            return out
        }

        /**
         * Reject the marked failure request returned by WidevineMediaDrm before
         * it reaches the provisioning endpoint.
         */
        fun checkProvisionRequest(request: ExoMediaDrm.ProvisionRequest) {
            val url = request.defaultUrl
            if (url.startsWith(FAILED_PROVISION_PREFIX)) {
                val reason = UriCompat.decode(url.removePrefix(FAILED_PROVISION_PREFIX))
                throw IllegalStateException("Widevine provisioning unavailable: $reason")
            }
        }

        fun hasSecureDecoder(mimeType: String): Boolean = runCatching {
            MediaCodecUtil.getDecoderInfos(
                mimeType,
                /* secure = */ true,
                /* tunneling = */ false,
            ).isNotEmpty()
        }.getOrDefault(false)

        private const val FAILED_PROVISION_PREFIX =
            "ns3-widevine://provision-failed?reason="
    }
}

