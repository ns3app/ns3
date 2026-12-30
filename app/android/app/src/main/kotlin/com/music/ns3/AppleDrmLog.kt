package com.music.ns3

import android.util.Log

/** Minimal native logger bridged to the Dart AppLog after MainActivity starts. */
internal object AppleDrmLog {
    private const val TAG = "AppleDrm"

    @Volatile
    var sink: ((String, String) -> Unit)? = null

    fun d(message: String) {
        Log.d(TAG, message)
        emit("debug", message)
    }

    fun i(message: String) {
        Log.i(TAG, message)
        emit("info", message)
    }

    fun w(message: String) {
        Log.w(TAG, message)
        emit("warn", message)
    }

    fun e(message: String) {
        Log.e(TAG, message)
        emit("error", message)
    }

    private fun emit(level: String, message: String) {
        runCatching { sink?.invoke(level, message) }
    }
}

internal fun Throwable.firstLine(): String =
    (message ?: javaClass.simpleName).lineSequence().firstOrNull().orEmpty().take(200)
