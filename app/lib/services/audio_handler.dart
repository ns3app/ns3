import 'package:audio_service/audio_service.dart';
import 'package:just_audio/just_audio.dart' show LoopMode;

import 'app_log.dart';
import 'player_controller.dart';

/// Global audio handler bound to the Android media session / notification.
late Ns3AudioHandler audioHandler;

/// Bridges [PlayerController] with the system media session so the media
/// notification, lock-screen controls, queue jumps and Bluetooth buttons work.
class Ns3AudioHandler extends BaseAudioHandler with QueueHandler, SeekHandler {
  PlayerController get _controller => PlayerController.instance;

  @override
  Future<void> play() => _run('play', _controller.play);

  @override
  Future<void> pause() => _run('pause', _controller.pause);

  @override
  Future<void> stop() async {
    AppLog.instance.info('audio', 'media action: stop');
    await _run('stop', _controller.stop);
    await super.stop();
  }

  @override
  Future<void> skipToNext() => _run('next', _controller.next);

  @override
  Future<void> skipToPrevious() => _run('previous', _controller.previous);

  @override
  Future<void> skipToQueueItem(int index) =>
      _run('skipToQueueItem $index', () => _controller.jumpToQueueIndex(index));

  @override
  Future<void> setShuffleMode(AudioServiceShuffleMode shuffleMode) => _run(
        'setShuffleMode ${shuffleMode.name}',
        () async {
          _controller.setShuffle(shuffleMode != AudioServiceShuffleMode.none);
        },
      );

  @override
  Future<void> setRepeatMode(AudioServiceRepeatMode repeatMode) => _run(
        'setRepeatMode ${repeatMode.name}',
        () async {
          final mode = switch (repeatMode) {
            AudioServiceRepeatMode.one => LoopMode.one,
            AudioServiceRepeatMode.all ||
            AudioServiceRepeatMode.group =>
              LoopMode.all,
            AudioServiceRepeatMode.none => LoopMode.off,
          };
          _controller.setLoopMode(mode);
        },
      );

  @override
  Future<void> seek(Duration position) => _run(
        'seek ${position.inMilliseconds}ms',
        () => _controller.seek(position),
      );

  @override
  Future<dynamic> customAction(
    String name, [
    Map<String, dynamic>? extras,
  ]) async {
    switch (name) {
      case 'cycle_mode':
        await _run('cycle_mode', () async {
          _controller.cycleNotificationPlaybackMode();
        });
        break;
      case 'toggle_like':
        await _run('toggle_like', _controller.toggleLikeCurrent);
        break;
      default:
        return super.customAction(name, extras);
    }
  }

  Future<void> _run(String label, Future<void> Function() action) async {
    AppLog.instance.info('audio', 'media action: $label');
    try {
      await action();
    } catch (error, stack) {
      AppLog.instance.error(
        'audio',
        'media action "$label" failed',
        error,
        stack,
      );
    }
  }

  /// Called by [PlayerController] whenever playback state changes.
  void publishPlaybackState(PlaybackState state) {
    playbackState.add(state);
  }
}
