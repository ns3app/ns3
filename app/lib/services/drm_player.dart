import 'dart:async';

import 'package:flutter/services.dart';

/// Dart bridge to the native Media3/Widevine player used for Apple Music
/// full-track DRM playback.
///
/// Playback state and license credentials stay in memory; nothing is written
/// to disk. Never log the argument maps passed to [load] because they carry
/// per-track license request properties (auth headers/cookies).
class NativeDrmPlayer {
  NativeDrmPlayer._();

  static final NativeDrmPlayer instance = NativeDrmPlayer._();

  static const MethodChannel _channel = MethodChannel(
    'com.music.ns3/drmPlayer',
  );
  static const EventChannel _eventChannel = EventChannel(
    'com.music.ns3/drmPlayerEvents',
  );

  Stream<Map<String, dynamic>>? _events;

  Stream<Map<String, dynamic>> get events {
    return _events ??= _eventChannel.receiveBroadcastStream().transform(
          StreamTransformer<dynamic, Map<String, dynamic>>.fromHandlers(
            handleData: (data, sink) {
              if (data is Map) {
                sink.add(Map<String, dynamic>.from(data));
              }
            },
            handleError: (error, stackTrace, sink) {
              // Ignore missing-plugin / platform event errors; playback
              // failures are surfaced via the load result or native state.
            },
          ),
        );
  }

  Future<void> load(Map<String, dynamic> args) async {
    final ok = await _channel.invokeMethod<bool>('load', args);
    if (ok != true) {
      throw PlatformException(
        code: 'load_failed',
        message: 'Apple Music playback could not be prepared',
      );
    }
  }

  Future<void> play() => _channel.invokeMethod<void>('play');

  Future<void> pause() => _channel.invokeMethod<void>('pause');

  Future<void> seek(Duration position) {
    return _channel.invokeMethod<void>('seek', {
      'positionMs': position.inMilliseconds,
    });
  }

  Future<void> stop() => _channel.invokeMethod<void>('stop');

  Future<void> setSpeed(double speed) {
    return _channel.invokeMethod<void>('setSpeed', {'speed': speed});
  }

  Future<void> setVolume(double volume) {
    return _channel.invokeMethod<void>('setVolume', {'volume': volume});
  }

  Future<void> release() => _channel.invokeMethod<void>('release');

  Future<Map<String, dynamic>> getState() async {
    final raw = await _channel.invokeMethod<Map<dynamic, dynamic>>('getState');
    if (raw == null) return const <String, dynamic>{};
    return Map<String, dynamic>.from(raw);
  }
}
