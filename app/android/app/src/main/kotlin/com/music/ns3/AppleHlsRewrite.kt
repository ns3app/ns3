package com.music.ns3

import java.net.URI

/**
 * In-memory rewriting of an Apple Music media playlist:
 * - absolutize relative segment / EXT-X-MAP URIs
 * - split intro (default key) and main (rotated key) playlists
 * - patch init-segment tenc default_KID values
 *
 * Nothing here writes to disk. The rewritten playlists and patched init bytes
 * are served through an in-memory Media3 DataSource.
 */
internal object AppleHlsRewrite {
    private val ABSOLUTE = Regex("^[a-zA-Z][a-zA-Z0-9+.-]*:")
    private val URI_ATTR = Regex("URI=\"([^\"]+)\"")

    fun rewrite(content: String, playlistUrl: String): String {
        val base = runCatching { URI(playlistUrl) }.getOrNull() ?: return content
        val separator = if (content.contains("\r\n")) "\r\n" else "\n"
        val endsWithNewline = content.endsWith("\n")
        var lines = content.split("\r\n", "\n")
        if (endsWithNewline && lines.isNotEmpty() && lines.last().isEmpty()) {
            lines = lines.dropLast(1)
        }

        val out = StringBuilder(content.length)
        var first = true
        lines.forEach { line ->
            val rewritten = when {
                line.isBlank() -> line
                !line.startsWith("#") -> absolutize(line, base)
                line.startsWith("#EXT-X-MAP") -> absolutizeAttr(line, base)
                else -> line
            }
            if (!first) out.append(separator)
            out.append(rewritten)
            first = false
        }
        if (endsWithNewline) out.append(separator)
        return out.toString()
    }

    data class Split(val intro: String?, val main: String)

    fun splitAtSecondKeyBlock(content: String): Split {
        val separator = if (content.contains("\r\n")) "\r\n" else "\n"
        val endsWithNewline = content.endsWith("\n")
        var lines = content.split("\r\n", "\n")
        if (endsWithNewline && lines.isNotEmpty() && lines.last().isEmpty()) {
            lines = lines.dropLast(1)
        }
        lines = lines.filterIndexed { index, line ->
            !(line.startsWith("#EXT-X-ENDLIST") && index == lines.lastIndex)
        }

        val blockStarts = lines.indices.filter { i ->
            lines[i].startsWith("#EXT-X-KEY") &&
                (i == 0 || !lines[i - 1].startsWith("#EXT-X-KEY"))
        }
        val cut = blockStarts.getOrNull(1) ?: return Split(null, content)

        val headerEnd = blockStarts.first()
        val header = lines.subList(0, headerEnd)
        val mapLines =
            lines.subList(headerEnd, cut).filter { it.startsWith("#EXT-X-MAP") }
        fun join(parts: List<String>): String =
            (parts + "#EXT-X-ENDLIST").joinToString(separator) +
                if (endsWithNewline) separator else ""

        val intro = join(header + lines.subList(headerEnd, cut))
        val main = join(header + mapLines + lines.subList(cut, lines.size))
        return Split(intro, main)
    }

    fun patchInitSegmentKids(init: ByteArray, kids: List<ByteArray>): ByteArray {
        if (kids.isEmpty() || kids.any { it.size != 16 }) return init
        val out = init.copyOf()
        val marker = "tenc".toByteArray(Charsets.US_ASCII)
        var i = 0
        var seen = 0
        while (i <= out.size - marker.size) {
            if (matchesAt(out, i, marker)) {
                val kidAt = i + marker.size + 8
                if (kidAt >= 0 && kidAt + 16 <= out.size) {
                    kids[minOf(seen, kids.lastIndex)].copyInto(out, kidAt)
                }
                seen++
                i += marker.size
            } else {
                i++
            }
        }
        return out
    }

    private fun matchesAt(data: ByteArray, at: Int, pattern: ByteArray): Boolean {
        if (at + pattern.size > data.size) return false
        for (j in pattern.indices) {
            if (data[at + j] != pattern[j]) return false
        }
        return true
    }

    private fun absolutizeAttr(line: String, base: URI): String =
        URI_ATTR.replace(line) { match ->
            val value = match.groupValues[1]
            if (ABSOLUTE.containsMatchIn(value)) {
                match.value
            } else {
                "URI=\"${absolutize(value, base)}\""
            }
        }

    private fun absolutize(value: String, base: URI): String {
        if (ABSOLUTE.containsMatchIn(value)) return value
        return runCatching { base.resolve(value.trim()).toString() }.getOrDefault(value)
    }

    /** Rewrite every EXT-X-MAP line to point at the virtual in-memory init URI. */
    fun replaceMapUri(content: String, newUri: String): String {
        val separator = if (content.contains("\r\n")) "\r\n" else "\n"
        val endsWithNewline = content.endsWith("\n")
        var lines = content.split("\r\n", "\n")
        if (endsWithNewline && lines.isNotEmpty() && lines.last().isEmpty()) {
            lines = lines.dropLast(1)
        }
        val out = lines.joinToString(separator) { line ->
            if (line.startsWith("#EXT-X-MAP")) {
                "#EXT-X-MAP:URI=\"$newUri\""
            } else {
                line
            }
        }
        return out + if (endsWithNewline) separator else ""
    }
}
