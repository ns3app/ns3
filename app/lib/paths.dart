import 'package:flutter/services.dart';

const MethodChannel _paths = MethodChannel('com.music.ns3/paths');

/// Notification permission / channel state on Android.
class NotificationStatus {
  final bool granted;
  final bool enabled;

  const NotificationStatus({required this.granted, required this.enabled});

  bool get ready => granted && enabled;
}

/// App-private files directory provided by MainActivity.
Future<String> filesDir() async {
  final path = await _paths.invokeMethod<String>('filesDir');
  if (path == null) throw StateError('filesDir unavailable');
  return path;
}

/// App-private cache directory provided by MainActivity.
Future<String> cacheDir() async {
  final path = await _paths.invokeMethod<String>('cacheDir');
  if (path == null) throw StateError('cacheDir unavailable');
  return path;
}

/// Shares a PNG file inside `<cacheDir>/shared/` via Android's share sheet.
Future<bool> shareImageFile(String path, {String text = ''}) async {
  try {
    return await _paths.invokeMethod<bool>('shareImage', {
          'path': path,
          'text': text,
        }) ??
        false;
  } catch (_) {
    return false;
  }
}

/// Device / OS / permission snapshot used in startup diagnostics.
Future<Map<String, dynamic>> systemInfo() async {
  try {
    final raw = await _paths.invokeMapMethod<String, dynamic>('systemInfo');
    if (raw != null) return raw;
  } catch (_) {}
  return const {};
}

NotificationStatus _statusFromMap(Map<String, dynamic>? raw) {
  return NotificationStatus(
    granted: raw?['granted'] == true,
    enabled: raw?['enabled'] == true,
  );
}

/// Current notification permission state (used by Settings).
Future<NotificationStatus> notificationStatus() async {
  try {
    final raw = await _paths.invokeMapMethod<String, dynamic>(
      'notificationStatus',
    );
    if (raw != null) return _statusFromMap(raw);
  } catch (_) {}
  return const NotificationStatus(granted: true, enabled: true);
}

/// Ask Android 13+ for the notification permission used by media controls and
/// resolve with the resulting status.
Future<NotificationStatus> requestNotificationPermission() async {
  try {
    final raw = await _paths.invokeMapMethod<String, dynamic>(
      'requestNotificationPermission',
    );
    if (raw != null) return _statusFromMap(raw);
  } catch (_) {}
  return notificationStatus();
}

/// Open the system notification settings for ns3.
Future<void> openNotificationSettings() async {
  try {
    await _paths.invokeMethod<void>('openNotificationSettings');
  } catch (_) {}
}

/// Whether Android battery optimization is disabled for ns3.
Future<bool> isIgnoringBatteryOptimizations() async {
  try {
    return await _paths.invokeMethod<bool>('isIgnoringBatteryOptimizations') ??
        false;
  } catch (_) {
    return false;
  }
}

/// Ask the user to let ns3 run without battery restrictions.
Future<void> requestIgnoreBatteryOptimizations() async {
  try {
    await _paths.invokeMethod<void>('requestIgnoreBatteryOptimizations');
  } catch (_) {}
}

/// Current Android media stream volume (0.0 – 1.0).
Future<double?> getMediaVolume() async {
  try {
    final value = await _paths.invokeMethod<double>('getMediaVolume');
    if (value != null) return value.clamp(0.0, 1.0);
  } catch (_) {}
  return null;
}

/// Set Android media stream volume (0.0 – 1.0).
Future<double?> setMediaVolume(double volume) async {
  try {
    final value = await _paths.invokeMethod<double>('setMediaVolume', {
      'volume': volume.clamp(0.0, 1.0),
    });
    if (value != null) return value.clamp(0.0, 1.0);
  } catch (_) {}
  return null;
}

/// Open the native Android media output switcher (Bluetooth / speaker / cast).
Future<void> openAudioOutput() async {
  try {
    await _paths.invokeMethod<void>('openAudioOutput');
  } catch (_) {}
}

/// Whether permission to read local audio files is granted on Android.
Future<bool> hasAudioPermission() async {
  try {
    return await _paths.invokeMethod<bool>('audioPermissionStatus') ?? false;
  } catch (_) {
    return false;
  }
}

/// Request permission to read local audio files (`READ_MEDIA_AUDIO` / storage).
Future<bool> requestAudioPermission() async {
  try {
    return await _paths.invokeMethod<bool>('requestAudioPermission') ?? false;
  } catch (_) {
    return false;
  }
}

/// Query local audio files from Android MediaStore (returns track maps).
Future<List<Map<String, dynamic>>> listDeviceAudio() async {
  try {
    final raw = await _paths.invokeListMethod<dynamic>('listDeviceAudio');
    if (raw == null) return const [];
    return raw
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList(growable: false);
  } catch (_) {
    return const [];
  }
}

/// Broadcast Android's audio effect control session intent so system EQ apps
/// (Wavelet, Poweramp EQ, SoundAssistant) can attach to the active AudioTrack.
Future<void> broadcastAudioEffectSession({
  required int sessionId,
  required bool open,
}) async {
  if (sessionId <= 0) return;
  try {
    await _paths.invokeMethod<void>('broadcastAudioEffectSession', {
      'sessionId': sessionId,
      'open': open,
    });
  } catch (_) {}
}

/// Opens the system image picker and returns the selected image bytes (capped
/// at 20 MB on the native side), or `null` when cancelled or unavailable.
Future<Uint8List?> pickImageBytes() async {
  try {
    return await _paths.invokeMethod<Uint8List>('pickProfileImage');
  } catch (_) {
    return null;
  }
}

/// Opens an `http://` or `https://` URL in the user's browser.
Future<bool> openExternalUrl(String url) async {
  try {
    return await _paths.invokeMethod<bool>('openExternalUrl', {'url': url}) ??
        false;
  } catch (_) {
    return false;
  }
}
