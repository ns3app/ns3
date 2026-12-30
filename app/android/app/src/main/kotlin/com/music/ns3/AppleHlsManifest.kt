package com.music.ns3

/**
 * Apple Music HLS master/media playlist parsing.
 *
 * Media playlists carry FairPlay / PlayReady / Widevine triple SAMPLE-AES keys.
 * Android only needs the Widevine PSSH (the key URI itself is a data URI).
 */
internal object AppleHlsManifest {
    val AUDIO_GROUPS = listOf(
        "audio-stereo-256",
        "audio-stereo-128",
        "audio-HE-stereo-64",
        "audio-stereo-256-binaural",
        "audio-stereo-128-binaural",
        "audio-HE-stereo-64-binaural",
    )

    private val VARIANT_REGEX =
        Regex("""#EXT-X-STREAM-INF:([^\n]*)\r?\n([^\r\n#]+)""")
    private val AUDIO_REGEX = Regex("""AUDIO="([^"]+)"""")
    private val BANDWIDTH_REGEX = Regex("""BANDWIDTH=(\d+)""")

    private val WIDEVINE_KEY_REGEX = Regex(
        """#EXT-X-KEY:METHOD=SAMPLE-AES,URI="([^"]+)",KEYFORMAT="urn:uuid:edef8ba9-79d6-4ace-a3c8-27dcd51d21ed"""",
    )

    private const val WIDEVINE_DEFAULT_KEY_URI =
        "data:text/plain;base64,AAAAOHBzc2gAAAAA7e+LqXnWSs6jyCfc1R0h7QAAABgSEAAAAAAAAAAAczEvZTEgICBI88aJmwY="

    fun defaultWidevineKeyUri(): String = WIDEVINE_DEFAULT_KEY_URI

    data class Variant(val group: String, val uri: String, val bitrateKbps: Int)

    fun variants(master: String): List<Variant> =
        VARIANT_REGEX.findAll(master).mapNotNull { match ->
            val attrs = match.groupValues[1]
            val uri = match.groupValues[2].trim()
            val bandwidth =
                BANDWIDTH_REGEX.find(attrs)?.groupValues?.getOrNull(1)?.toIntOrNull() ?: 0
            // Simplified /v1/play/assets masters sometimes omit AUDIO="..." and
            // EXT-X-MEDIA; infer the tier from bandwidth instead.
            val group =
                AUDIO_REGEX.find(attrs)?.groupValues?.getOrNull(1)
                    ?: groupForBandwidth(bandwidth)
            if (group in AUDIO_GROUPS) Variant(group, uri, bandwidth / 1000) else null
        }.toList()

    private fun groupForBandwidth(bandwidth: Int): String = when {
        bandwidth >= 200_000 -> "audio-stereo-256"
        bandwidth >= 100_000 -> "audio-stereo-128"
        else -> "audio-HE-stereo-64"
    }

    fun preferred(master: String): Variant? =
        variants(master).minByOrNull { AUDIO_GROUPS.indexOf(it.group) }

    /** Extract first Widevine key_id (16 bytes) from a data URI PSSH box. */
    fun widevineKeyId(psshUri: String): ByteArray? {
        val base64 = psshUri.substringAfter("base64,", "")
        if (base64.isBlank()) return null
        val box = decodeBase64(base64) ?: return null
        if (box.size < 28) return null
        val payload = box.copyOfRange(28, box.size)
        // protobuf: field 2 (key_id), wire type 2 -> 0x12 0x10 + 16 bytes
        var i = 0
        while (i + 18 <= payload.size) {
            if (payload[i] == 0x12.toByte() && payload[i + 1] == 0x10.toByte()) {
                return payload.copyOfRange(i + 2, i + 18)
            }
            i++
        }
        return null
    }

    /** Lenient base64 decoder: ignores whitespace, stops at '=', tolerates missing padding. */
    fun decodeBase64(value: String): ByteArray? {
        val out = java.io.ByteArrayOutputStream(value.length * 3 / 4 + 3)
        var buffer = 0
        var bits = 0
        for (ch in value) {
            if (ch == '=') break
            val v = when (ch) {
                in 'A'..'Z' -> ch - 'A'
                in 'a'..'z' -> ch - 'a' + 26
                in '0'..'9' -> ch - '0' + 52
                '+' -> 62
                '/' -> 63
                ' ', '\n', '\r', '\t' -> continue
                else -> return null
            }
            buffer = (buffer shl 6) or v
            bits += 6
            if (bits >= 8) {
                bits -= 8
                out.write((buffer shr bits) and 0xFF)
            }
        }
        return out.toByteArray()
    }

    fun widevinePssh(mediaPlaylist: String): String? {
        val keys = widevineKeyUris(mediaPlaylist)
        return keys.firstOrNull { it != WIDEVINE_DEFAULT_KEY_URI } ?: keys.lastOrNull()
    }

    fun widevineKeyUris(mediaPlaylist: String): List<String> =
        WIDEVINE_KEY_REGEX.findAll(mediaPlaylist)
            .map { it.groupValues[1] }
            .filter { it.isNotBlank() }
            .distinct()
            .toList()
}
