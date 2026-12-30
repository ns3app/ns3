package com.music.ns3

import android.os.PersistableBundle
import androidx.media3.common.util.UnstableApi
import androidx.media3.decoder.CryptoConfig
import androidx.media3.exoplayer.analytics.PlayerId
import androidx.media3.exoplayer.drm.ExoMediaDrm
import androidx.media3.exoplayer.drm.FrameworkMediaDrm
import java.util.UUID

/**
 * Widevine [ExoMediaDrm] wrapper tuned for Apple Music full-track playback on
 * Android devices:
 *
 * 1. Prefer a secure decoder when the device has one (L1 clear samples must go
 *    to a secure decoder or Media3 may report ERROR_DRM_NO_LICENSE / 4003).
 * 2. If L1 provisioning is unavailable on this device, retry with L3 before
 *    any session has been opened. Audio only needs L3.
 * 3. Never let a provisioning failure escape from a Media3 handler callback:
 *    return a marked ProvisionRequest instead, which the DRM callback rejects
 *    in [AppleDrmCallback.checkProvisionRequest] as a normal playback error.
 */
@UnstableApi
internal class WidevineMediaDrm(
    private val uuid: UUID,
    private val newDrm: (UUID) -> ExoMediaDrm = { FrameworkMediaDrm.newInstance(it) },
    private val secureDecoderAvailable: (String) -> Boolean = AppleDrmCallback::hasSecureDecoder,
    private val configure: (ExoMediaDrm) -> Unit = {},
) : ExoMediaDrm {
    private var delegate: ExoMediaDrm
    private var forcedL3 = false
    private var openSessions = 0
    private var referenceCount = 1
    private var logged = false

    private var eventListener: ExoMediaDrm.OnEventListener? = null
    private var keyStatusListener: ExoMediaDrm.OnKeyStatusChangeListener? = null
    private var expirationListener: ExoMediaDrm.OnExpirationUpdateListener? = null
    private val stringProperties = LinkedHashMap<String, String>()
    private val byteProperties = LinkedHashMap<String, ByteArray>()

    init {
        val l3 = if (!l1Unusable) {
            null
        } else {
            runCatching { create(l3 = true) }
                .onFailure { AppleDrmLog.w("force L3 failed, using default level: ${it.firstLine()}") }
                .getOrNull()
        }
        forcedL3 = l3 != null
        delegate = l3 ?: create(l3 = false)
    }

    val isForcedL3: Boolean
        @Synchronized get() = forcedL3

    private fun create(l3: Boolean): ExoMediaDrm {
        val drm = newDrm(uuid)
        try {
            if (l3) drm.setPropertyString(SECURITY_LEVEL, LEVEL_L3)
            configure(drm)
        } catch (error: Exception) {
            drm.release()
            throw error
        }
        return drm
    }

    @Synchronized
    override fun getProvisionRequest(): ExoMediaDrm.ProvisionRequest {
        val failure = try {
            return delegate.getProvisionRequest()
        } catch (error: Exception) {
            error
        }
        AppleDrmLog.w("provision request failed level=${levelName()}: ${failure.firstLine()}")
        if (fallBackToL3("provision request failed")) {
            try {
                return delegate.getProvisionRequest()
            } catch (error: Exception) {
                AppleDrmLog.w("provision request still failed after L3: ${error.firstLine()}")
                return failedRequest(error)
            }
        }
        return failedRequest(failure)
    }

    @Synchronized
    override fun provideProvisionResponse(response: ByteArray) {
        try {
            delegate.provideProvisionResponse(response)
        } catch (error: Exception) {
            AppleDrmLog.w("provision response failed level=${levelName()}: ${error.firstLine()}")
            fallBackToL3("provision response failed")
            throw error
        }
    }

    private fun fallBackToL3(reason: String): Boolean {
        if (forcedL3 || openSessions > 0) return false
        val replacement = try {
            create(l3 = true)
        } catch (error: Exception) {
            AppleDrmLog.w("$reason; forcing L3 also failed: ${error.firstLine()}")
            return false
        }
        l1Unusable = true
        val previous = delegate
        delegate = replacement
        forcedL3 = true
        installListeners(replacement)
        for ((name, value) in stringProperties) runCatching { replacement.setPropertyString(name, value) }
        for ((name, value) in byteProperties) runCatching { replacement.setPropertyByteArray(name, value) }
        runCatching { previous.release() }
        AppleDrmLog.w("$reason; Widevine fell back to L3 (${levelName()})")
        return true
    }

    private fun failedRequest(error: Exception): ExoMediaDrm.ProvisionRequest =
        ExoMediaDrm.ProvisionRequest(
            ByteArray(0),
            FAILED_PROVISION_PREFIX + UriCompat.encode(error.firstLine()),
        )

    private fun levelName(): String =
        runCatching { delegate.getPropertyString(SECURITY_LEVEL) }.getOrNull() ?: "?"

    @Synchronized
    override fun requiresSecureDecoder(sessionId: ByteArray, mimeType: String): Boolean {
        val cdmWants = runCatching {
            delegate.requiresSecureDecoder(sessionId, mimeType)
        }.getOrDefault(false)
        // L3 sessions keep samples in normal memory; a secure decoder cannot be used.
        val secureAvailable = !forcedL3 && secureDecoderAvailable(mimeType)
        val wanted = cdmWants || secureAvailable
        if (!logged) {
            logged = true
            AppleDrmLog.i(
                "decoder choice mime=$mimeType cdmWantsSecure=$cdmWants " +
                    "deviceHasSecure=$secureAvailable level=${levelName()}" +
                    (if (forcedL3) " (L3 fallback)" else "") +
                    " selectedSecure=$wanted",
            )
        }
        return wanted
    }

    @Synchronized
    override fun setOnEventListener(listener: ExoMediaDrm.OnEventListener?) {
        eventListener = listener
        installListeners(delegate)
    }

    @Synchronized
    override fun setOnKeyStatusChangeListener(listener: ExoMediaDrm.OnKeyStatusChangeListener?) {
        keyStatusListener = listener
        installListeners(delegate)
    }

    @Synchronized
    override fun setOnExpirationUpdateListener(listener: ExoMediaDrm.OnExpirationUpdateListener?) {
        expirationListener = listener
        installListeners(delegate)
    }

    private fun installListeners(drm: ExoMediaDrm) {
        drm.setOnEventListener(
            eventListener?.let { listener ->
                ExoMediaDrm.OnEventListener { _, sessionId, event, extra, data ->
                    listener.onEvent(this, sessionId, event, extra, data)
                }
            },
        )
        drm.setOnKeyStatusChangeListener(
            keyStatusListener?.let { listener ->
                ExoMediaDrm.OnKeyStatusChangeListener { _, sessionId, keys, hasNewUsableKey ->
                    listener.onKeyStatusChange(this, sessionId, keys, hasNewUsableKey)
                }
            },
        )
        drm.setOnExpirationUpdateListener(
            expirationListener?.let { listener ->
                ExoMediaDrm.OnExpirationUpdateListener { _, sessionId, expirationTimeMs ->
                    listener.onExpirationUpdate(this, sessionId, expirationTimeMs)
                }
            },
        )
    }

    @Synchronized
    override fun openSession(): ByteArray {
        val sessionId = delegate.openSession()
        openSessions++
        return sessionId
    }

    @Synchronized
    override fun closeSession(sessionId: ByteArray) {
        try {
            delegate.closeSession(sessionId)
        } finally {
            if (openSessions > 0) openSessions--
        }
    }

    @Synchronized
    override fun setPlayerIdForSession(sessionId: ByteArray, playerId: PlayerId) =
        delegate.setPlayerIdForSession(sessionId, playerId)

    @Synchronized
    override fun getKeyRequest(
        scope: ByteArray,
        schemeDatas: List<androidx.media3.common.DrmInitData.SchemeData>?,
        keyType: Int,
        optionalParameters: HashMap<String, String>?,
    ): ExoMediaDrm.KeyRequest =
        delegate.getKeyRequest(scope, schemeDatas, keyType, optionalParameters)

    @Synchronized
    override fun provideKeyResponse(scope: ByteArray, response: ByteArray): ByteArray? =
        delegate.provideKeyResponse(scope, response)

    @Synchronized
    override fun queryKeyStatus(sessionId: ByteArray): Map<String, String> =
        delegate.queryKeyStatus(sessionId)

    @Synchronized
    override fun acquire() {
        check(referenceCount > 0)
        referenceCount++
    }

    @Synchronized
    override fun release() {
        if (--referenceCount == 0) delegate.release()
    }

    @Synchronized
    override fun restoreKeys(sessionId: ByteArray, keySetId: ByteArray) =
        delegate.restoreKeys(sessionId, keySetId)

    @Synchronized
    override fun removeOfflineLicense(keySetId: ByteArray) =
        delegate.removeOfflineLicense(keySetId)

    @Synchronized
    override fun getOfflineLicenseKeySetIds(): List<ByteArray> =
        delegate.offlineLicenseKeySetIds

    @Synchronized
    override fun getMetrics(): PersistableBundle? = delegate.metrics

    @Synchronized
    override fun getPropertyString(propertyName: String): String =
        delegate.getPropertyString(propertyName)

    @Synchronized
    override fun getPropertyByteArray(propertyName: String): ByteArray =
        delegate.getPropertyByteArray(propertyName)

    @Synchronized
    override fun setPropertyString(propertyName: String, value: String) {
        delegate.setPropertyString(propertyName, value)
        if (propertyName != SECURITY_LEVEL) stringProperties[propertyName] = value
    }

    @Synchronized
    override fun setPropertyByteArray(propertyName: String, value: ByteArray) {
        delegate.setPropertyByteArray(propertyName, value)
        byteProperties[propertyName] = value
    }

    @Synchronized
    override fun createCryptoConfig(sessionId: ByteArray): CryptoConfig =
        delegate.createCryptoConfig(sessionId)

    @Synchronized
    override fun getCryptoType(): Int = delegate.cryptoType

    companion object {
        private const val SECURITY_LEVEL = "securityLevel"
        private const val LEVEL_L3 = "L3"
        private const val FAILED_PROVISION_PREFIX =
            "ns3-widevine://provision-failed?reason="

        /** The device's L1 provisioning failed; new CDMs in this process start at L3. */
        @Volatile
        internal var l1Unusable = false

        val PROVIDER: ExoMediaDrm.Provider = ExoMediaDrm.Provider { uuid ->
            WidevineMediaDrm(uuid)
        }
    }
}
