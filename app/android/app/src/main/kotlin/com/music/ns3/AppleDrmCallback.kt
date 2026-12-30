package com.music.ns3

import android.net.Uri
import androidx.media3.common.C
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.DefaultHttpDataSource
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
import java.net.URL
import java.net.URLDecoder
import java.net.URLEncoder
import java.util.UUID
import java.util.zip.GZIPInputStream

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

/** Small HttpURLConnection wrapper used only for non-DRM HLS/init fetches. */
internal object AppleHttp {
    private const val CONNECT_TIMEOUT_MS = 15_000
    private const val READ_TIMEOUT_MS = 30_000
    private const val MAX_TEXT_BYTES = 16 * 1024 * 1024
    private const val MAX_BINARY_BYTES = 32 * 1024 * 1024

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

    private fun get(
        initialUrl: String,
        headers: Map<String, String>,
        range: String?,
        maxBytes: Int,
    ): AppleHttpResponse {
        var current = initialUrl
        var redirects = 0
        while (true) {
            val connection = (URL(current).openConnection() as HttpURLConnection).apply {
                requestMethod = "GET"
                instanceFollowRedirects = false
                connectTimeout = CONNECT_TIMEOUT_MS
                readTimeout = READ_TIMEOUT_MS
                setRequestProperty("Accept-Encoding", "identity")
                for ((key, value) in headers) {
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
                    .firstOrNull { it.key.equals("Location", ignoreCase = true) }
                    ?.value?.firstOrNull()
                runCatching { connection.disconnect() }
                if (!location.isNullOrBlank() && redirects < 5) {
                    current = URL(URL(current), location).toString()
                    redirects++
                    continue
                }
                return AppleHttpResponse(code, ByteArray(0), "")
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
        val cookie = headerValue("Cookie")
        val parsedCookie = extractToken(cookie)
        if (parsedCookie.isNotBlank()) return parsedCookie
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
                return part.substring(index + 1).trim()
            }
        }
        return if (!text.contains('=') && !text.contains(';')) text else ""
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

        val connection = try {
            (URL(LICENSE_ENDPOINT).openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                doOutput = true
                instanceFollowRedirects = false
                connectTimeout = 15_000
                readTimeout = 30_000
                setRequestProperty("Content-Type", "application/json; charset=utf-8")
                setRequestProperty("Origin", origin)
                setRequestProperty("Referer", referer)
                setRequestProperty("User-Agent", userAgent)
                if (authorization.isNotBlank()) {
                    setRequestProperty("Authorization", authorization)
                }
                if (mediaToken.isNotBlank()) {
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
            val status = if (responseCode == 401 || responseCode == 403) {
                "not authorized (HTTP $responseCode)"
            } else {
                "HTTP $responseCode"
            }
            AppleDrmLog.w(
                "license $status adamId=$adamId ${detail.take(160)}".trim(),
            )
            throw failure(
                uuid,
                IllegalStateException(
                    "Apple license request $status" +
                        if (detail.isBlank()) "" else ": $detail",
                ),
            )
        }
        if (parsed == null) {
            throw failure(uuid, IllegalStateException("License response was not valid JSON"))
        }
        val license = jsonText(parsed, "license")
        if (license.isBlank()) {
            val detail = refusalDetail(parsed)
            AppleDrmLog.w("license refused adamId=$adamId ${detail.take(160)}".trim())
            throw failure(
                uuid,
                IllegalStateException(
                    "Apple license refused" + if (detail.isBlank()) "" else ": $detail",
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
            jsonText(parsed, "failureType"),
            jsonText(parsed, "customerMessage"),
        ).filter { it.isNotBlank() }.joinToString(" ")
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

