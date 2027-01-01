import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:audio_service/audio_service.dart'
    show
        AudioProcessingState,
        AudioServiceRepeatMode,
        AudioServiceShuffleMode,
        MediaAction,
        MediaControl,
        MediaItem,
        PlaybackState;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';

import '../app_messenger.dart';
import '../backend.dart';
import '../models.dart';
import '../paths.dart';
import 'apple_music_auth.dart';
import 'app_log.dart';
import 'artwork_cache.dart';
import 'artwork_palette.dart';
import 'audio_handler.dart';
import 'downloads_manager.dart';
import 'drm_player.dart';
import 'library_store.dart';
import 'listening_rewind.dart';
import 'lyrics_service.dart';
import 'metadata_service.dart';
import 'provider_guard.dart';
import 'song_cache.dart';

/// Immutable throttled playback progress snapshot shared by seekbars,
/// mini player hairline progress, and synced lyrics without full rebuilds.
@immutable
class PlaybackProgress {
  final Duration position;
  final Duration bufferedPosition;
  final Duration duration;

  const PlaybackProgress({
    this.position = Duration.zero,
    this.bufferedPosition = Duration.zero,
    this.duration = Duration.zero,
  });

  double get ratio => duration.inMilliseconds > 0
      ? (position.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0)
      : 0.0;

  double get bufferedRatio => duration.inMilliseconds > 0
      ? (bufferedPosition.inMilliseconds / duration.inMilliseconds).clamp(
          0.0,
          1.0,
        )
      : 0.0;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PlaybackProgress &&
          other.position == position &&
          other.bufferedPosition == bufferedPosition &&
          other.duration == duration;

  @override
  int get hashCode => Object.hash(position, bufferedPosition, duration);
}

/// App-wide player engineered for instant playback, infinite radio queues,
/// parallel caching of current + upcoming songs, and zero-buffer repeats.
class PlayerController extends ChangeNotifier {
  PlayerController._() {
    _player.playerStateStream.listen((state) {
      if (_usingNativeDrm || _nativePreparing) return;
      _onPlayerState(state);
    });
    _player.durationStream.listen((duration) {
      if (_usingNativeDrm || _nativePreparing) return;
      final next = duration ?? Duration.zero;
      if (next > Duration.zero && next != _duration) {
        _duration = next;
        _emitProgress(force: true);
        notifyListeners();
        _publishState();
      }
    });
    _player.positionStream.listen((pos) {
      if (_usingNativeDrm || _nativePreparing) return;
      if (_seekHoldUntilMs > 0) {
        final now = DateTime.now().millisecondsSinceEpoch;
        if (now < _seekHoldUntilMs &&
            (pos - _lastPosition).abs() > const Duration(milliseconds: 400)) {
          return;
        }
        _seekHoldUntilMs = 0;
      }
      _lastPosition = pos;
      _emitProgress();
      _maybeScheduleSessionSave();
    });
    _player.bufferedPositionStream.listen((buf) {
      if (_usingNativeDrm || _nativePreparing) return;
      _lastBuffered = buf;
      _emitProgress();
    });
    _player.playbackEventStream.listen((_) {
      if (_usingNativeDrm || _nativePreparing) return;
      _publishState();
    });
    _player.errorStream.listen((error) {
      if (_usingNativeDrm || _nativePreparing) return;
      _onPlayerError(error);
    });
    _player.androidAudioSessionIdStream.listen((sessionId) {
      if (_usingNativeDrm || _nativePreparing) return;
      _onAudioSessionIdChanged(sessionId);
    });
    try {
      _nativeDrmEventsSub = NativeDrmPlayer.instance.events.listen(
        _onNativeDrmEvent,
        onError: (Object _) {},
      );
    } catch (_) {
      // Native DRM playback is Android-only; leave the just_audio path intact.
    }
  }

  static final PlayerController instance = PlayerController._();

  // Disable just_audio's localhost HTTP proxy for custom headers so Android
  // doesn't block cleartext http://127.0.0.1 with "(0) Source error".
  // Configure fast startup buffering with generous ahead buffer.
  final AudioPlayer _player = AudioPlayer(
    useProxyForRequestHeaders: false,
    audioLoadConfiguration: const AudioLoadConfiguration(
      androidLoadControl: AndroidLoadControl(
        minBufferDuration: Duration(seconds: 15),
        maxBufferDuration: Duration(seconds: 60),
        bufferForPlaybackDuration: Duration(milliseconds: 600),
        bufferForPlaybackAfterRebufferDuration: Duration(milliseconds: 1500),
      ),
    ),
  );
  BackendClient? _backend;

  final List<Track> _queue = [];
  final List<int> _shuffleHistory = [];
  final List<String> _playedHistoryIds = [];
  final Map<String, StreamInfo> _streamCache = {};
  final Map<String, StreamInfo> _latestStreamCache = {};
  final Map<String, LyricsResult> _lyricsCache = {};

  int _index = -1;
  int _lastSkipDirection = 1;
  int _queueEpoch = 0;
  int _radioStartIndex = -1; // -1 means no autoplay section appended yet
  Future<void> _sessionSaveTail = Future<void>.value();
  String _queueContext = 'Now playing';
  bool _shuffle = false;
  LoopMode _loopMode = LoopMode.off;
  bool _loading = false;
  bool _playIntent = false;
  bool _notificationPermissionRequested = false;
  bool _needsReload = false;
  bool _playingFromCache = false;
  bool _playingOffline = false;
  StreamInfo? _lastStreamInfo;
  String? _error;
  Duration _duration = Duration.zero;
  double _speed = 1.0;
  ProcessingState _processing = ProcessingState.idle;
  bool _advancing = false;
  int _loadToken = 0;
  String? _lastStateLog;
  bool? _lastPublishedLiked;
  bool _libraryListenerAttached = false;
  bool _autoplayRecommendations = true;
  bool _loadingRecommendations = false;
  String? _recommendationSeedId;
  bool _explicitQueue = false;

  // Sleep timer state.
  Timer? _sleepTimer;
  DateTime? _sleepDeadline;
  bool _sleepEndOfTrack = false;

  // Throttled immutable progress stream shared across UI surfaces.
  final ValueNotifier<PlaybackProgress> progress =
      ValueNotifier<PlaybackProgress>(const PlaybackProgress());
  final StreamController<PlaybackProgress> _progressController =
      StreamController<PlaybackProgress>.broadcast();
  Duration _lastPosition = Duration.zero;
  Duration _lastBuffered = Duration.zero;
  int _lastProgressEmitMs = 0;
  int _seekHoldUntilMs = 0;

  // Ack guards preventing transient ExoPlayer/just_audio event races from
  // latching _playIntent to false while audio is starting or resuming.
  int _startAckDeadlineMs = 0;
  int _pauseAckDeadlineMs = 0;

  // Native Media3/Widevine player state (Apple Music full-track DRM).
  bool _usingNativeDrm = false;
  bool _nativePreparing = false;
  bool _nativePlaying = false;
  bool _nativePlayWhenReady = false;
  bool _nativeCompletedHandled = false;
  double _volume = 1.0;
  bool _appleAuthRequired = false;
  bool _appleAuthPrompted = false;
  bool _appleAuthBusy = false;
  // Kept alive for the app lifetime so native events keep flowing.
  // ignore: unused_field
  StreamSubscription<Map<String, dynamic>>? _nativeDrmEventsSub;

  // System EQ session & mid-stream recovery state.
  int? _activeAudioSessionId;
  String? _midStreamRetryTrackId;

  // Tracks that failed with an Apple Music region/rights refusal. Used to
  // auto-skip to the next playable queue track without retrying the same item.
  final Set<String> _regionUnavailableKeys = {};
  static const String _regionUnavailableMessage =
      'Track not available in your region';

  // Local session persistence (restores queue + position without auto-playing).
  Timer? _sessionSaveTimer;
  Timer? _listeningFlushTimer;
  int _lastSessionSaveMs = 0;
  String? _pendingRestoreTrackId;
  Duration? _pendingRestorePosition;

  static const Duration _completedEndTolerance = Duration(seconds: 5);
  static const Duration _completedVerifyDelay = Duration(milliseconds: 900);
  static const int _maxAutoSkip = 8;
  static const int _prefetchAheadCount = 3;
  static const int _progressThrottleMs = 80;
  static const int _sessionSaveIntervalMs = 10000;
  static const int _maxPersistedQueue = 60;

  Stream<PlaybackProgress> get progressStream => _progressController.stream;

  AudioPlayer get player => _player;
  Track? get current =>
      (_index >= 0 && _index < _queue.length) ? _queue[_index] : null;
  int get currentIndex => _index;
  int get lastSkipDirection => _lastSkipDirection;
  int get radioStartIndex => _radioStartIndex;
  String get queueContext => _queueContext;
  List<Track> get queue => List.unmodifiable(_queue);
  bool get loading => _loading;
  bool get playing => _playIntent && current != null;
  bool get shuffle => _shuffle;
  LoopMode get loopMode => _loopMode;
  double get speed => _speed;
  bool get explicitQueue => _explicitQueue;
  bool get autoplayRecommendations => _autoplayRecommendations;
  bool get playingFromCache => _playingFromCache;
  bool get playingOffline => _playingOffline;
  bool get usingNativeDrm => _usingNativeDrm;
  bool get appleAuthRequired => _appleAuthRequired;
  bool get appleAuthBusy => _appleAuthBusy;
  double get volume => _volume;
  StreamInfo? get lastStreamInfo => _lastStreamInfo;

  bool get _playerIsPlaying => _usingNativeDrm
      ? (_nativePlaying || _nativePlayWhenReady)
      : _player.playing;

  Duration get _playbackPosition =>
      _usingNativeDrm ? _lastPosition : _player.position;

  bool get sleepEndOfTrack => _sleepEndOfTrack;
  bool get hasSleepTimer => _sleepEndOfTrack || _sleepDeadline != null;
  Duration? get sleepTimerRemaining {
    final deadline = _sleepDeadline;
    if (deadline == null) return null;
    final rem = deadline.difference(DateTime.now());
    return rem.isNegative ? Duration.zero : rem;
  }

  set autoplayRecommendations(bool value) {
    if (_autoplayRecommendations == value) return;
    _autoplayRecommendations = value;
    unawaited(LibraryStore.instance.setAutoplayRecommendations(value));
    notifyListeners();
    if (value) unawaited(_ensureRecommendations());
  }

  String? get error => _error;
  Duration get duration => _duration;
  ProcessingState get processingState => _processing;

  void attach(BackendClient backend) {
    _backend = backend;
    MetadataService.instance.attach(backend);
    if (!_libraryListenerAttached) {
      _libraryListenerAttached = true;
      LibraryStore.instance.addListener(_onLibraryChanged);
    }
    unawaited(SongCacheManager.instance.init());
    unawaited(_restoreSession());
  }

  void _onLibraryChanged() {
    final active = current;
    final liked = active != null && LibraryStore.instance.isLiked(active.id);
    if (_lastPublishedLiked != liked) {
      _publishState();
    }
  }

  void _emitProgress({bool force = false}) {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (!force && nowMs - _lastProgressEmitMs < _progressThrottleMs) return;
    _lastProgressEmitMs = nowMs;
    final trackDurMs = current?.durationMs ?? 0;
    final effectiveDur = _duration.inMilliseconds > 0
        ? _duration
        : (trackDurMs > 0 ? Duration(milliseconds: trackDurMs) : Duration.zero);
    final next = PlaybackProgress(
      position: _lastPosition,
      bufferedPosition: _lastBuffered,
      duration: effectiveDur,
    );
    if (progress.value == next && !force) return;
    progress.value = next;
    if (!_progressController.isClosed) _progressController.add(next);
  }

  void _onAudioSessionIdChanged(int? sessionId) {
    if (sessionId == _activeAudioSessionId) return;
    final prev = _activeAudioSessionId;
    _activeAudioSessionId = sessionId;
    if (prev != null && prev > 0) {
      unawaited(broadcastAudioEffectSession(sessionId: prev, open: false));
    }
    if (sessionId != null && sessionId > 0) {
      unawaited(broadcastAudioEffectSession(sessionId: sessionId, open: true));
    }
  }

  bool _isExpiredUrlError(Object error) {
    final text = '$error'.toLowerCase();
    return text.contains('403') ||
        text.contains('410') ||
        text.contains('forbidden') ||
        text.contains('gone');
  }

  void _onPlayerError(PlayerException error) {
    AppLog.instance.warn(
      'player',
      'errorStream code=${error.code} msg=${error.message}',
    );
    final active = current;
    if (active == null ||
        _loading ||
        active.id.startsWith('local:') ||
        !_playIntent) {
      return;
    }
    final retryKey = _trackIdentity(active);
    if (_isExpiredUrlError(error) && _midStreamRetryTrackId != retryKey) {
      _midStreamRetryTrackId = retryKey;
      final resumeAt = _playbackPosition;
      final quality = LibraryStore.instance.audioQuality;
      _evictStreamCache(active, quality);
      AppLog.instance.warn(
        'player',
        'mid-stream 403/410 for ${active.id}; refreshing URL at ${resumeAt.inMilliseconds}ms',
      );
      final retryToken = _loadToken;
      final removeFuture = isAppleMusicSource(active.source)
          ? Future<void>.value()
          : SongCacheManager.instance.remove(active.id, source: active.source);
      unawaited(
        removeFuture.then(
          (_) {
            if (retryToken != _loadToken ||
                !_playIntent ||
                current == null ||
                _trackIdentity(current!) != retryKey) {
              return;
            }
            unawaited(
              _loadCurrent(
                autoAdvance: true,
                isRetry: true,
                initialPosition: resumeAt,
              ),
            );
          },
        ),
      );
    }
  }

  void _onNativeDrmEvent(Map<String, dynamic> event) {
    final type = '${event['event'] ?? ''}';
    if (type == 'audioSession') {
      if (!(_usingNativeDrm || _nativePreparing)) return;
      final sessionId = (event['sessionId'] as num?)?.toInt();
      if (sessionId != null) _onAudioSessionIdChanged(sessionId);
      return;
    }
    if (!(_usingNativeDrm || _nativePreparing)) return;
    switch (type) {
      case 'state':
        _applyNativeDrmState(event);
        break;
      case 'progress':
        _applyNativeDrmProgress(event);
        break;
      case 'completed':
        if (_nativeCompletedHandled) return;
        _nativeCompletedHandled = true;
        _startAckDeadlineMs = 0;
        _processing = ProcessingState.completed;
        _lastPosition = _duration;
        _emitProgress(force: true);
        notifyListeners();
        _publishState();
        if (_playIntent && !_loading) {
          unawaited(_handleCompleted());
        }
        break;
      case 'error':
        _onNativeDrmError(
          '${event['message'] ?? 'Apple Music playback failed'}',
          kind: '${event['kind'] ?? ''}',
          adamId: '${event['adamId'] ?? ''}',
        );
        break;
    }
  }

  void _applyNativeDrmState(Map<String, dynamic> event) {
    final previousPlayWhenReady = _nativePlayWhenReady;
    final processing = '${event['processingState'] ?? 'idle'}';
    _processing = switch (processing) {
      'loading' => ProcessingState.buffering,
      'ready' => ProcessingState.ready,
      'completed' => ProcessingState.completed,
      _ => ProcessingState.idle,
    };
    final playing = event['playing'] == true;
    final playWhenReady = event['playWhenReady'] == true;
    _nativePlaying = playing;
    _nativePlayWhenReady = playWhenReady;
    if (playing && _regionUnavailableKeys.isNotEmpty) {
      _regionUnavailableKeys.clear();
    }

    final posMs = (event['positionMs'] as num?)?.toInt() ?? 0;
    final bufMs = (event['bufferedMs'] as num?)?.toInt() ?? 0;
    final durMs = (event['durationMs'] as num?)?.toInt() ?? 0;
    final position = Duration(milliseconds: posMs < 0 ? 0 : posMs);
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (_seekHoldUntilMs > 0) {
      if (nowMs >= _seekHoldUntilMs ||
          (position - _lastPosition).abs() <=
              const Duration(milliseconds: 400)) {
        _seekHoldUntilMs = 0;
        _lastPosition = position;
      }
    } else {
      _lastPosition = position;
    }
    _lastBuffered = Duration(milliseconds: bufMs < posMs ? posMs : bufMs);
    if (durMs > 0 && _duration.inMilliseconds != durMs) {
      _duration = Duration(milliseconds: durMs);
    }
    final speed = (event['speed'] as num?)?.toDouble();
    if (speed != null && speed > 0 && (_speed - speed).abs() > 0.001) {
      _speed = speed;
    }
    if (_processing == ProcessingState.completed || playing) {
      _startAckDeadlineMs = 0;
    }
    if (previousPlayWhenReady &&
        !playWhenReady &&
        _playIntent &&
        !_loading &&
        !_advancing &&
        _error == null &&
        _processing != ProcessingState.completed &&
        _processing != ProcessingState.idle) {
      _playIntent = false;
      AppLog.instance.info(
        'player',
        'paused externally (native focus loss / audio interruption) '
            'state=$_processing',
      );
    }
    _emitProgress(force: true);
    notifyListeners();
    _publishState();
  }

  void _applyNativeDrmProgress(Map<String, dynamic> event) {
    final posMs = (event['positionMs'] as num?)?.toInt() ?? 0;
    final bufMs = (event['bufferedMs'] as num?)?.toInt() ?? 0;
    final durMs = (event['durationMs'] as num?)?.toInt() ?? 0;
    final position = Duration(milliseconds: posMs < 0 ? 0 : posMs);
    if (_seekHoldUntilMs > 0) {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      if (nowMs < _seekHoldUntilMs &&
          (position - _lastPosition).abs() >
              const Duration(milliseconds: 400)) {
        return;
      }
      _seekHoldUntilMs = 0;
    }
    _lastPosition = position;
    _lastBuffered = Duration(milliseconds: bufMs < posMs ? posMs : bufMs);
    if (durMs > 0 && _duration.inMilliseconds != durMs) {
      _duration = Duration(milliseconds: durMs);
    }
    _emitProgress();
    _maybeScheduleSessionSave();
  }

  bool _isRegionUnavailableError(String message, String kind) {
    if (kind == 'region_unavailable') return true;
    final text = message.toLowerCase();
    return text.contains('not available in your region') ||
        text.contains('failuretype=3077') ||
        text.contains('failuretype: 3077') ||
        text.contains('status=-1002') ||
        text.contains('unavailable in storefront') ||
        (text.contains('apple license') &&
            text.contains('no longer available'));
  }

  Future<void> _handleRegionUnavailable(Track active, String retryKey) async {
    if (!_regionUnavailableKeys.add(retryKey)) {
      AppLog.instance.debug(
        'player',
        'duplicate region-unavailable error for ${active.id} ignored',
      );
      return;
    }
    final token = _loadToken;
    _loading = false;
    _appleAuthRequired = false;
    _error = _regionUnavailableMessage;
    _needsReload = true;
    _nativePlaying = false;
    _nativePlayWhenReady = false;
    _processing = ProcessingState.idle;
    AppLog.instance.warn(
      'player',
      'Apple Music region unavailable for ${active.id} '
          '(chain=${_regionUnavailableKeys.length}, queue=${_queue.length})',
    );
    _emitProgress(force: true);
    notifyListeners();
    _publishState();

    if (_usingNativeDrm || _nativePreparing) {
      await _stopNativePlayback();
    }
    if (token != _loadToken ||
        current == null ||
        _trackIdentity(current!) != retryKey) {
      return;
    }

    final excluded = _regionUnavailableIndices();
    final next = _nextIndex(
      excluding: excluded,
      wrapAllowed: _loopMode == LoopMode.all,
    );
    final canSkip = _playIntent &&
        _regionUnavailableKeys.length <= _maxAutoSkip &&
        (next != null || _autoplayRecommendations);
    if (!canSkip) {
      _playIntent = false;
      AppLog.instance.info(
        'player',
        'no playable next track after region-unavailable ${active.id}',
      );
      notifyListeners();
      _publishState();
      return;
    }

    showAppNotice(_regionUnavailableMessage);
    AppLog.instance.info(
      'player',
      'auto-skipping region-unavailable ${active.id} to next track',
    );
    _playIntent = true;
    await _advance(auto: true, excludedKeys: _regionUnavailableKeys);
  }

  Set<int> _regionUnavailableIndices() {
    if (_regionUnavailableKeys.isEmpty) return const <int>{};
    final out = <int>{};
    for (var i = 0; i < _queue.length; i++) {
      if (_regionUnavailableKeys.contains(_trackIdentity(_queue[i]))) {
        out.add(i);
      }
    }
    return out;
  }

  void _onNativeDrmError(
    String message, {
    String kind = '',
    String adamId = '',
  }) {
    final active = current;
    if (active == null) return;
    if (adamId.isNotEmpty && adamId != active.id) {
      AppLog.instance.debug(
        'player',
        'ignoring stale native DRM error for $adamId '
            '(current=${active.id})',
      );
      return;
    }
    final retryKey = _trackIdentity(active);
    if (isAppleMusicSource(active.source) &&
        _isRegionUnavailableError(message, kind)) {
      unawaited(_handleRegionUnavailable(active, retryKey));
      return;
    }
    if (isAppleMusicSource(active.source) && _isAppleAuthError(message)) {
      final shared = AppleMusicAuthService.hasSharedOwnerSession;
      _loading = false;
      _appleAuthRequired = !shared;
      _error = shared
          ? 'Apple Music session is unavailable. Please try again later or update the app.'
          : 'Apple Music sign-in is required. Tap Reconnect to sign in again.';
      _playIntent = false;
      _needsReload = true;
      _nativePlaying = false;
      _nativePlayWhenReady = false;
      _processing = ProcessingState.idle;
      AppLog.instance.warn(
        'player',
        shared
            ? 'Apple Music shared session rejected for ${active.id}'
            : 'Apple Music authorization expired for ${active.id}',
      );
      _emitProgress(force: true);
      notifyListeners();
      _publishState();
      return;
    }
    if (_playIntent &&
        _isExpiredUrlError(message) &&
        _midStreamRetryTrackId != retryKey) {
      _midStreamRetryTrackId = retryKey;
      final resumeAt = _lastPosition;
      final quality = LibraryStore.instance.audioQuality;
      _evictStreamCache(active, quality);
      AppLog.instance.warn(
        'player',
        'native mid-stream 403/410 for ${active.id}; refreshing at '
            '${resumeAt.inMilliseconds}ms',
      );
      final retryToken = _loadToken;
      final removeFuture = isAppleMusicSource(active.source)
          ? Future<void>.value()
          : SongCacheManager.instance.remove(active.id, source: active.source);
      unawaited(
        removeFuture.then((_) {
          if (retryToken != _loadToken ||
              !_playIntent ||
              current == null ||
              _trackIdentity(current!) != retryKey) {
            return;
          }
          unawaited(
            _loadCurrent(
              autoAdvance: true,
              isRetry: true,
              initialPosition: resumeAt,
            ),
          );
        }),
      );
      return;
    }
    _loading = false;
    _error = message;
    _playIntent = false;
    _needsReload = true;
    _nativePlaying = false;
    _nativePlayWhenReady = false;
    _processing = ProcessingState.idle;
    AppLog.instance
        .warn('player', 'native DRM error for ${active.id}: $message');
    _emitProgress(force: true);
    notifyListeners();
    _publishState();
  }

  Future<void> _stopNativePlayback({bool force = false}) async {
    final stopNative = _usingNativeDrm || _nativePreparing || force;
    if (stopNative) {
      try {
        await NativeDrmPlayer.instance.stop();
      } catch (_) {}
    }
    _usingNativeDrm = false;
    _nativePreparing = false;
    _nativePlaying = false;
    _nativePlayWhenReady = false;
    _nativeCompletedHandled = false;
    if (stopNative) _onAudioSessionIdChanged(null);
  }

  void _maybeScheduleSessionSave() {
    if (!_playIntent || current == null) return;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (nowMs - _lastSessionSaveMs < _sessionSaveIntervalMs) return;
    _lastSessionSaveMs = nowMs;
    _scheduleSessionSave();
  }

  void _scheduleSessionSave({bool immediate = false}) {
    _sessionSaveTimer?.cancel();
    if (immediate) {
      unawaited(_saveSessionNow());
      return;
    }
    _sessionSaveTimer = Timer(
      const Duration(milliseconds: 600),
      () => unawaited(_saveSessionNow()),
    );
  }

  Future<void> _saveSessionNow() {
    _sessionSaveTail =
        _sessionSaveTail.then<void>((_) {}, onError: (_) {}).then((_) async {
      try {
        final base = await filesDir();
        final target = File('$base/session.json');
        if (_queue.isEmpty || _index < 0 || _index >= _queue.length) {
          if (await target.exists()) await target.delete();
          return;
        }
        final active = current;
        if (active == null || isAppleMusicSource(active.source)) {
          // Apple Music is online streaming only; never persist its queue.
          if (await target.exists()) await target.delete();
          return;
        }
        final half = _maxPersistedQueue ~/ 2;
        final start = math.max(0, _index - half);
        final end = math.min(_queue.length, start + _maxPersistedQueue);
        final sliced = _queue
            .sublist(start, end)
            .where((t) => !isAppleMusicSource(t.source))
            .toList();
        final adjustedIndex = sliced.indexWhere(
          (t) => t.id == active.id && t.source == active.source,
        );
        if (sliced.isEmpty || adjustedIndex < 0) {
          if (await target.exists()) await target.delete();
          return;
        }
        final posMs = _pendingRestoreTrackId == current?.id &&
                _pendingRestorePosition != null
            ? _pendingRestorePosition!.inMilliseconds
            : _lastPosition.inMilliseconds;
        final payload = jsonEncode({
          'queue': sliced.map((t) => t.toJson()).toList(),
          'index': adjustedIndex,
          'positionMs': posMs,
          'shuffle': _shuffle,
          'loopMode': _loopMode.name,
          'queueContext': _queueContext,
        });
        final tmp = File('$base/session.json.tmp');
        await tmp.writeAsString(payload, flush: true);
        await tmp.rename(target.path);
      } catch (_) {}
    });
    return _sessionSaveTail;
  }

  Future<void> _restoreSession() async {
    if (!LibraryStore.instance.restoreSession) return;
    try {
      final base = await filesDir();
      final file = File('$base/session.json');
      if (!await file.exists()) return;
      final data =
          jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      // Never override if the user already started playback before restore finished.
      if (_queue.isNotEmpty || _index >= 0 || _loading || _loadToken > 0) {
        return;
      }
      final restored = ((data['queue'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => Track.fromJson(Map<String, dynamic>.from(e)))
          .where(
            (t) => t.id.isNotEmpty && !isAppleMusicSource(t.source),
          )
          .toList();
      if (restored.isEmpty) return;
      final rawIdx = (data['index'] as num?)?.toInt() ?? 0;
      final safeIdx = rawIdx.clamp(0, restored.length - 1);
      final posMs = (data['positionMs'] as num?)?.toInt() ?? 0;
      final loopName = '${data['loopMode'] ?? 'off'}';
      final loopMode = LoopMode.values.firstWhere(
        (m) => m.name == loopName,
        orElse: () => LoopMode.off,
      );
      _queue
        ..clear()
        ..addAll(restored);
      _index = safeIdx;
      _shuffle = data['shuffle'] == true;
      _loopMode = loopMode;
      _queueContext = '${data['queueContext'] ?? 'Now playing'}';
      final active = _queue[_index];
      _duration = active.durationMs > 0
          ? Duration(milliseconds: active.durationMs)
          : Duration.zero;
      _pendingRestoreTrackId = active.id;
      _pendingRestorePosition =
          posMs > 0 ? Duration(milliseconds: posMs) : null;
      _lastPosition = _pendingRestorePosition ?? Duration.zero;
      _lastBuffered = Duration.zero;
      _needsReload = true;
      _playIntent = false;
      _publishQueue();
      _publishNowPlaying(active);
      _emitProgress(force: true);
      _publishState();
      notifyListeners();
      AppLog.instance.info(
        'player',
        'restored session idx=$_index/${_queue.length} pos=${posMs}ms (paused)',
      );
    } catch (error) {
      AppLog.instance.warn('player', 'session restore failed: $error');
    }
  }

  void loadPreferences() {
    _autoplayRecommendations = LibraryStore.instance.autoplayRecommendations;
    notifyListeners();
  }

  /// Cached stream info for any track (if resolved recently and unexpired).
  StreamInfo? cachedStreamInfoFor(String trackId, {String source = ''}) {
    final info =
        _latestStreamCache[SongCacheManager.cacheKey(trackId, source: source)];
    if (info != null && info.isFresh) return info;
    return null;
  }

  String _trackIdentity(Track track) =>
      SongCacheManager.cacheKey(track.id, source: track.source);

  String _streamCacheKey(Track track, String quality) => track.source.isEmpty
      ? '${track.id}|$quality'
      : '${track.source}|${track.id}|$quality';

  void _evictStreamCache(Track track, String quality) {
    _streamCache.remove(_streamCacheKey(track, quality));
    _latestStreamCache.remove(_trackIdentity(track));
  }

  void _evictAppleStreamCache() {
    final prefix = '$kAppleMusicSource|';
    _streamCache.removeWhere((key, _) => key.startsWith(prefix));
    _latestStreamCache.removeWhere((key, _) => key.startsWith(prefix));
  }

  String _rawAppleMediaToken(Map<String, String> props) {
    String direct = '';
    String xApple = '';
    String cookie = '';
    for (final entry in props.entries) {
      final key = entry.key.trim().toLowerCase();
      final value = entry.value.trim();
      if (value.isEmpty) continue;
      if (key == 'media-user-token') {
        direct = value;
      } else if (key == 'x-apple-music-user-token') {
        xApple = value;
      } else if (key == 'cookie') {
        cookie = value;
      }
    }
    if (direct.isNotEmpty) return direct;
    if (xApple.isNotEmpty) return xApple;
    for (final part in cookie.split(';')) {
      final index = part.indexOf('=');
      if (index <= 0) continue;
      if (part.substring(0, index).trim() == 'media-user-token') {
        return part.substring(index + 1).trim();
      }
    }
    return '';
  }

  String _normalizeAppleToken(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return '';
    bool valid(String value) {
      if (value.length < 16 || value.length > 20000) return false;
      return RegExp(r'^[A-Za-z0-9+/=_.-]+$').hasMatch(value);
    }

    if (valid(text)) return text;
    final unquoted = text.replaceAll(RegExp(r'''^["']+|["']+$'''), '').trim();
    if (unquoted != text && valid(unquoted)) return unquoted;
    if (text.contains('%')) {
      try {
        final decoded = Uri.decodeComponent(text).trim();
        if (valid(decoded)) return decoded;
      } catch (_) {}
    }
    final spaced = text.replaceAll(' ', '+');
    if (valid(spaced)) return spaced;
    final compact = text.replaceAll(RegExp(r'\s+'), '');
    if (valid(compact)) return compact;
    return '';
  }

  String _appleMediaToken(Map<String, String> props) =>
      _normalizeAppleToken(_rawAppleMediaToken(props));

  String _appleTokenShape(String token) {
    if (token.isEmpty) return 'missing';
    final valid = RegExp(r'^[A-Za-z0-9+/=_.-]+$').hasMatch(token);
    final padding =
        token.length - token.replaceFirst(RegExp(r'=+$'), '').length;
    return 'len=${token.length} valid=$valid padding=$padding';
  }

  /// Fetches lyrics for [trackId] via the extension that supplied it first,
  /// falling back to the legacy provider chain, cached in memory.
  Future<LyricsResult> fetchLyrics(
    String trackId, {
    String? source,
    bool allowLegacyFallback = true,
  }) async {
    final provider = source?.trim() ?? '';
    final cacheKey = SongCacheManager.cacheKey(trackId, source: provider);
    final cached = _lyricsCache[cacheKey];
    if (cached != null && cached.success) return cached;
    final backend = _backend;
    if (backend == null) {
      return const LyricsResult(success: false);
    }

    LyricsResult? parse(dynamic raw) {
      if (raw is! Map) return null;
      return LyricsResult.fromJson(Map<String, dynamic>.from(raw));
    }

    try {
      LyricsResult? result;
      if (provider.isNotEmpty) {
        // Providers disagree on the method name (`getLyrics` for YouTube/Amazon,
        // `fetchLyrics` for ns3-source); probe the track's own provider first.
        for (final method in const ['getLyrics', 'fetchLyrics']) {
          try {
            final raw = allowLegacyFallback
                ? await backend.callProvider(
                    'lyrics_provider',
                    method,
                    args: [trackId],
                    source: provider,
                  )
                : await backend.callExtension(provider, method, [trackId]);
            result = parse(raw);
            if (result != null && result.success) break;
          } catch (_) {}
        }
      }
      if (allowLegacyFallback && (result == null || !result.success)) {
        // Cross-extension fallback: probe other lyrics providers before the
        // legacy single-handle chain. Providers disagree on hook names.
        final tried = <String>{if (provider.isNotEmpty) provider};
        for (final candidate in backend.providerCandidatesFor(
          'lyrics_provider',
          source: null,
        )) {
          if (!tried.add(candidate)) continue;
          for (final method in const ['getLyrics', 'fetchLyrics']) {
            try {
              final raw =
                  await backend.callExtension(candidate, method, [trackId]);
              final parsed = parse(raw);
              if (parsed != null && parsed.success) {
                result = parsed;
                break;
              }
            } catch (_) {}
          }
          if (result != null && result.success) break;
        }
      }
      if (allowLegacyFallback && (result == null || !result.success)) {
        final fallback = parse(await backend.call('getLyrics', [trackId]));
        if (fallback != null && (result == null || fallback.success)) {
          result = fallback;
        }
      }
      if (result != null && result.success) {
        _lyricsCache[cacheKey] = result;
      }
      return result ?? const LyricsResult(success: false);
    } catch (e) {
      AppLog.instance.warn('lyrics', 'fetch failed for $trackId: $e');
    }
    return const LyricsResult(success: false);
  }

  /// Whether the source extension opted out of built-in metadata/lyric
  /// fallbacks via its manifest.
  bool shouldSkipBuiltInFallback(String source) =>
      _backend?.extensionInfo(source)?.skipBuiltInFallback == true;

  void setSleepTimer(Duration? duration) {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepDeadline = null;
    _sleepEndOfTrack = false;
    if (duration != null && duration > Duration.zero) {
      _sleepDeadline = DateTime.now().add(duration);
      AppLog.instance.info(
        'player',
        'sleep timer set for ${duration.inMinutes}m',
      );
      _sleepTimer = Timer(duration, () {
        _sleepTimer = null;
        _sleepDeadline = null;
        AppLog.instance.info('player', 'sleep timer expired: pausing');
        unawaited(pause());
        notifyListeners();
      });
    } else {
      AppLog.instance.info('player', 'sleep timer cleared');
    }
    notifyListeners();
  }

  void setSleepEndOfTrack() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepDeadline = null;
    _sleepEndOfTrack = true;
    AppLog.instance.info('player', 'sleep timer: end of track');
    notifyListeners();
  }

  /// Record completion or early skip for the outgoing track before changing songs.
  void _captureOutgoingOutcome() {
    final outgoing = current;
    if (outgoing == null || _loading || _error != null) return;
    if (_lastStreamInfo == null && !_playingFromCache && !_playingOffline) {
      return;
    }
    final posMs = _playbackPosition.inMilliseconds;
    final totalMs = _duration.inMilliseconds > 0
        ? _duration.inMilliseconds
        : outgoing.durationMs;
    if (totalMs > 0 && posMs >= totalMs * 0.70 || posMs >= 120000) {
      unawaited(LibraryStore.instance.recordComplete(outgoing));
    } else if (posMs >= 2000 &&
        posMs < 25000 &&
        (totalMs <= 0 || posMs < totalMs * 0.25)) {
      unawaited(LibraryStore.instance.recordSkip(outgoing));
    }
  }

  /// Play [track]. When [queue] is given the whole list becomes the queue.
  /// Set [startRadio] to always start a fresh YT Music-style radio queue
  /// seeded from [track] even if it already exists in the current queue.
  /// Pass [contextLabel] to show a YouTube Music-style "Playing from" header.
  Future<void> playTrack(
    Track track, {
    List<Track>? queue,
    int? index,
    String? contextLabel,
    bool startRadio = false,
  }) async {
    if (current != null && current!.id != track.id) {
      _captureOutgoingOutcome();
    }
    _appleAuthPrompted = false;
    _regionUnavailableKeys.clear();
    AppLog.instance.info(
      'player',
      'playTrack ${track.id} "${track.name}" '
          '(queue=${startRadio ? 1 : (queue?.length ?? _queue.length)}, ctx=${contextLabel ?? (startRadio ? 'Radio' : '-')})',
    );
    final previousIndex = _index;
    _shuffleHistory.clear();
    final targetKey = _trackIdentity(track);
    if (!startRadio && queue != null && queue.isNotEmpty) {
      _queueEpoch++;
      _explicitQueue = true;
      _radioStartIndex = -1;
      _queueContext = contextLabel ?? 'Queue';
      _queue
        ..clear()
        ..addAll(queue);
      if (index != null && index >= 0 && index < _queue.length) {
        _index = index;
      } else {
        _index =
            _queue.indexWhere((entry) => _trackIdentity(entry) == targetKey);
        if (_index < 0) {
          _queue.insert(0, track);
          _index = 0;
        }
      }
      _lastSkipDirection = 1;
    } else if (!startRadio &&
        _queue.any((entry) => _trackIdentity(entry) == targetKey)) {
      _index = _queue.indexWhere((entry) => _trackIdentity(entry) == targetKey);
      _lastSkipDirection =
          (previousIndex >= 0 && _index < previousIndex) ? -1 : 1;
      if (contextLabel != null && contextLabel.isNotEmpty) {
        _queueContext = contextLabel;
      }
    } else {
      _queueEpoch++;
      _explicitQueue = false;
      _radioStartIndex = -1;
      _queueContext = contextLabel ?? 'Radio • ${track.name}';
      _queue
        ..clear()
        ..add(track);
      _index = 0;
      _lastSkipDirection = 1;
    }
    _recommendationSeedId = null;
    _pendingRestoreTrackId = null;
    _pendingRestorePosition = null;
    _publishQueue();
    await _loadCurrent();
  }

  /// Jump to an existing queue entry without replacing the queue or altering
  /// radio/autoplay mode.
  Future<void> jumpToQueueIndex(int index) async {
    if (index < 0 || index >= _queue.length) return;
    _appleAuthPrompted = false;
    _regionUnavailableKeys.clear();
    if (_index >= 0 && _index != index) {
      _lastSkipDirection = index > _index ? 1 : -1;
      _captureOutgoingOutcome();
      _pushShuffleHistory(_index);
    }
    _index = index;
    _pendingRestoreTrackId = null;
    _pendingRestorePosition = null;
    _publishQueue();
    await _loadCurrent();
  }

  Future<void> retryCurrent() async {
    if (current == null) return;
    _appleAuthPrompted = false;
    _regionUnavailableKeys.clear();
    await _loadCurrent();
  }

  /// Bypass both stream URL cache and disk cache and re-resolve the current track.
  Future<void> refreshCurrentStream() async {
    final track = current;
    if (track == null) return;
    _appleAuthPrompted = false;
    _regionUnavailableKeys.clear();
    _evictStreamCache(track, LibraryStore.instance.audioQuality);
    if (!isAppleMusicSource(track.source)) {
      await SongCacheManager.instance.remove(track.id, source: track.source);
    }
    await _loadCurrent();
  }

  Future<void> setSpeed(double value) async {
    final safe = value.clamp(0.5, 2.0);
    _speed = safe;
    try {
      if (_usingNativeDrm) {
        await NativeDrmPlayer.instance.setSpeed(safe);
      } else {
        await _player.setSpeed(safe);
      }
    } catch (error, stack) {
      AppLog.instance.warn(
        'player',
        'setSpeed failed',
        error: error,
        stack: stack,
      );
    }
    notifyListeners();
    _publishState();
  }

  Future<void> setVolume(double value) async {
    final safe = value.clamp(0.0, 1.0);
    _volume = safe;
    try {
      if (_usingNativeDrm) {
        await NativeDrmPlayer.instance.setVolume(safe);
      } else {
        await _player.setVolume(safe);
      }
    } catch (error, stack) {
      AppLog.instance.warn(
        'player',
        'setVolume failed',
        error: error,
        stack: stack,
      );
    }
    notifyListeners();
    _publishState();
  }

  /// Resolves a stream URL using the in-memory cache when still valid.
  Future<bool> _appleMusicTokenConfigured(BackendClient backend) async {
    try {
      final payload = await backend.settingsPayloadFor(kAppleMusicSource);
      final secrets = payload['secretsSet'];
      if (secrets is List &&
          secrets.any((entry) => '$entry' == 'appleMediaUserToken')) {
        return true;
      }
    } catch (_) {
      // Treat an unreadable settings payload as not connected.
    }
    return false;
  }

  /// Called after the Apple extension package is installed or updated. Any
  /// cached stream was resolved by the previous package/token state, so drop
  /// it and let the next play resolve fresh DRM license properties.
  void onAppleMusicExtensionUpdated() {
    _appleAuthPrompted = false;
    _evictAppleStreamCache();
    AppLog.instance.info(
      'player',
      'apple stream cache cleared after extension update',
    );
    final active = current;
    if (!_appleAuthRequired ||
        active == null ||
        !isAppleMusicSource(active.source)) {
      return;
    }
    _appleAuthRequired = false;
    _error = null;
    _needsReload = true;
    _nativePlaying = false;
    _nativePlayWhenReady = false;
    _processing = ProcessingState.idle;
    notifyListeners();
    _publishState();
  }

  /// Called after Apple Music authorization succeeds, including when the user
  /// connects from extension settings. Drops cached Apple stream metadata so
  /// the new credentials are used and clears any stale Reconnect state.
  void onAppleMusicAccountConnected() {
    _appleAuthPrompted = false;
    _evictAppleStreamCache();
    final active = current;
    if (!_appleAuthRequired ||
        active == null ||
        !isAppleMusicSource(active.source)) {
      return;
    }
    _appleAuthRequired = false;
    _error = null;
    _needsReload = true;
    _nativePlaying = false;
    _nativePlayWhenReady = false;
    _processing = ProcessingState.idle;
    notifyListeners();
    _publishState();
  }

  Future<bool> _connectAppleMusicAccount(
    BackendClient backend, {
    bool prompt = false,
  }) async {
    if (_appleAuthBusy) return false;
    _appleAuthBusy = true;
    notifyListeners();
    try {
      await AppleMusicAuthService.connect(backend);
      onAppleMusicAccountConnected();
      AppLog.instance.info('player', 'Apple Music account connected');
      return true;
    } on PlatformException catch (error) {
      if (prompt) {
        AppLog.instance.info(
          'player',
          'Apple Music authorization closed (${error.code})',
        );
      }
      return false;
    } catch (error, stack) {
      AppLog.instance.warn(
        'player',
        'Apple Music authorization failed',
        error: error,
        stack: stack,
      );
      return false;
    } finally {
      _appleAuthBusy = false;
      notifyListeners();
    }
  }

  Future<void> reconnectAppleMusicAndRetry() async {
    final backend = _backend;
    final active = current;
    if (backend == null || active == null || _appleAuthBusy) return;
    _regionUnavailableKeys.clear();
    if (AppleMusicAuthService.hasSharedOwnerSession) {
      await AppleMusicAuthService.applySharedOwnerSession(backend);
      _appleAuthRequired = false;
      _error = null;
      _evictStreamCache(active, LibraryStore.instance.audioQuality);
      await retryCurrent();
      return;
    }
    final connected = await _connectAppleMusicAccount(backend);
    if (!connected) {
      if (current != null && isAppleMusicSource(current!.source)) {
        _appleAuthRequired = true;
        _error = 'Apple Music sign-in is required. Tap Reconnect to try again.';
        _playIntent = false;
        _needsReload = true;
        _nativePlaying = false;
        _nativePlayWhenReady = false;
        _processing = ProcessingState.idle;
        notifyListeners();
        _publishState();
      }
      return;
    }
    _appleAuthRequired = false;
    _error = null;
    final track = current;
    if (track != null) {
      _evictStreamCache(track, LibraryStore.instance.audioQuality);
    }
    await retryCurrent();
  }

  bool _isAppleAuthError(String message) {
    final text = message.toLowerCase();
    return text.contains('2002') ||
        text.contains('session has ended') ||
        text.contains('session token') ||
        text.contains('session is unavailable') ||
        text.contains('sign in again') ||
        text.contains('media-user-token') ||
        text.contains('not authorized') ||
        text.contains('unauthorized');
  }

  Future<StreamInfo> _resolveStream(
    Track track,
    String quality, {
    bool forceRefresh = false,
  }) async {
    final backend = _backend;
    if (backend == null) throw StateError('Backend not attached');

    final isLocal = track.id.startsWith('local:');
    final cacheKey = _streamCacheKey(track, quality);
    if (isLocal) {
      final rawUri = track.id.substring('local:'.length);
      return StreamInfo(
        success: rawUri.isNotEmpty,
        url: rawUri,
        format: 'local',
        mimeType: 'audio/*',
        quality: 'LOCAL',
        title: track.name,
        artist: track.artists,
        durationMs: track.durationMs,
        client: 'device',
        resolvedAtMs: DateTime.now().millisecondsSinceEpoch,
      );
    }
    if (!forceRefresh) {
      final cached = _streamCache[cacheKey];
      if (cached != null && cached.isFresh) {
        final appleSource = isAppleMusicSource(track.source);
        final invalidAppleStream = appleSource &&
            (!cached.needsDrm ||
                cached.quality.trim().toLowerCase() == 'preview');
        final missingAppleToken = appleSource &&
            cached.needsDrm &&
            _appleMediaToken(cached.keyRequestProperties).isEmpty;
        if (!invalidAppleStream && !missingAppleToken) {
          AppLog.instance.debug(
            'player',
            'stream URL cache hit for ${track.id}',
          );
          return cached;
        }
        AppLog.instance.info(
          'player',
          invalidAppleStream
              ? 'dropping cached non-DRM/preview apple stream for ${track.id}'
              : 'dropping cached apple stream without media token for ${track.id}',
        );
        _evictStreamCache(track, quality);
      }
    }

    final raw = track.source.isNotEmpty
        ? await backend.callProvider(
            'download_provider',
            'getDownloadUrl',
            args: [track.id, quality],
            source: track.source,
          )
        : await backend.call('getDownloadUrl', [track.id, quality]);
    if (raw is! Map) {
      throw Exception('Extension returned an invalid stream response');
    }
    final info = StreamInfo.fromJson(Map<String, dynamic>.from(raw));
    if (!info.success || !info.hasPlayableUri) {
      final message = info.error.isNotEmpty
          ? info.error
          : 'No playable stream found for this track';
      throw Exception(message);
    }
    if (isAppleMusicSource(track.source) &&
        (!info.needsDrm || info.quality.trim().toLowerCase() == 'preview')) {
      AppLog.instance.warn(
        'player',
        'rejecting non-full-track apple stream for ${track.id} '
            'quality=${info.quality} drm=${info.needsDrm}',
      );
      throw Exception(
        'Apple Music full-track stream is unavailable. Preview playback is disabled.',
      );
    }
    _streamCache[cacheKey] = info;
    _latestStreamCache[_trackIdentity(track)] = info;
    if (_streamCache.length > 120) {
      _streamCache.remove(_streamCache.keys.first);
    }
    if (_latestStreamCache.length > 120) {
      _latestStreamCache.remove(_latestStreamCache.keys.first);
    }
    return info;
  }

  void _recordHistory(String trackId) {
    if (trackId.isEmpty) return;
    _playedHistoryIds.remove(trackId);
    _playedHistoryIds.add(trackId);
    if (_playedHistoryIds.length > 150) {
      _playedHistoryIds.removeAt(0);
    }
  }

  Future<bool> _loadCurrent({
    bool autoAdvance = false,
    bool isRetry = false,
    bool fromAdvance = false,
    Duration? initialPosition,
  }) async {
    final track = current;
    final backend = _backend;
    if (track == null || backend == null) return false;

    final isAppleTrack = isAppleMusicSource(track.source);
    var nativeLoadStarted = false;
    final token = isRetry ? _loadToken : ++_loadToken;
    final stopwatch = Stopwatch()..start();
    final restorePos = initialPosition ??
        (!autoAdvance && !isRetry && _pendingRestoreTrackId == track.id
            ? _pendingRestorePosition
            : null);
    // Always clear pending session restore once any track begins loading so a
    // stale position can never leak into a later track during auto-advance.
    _pendingRestoreTrackId = null;
    _pendingRestorePosition = null;
    _seekHoldUntilMs = 0;
    if (!isRetry) _midStreamRetryTrackId = null;
    _loading = true;
    _needsReload = false;
    _playingFromCache = false;
    _playingOffline = false;
    _error = null;
    _appleAuthRequired = false;
    _pauseAckDeadlineMs = 0;
    _playIntent = true;
    _duration = track.durationMs > 0
        ? Duration(milliseconds: track.durationMs)
        : Duration.zero;
    _lastPosition = restorePos ?? Duration.zero;
    _lastBuffered = Duration.zero;
    _lastStreamInfo = cachedStreamInfoFor(track.id, source: track.source);
    // Publish instant frame-0 metadata + warm current & upcoming artwork,
    // palette mesh colors, and lyrics/pronunciation right as the song starts.
    _publishNowPlaying(track);
    if (track.images.isNotEmpty) {
      unawaited(ArtworkPaletteExtractor.instance.extract(track.images));
    }
    // Apple Music playback is online-only; skip extra provider metadata
    // refreshes so shared-account streaming does not amplify Apple API calls.
    if (!isAppleTrack) {
      unawaited(_enrichTrack(track, token: token));
      unawaited(LyricsService.instance.prefetch(track));
    }
    _warmUpcomingArtwork();
    _emitProgress(force: true);
    notifyListeners();
    _publishState();
    AppLog.instance.info('player', 'loading ${track.id} "${track.name}"');

    if (!_notificationPermissionRequested) {
      _notificationPermissionRequested = true;
      unawaited(requestNotificationPermission());
    }

    try {
      if (_usingNativeDrm || _nativePreparing) {
        await _stopNativePlayback();
      }
      if (_processing != ProcessingState.idle) {
        try {
          await _player.pause();
        } catch (_) {}
      }
      if (token != _loadToken) return false;

      final quality = LibraryStore.instance.audioQuality;
      OfflineAudio? offline;
      if (!isAppleTrack && !track.id.startsWith('local:')) {
        offline = await DownloadsManager.instance.getPlayable(
          track.id,
          source: track.source,
        );
        if (token != _loadToken) return false;
      }
      final cached =
          (isAppleTrack || track.id.startsWith('local:') || offline != null)
              ? null
              : await SongCacheManager.instance.getCached(
                  track.id,
                  source: track.source,
                );
      if (token != _loadToken) return false;

      StreamInfo? info;
      Track merged = track;
      var playedFromCache = false;
      var playedOffline = false;

      if (offline != null) {
        // Prefer the user's persistent offline download over the temp cache
        // and network. Downloaded playlists/segments are already localised.
        AppLog.instance.info('downloads', 'offline play ${track.id}');
        try {
          if (offline.isHls) {
            await _player.setAudioSource(
              HlsAudioSource(offline.uri, tag: merged),
              initialPosition: restorePos ?? Duration.zero,
            );
          } else {
            await _player.setAudioSource(
              AudioSource.uri(offline.uri, tag: merged),
              initialPosition: restorePos ?? Duration.zero,
            );
          }
          playedOffline = true;
          _playingOffline = true;
          _lastStreamInfo = cachedStreamInfoFor(
            track.id,
            source: track.source,
          );
        } catch (offlineError) {
          AppLog.instance.warn(
            'downloads',
            'offline playback failed for ${track.id}; falling back to stream: $offlineError',
          );
          if (token != _loadToken) return false;
        }
      } else if (cached != null) {
        // Cached files are always plain (DRM streams are never written to the
        // disk cache — see the caching guard below), so play them directly.
        AppLog.instance.info('cache', 'instant play from cache ${track.id}');
        try {
          if (cached.isHls) {
            await _player.setAudioSource(
              HlsAudioSource(cached.uri, tag: merged),
              initialPosition: restorePos ?? Duration.zero,
            );
          } else {
            await _player.setAudioSource(
              AudioSource.uri(cached.uri, tag: merged),
              initialPosition: restorePos ?? Duration.zero,
            );
          }
          playedFromCache = true;
          _playingFromCache = true;
          _lastStreamInfo = cachedStreamInfoFor(
            track.id,
            source: track.source,
          );
        } catch (cacheError) {
          AppLog.instance.warn(
            'cache',
            'cached playback failed for ${track.id}; evicting & retrying remote: $cacheError',
          );
          await SongCacheManager.instance.remove(
            track.id,
            source: track.source,
          );
          if (token != _loadToken) return false;
        }
      }

      if (!playedFromCache && !playedOffline) {
        if (isAppleTrack) {
          var tokenConfigured = await _appleMusicTokenConfigured(backend);
          if (token != _loadToken) return false;
          if (!tokenConfigured && AppleMusicAuthService.hasSharedOwnerSession) {
            await AppleMusicAuthService.applySharedOwnerSession(backend);
            if (token != _loadToken) return false;
            tokenConfigured = await _appleMusicTokenConfigured(backend);
            if (token != _loadToken) return false;
          }
          if (!tokenConfigured &&
              !AppleMusicAuthService.hasSharedOwnerSession &&
              !_appleAuthPrompted &&
              !_appleAuthBusy) {
            _appleAuthPrompted = true;
            await _connectAppleMusicAccount(backend, prompt: true);
            if (token != _loadToken) return false;
            tokenConfigured = await _appleMusicTokenConfigured(backend);
            if (token != _loadToken) return false;
          }
          if (!tokenConfigured) {
            final shared = AppleMusicAuthService.hasSharedOwnerSession;
            _loading = false;
            _appleAuthRequired = !shared;
            _error = shared
                ? 'Apple Music is temporarily unavailable. Please try again later.'
                : 'Apple Music sign-in is required. Tap Reconnect to sign in again.';
            _playIntent = false;
            _needsReload = true;
            _nativePlaying = false;
            _nativePlayWhenReady = false;
            _processing = ProcessingState.idle;
            _emitProgress(force: true);
            _publishState();
            notifyListeners();
            return false;
          }
        }
        info = await _resolveStream(track, quality);
        if (token != _loadToken) {
          AppLog.instance.debug('player', 'stale load ignored for ${track.id}');
          return false;
        }
        _lastStreamInfo = info;

        AppLog.instance.info(
          'player',
          'stream resolved ${track.id} type=${info.streamType} drm=${info.drm} '
              'itag=${info.itag} ${info.bitrateKbps}kbps q=$quality '
              'duration=${info.durationMs}ms host=${info.host}',
        );

        merged = _mergeMetadata(track, info);
        _queue[_index] = merged;
        if (merged.durationMs > 0 && _duration == Duration.zero) {
          _duration = Duration(milliseconds: merged.durationMs);
        }
        _publishNowPlaying(merged);
        _publishQueue();

        final headers = <String, String>{...info.headers};
        if (info.userAgent.isNotEmpty &&
            !headers.keys.any((k) => k.toLowerCase() == 'user-agent')) {
          headers['User-Agent'] = info.userAgent;
        }
        final effectiveHeaders = headers.isEmpty ? null : headers;

        if (info.needsDrm) {
          if (!isAppleTrack) {
            // Widevine DRM for non-Apple providers is not wired to the native
            // player (which carries Apple-specific license exchange logic).
            AppLog.instance.info(
              'drm',
              'Widevine stream ${track.id} unsupported by just_audio '
                  '(license=${info.licenseServerUrl}, type=${info.streamType})',
            );
            throw Exception(
              'This track is Widevine DRM-protected and cannot be played yet',
            );
          }
          if (!Platform.isAndroid) {
            throw Exception(
              'Apple Music DRM playback is only available on Android',
            );
          }
          final masterUrl = info.manifestUrl.isNotEmpty
              ? info.manifestUrl
              : (info.hlsMasterUrl.isNotEmpty
                  ? info.hlsMasterUrl
                  : (info.hlsUrl.isNotEmpty ? info.hlsUrl : info.url));
          if (masterUrl.isEmpty) {
            throw Exception('Apple Music stream has no HLS manifest URL');
          }
          final props = info.keyRequestProperties;
          final rawAppleToken = _rawAppleMediaToken(props);
          final appleToken = _normalizeAppleToken(rawAppleToken);
          AppLog.instance.info(
            'player',
            'apple drm props ext=${backend.extensionInfo(kAppleMusicSource)?.version ?? '?'} '
                'mediaToken=${_appleTokenShape(rawAppleToken)} '
                'usable=${appleToken.isNotEmpty}',
          );
          if (appleToken.isEmpty) {
            _evictStreamCache(track, quality);
            throw Exception('Apple Music session is unavailable.');
          }
          final nativeArgs = <String, dynamic>{
            'masterUrl': masterUrl,
            'licenseServerUrl': info.licenseServerUrl,
            'pssh': info.pssh,
            'mediaUrl': info.hlsMediaUrl,
            'mediaPlaylist': info.hlsMediaPlaylist,
            'keyRequestProperties': props,
            'headers': headers,
            'adamId': props['adamId']?.isNotEmpty == true
                ? props['adamId']
                : track.id,
            'library': props['library'] == '1',
            'positionMs': (restorePos ?? Duration.zero).inMilliseconds,
            'speed': _speed,
            'volume': _volume,
            'playWhenReady': _playIntent,
            'title': merged.name,
            'artist': merged.artists,
            'coverUrl': merged.images.isNotEmpty
                ? originalArtworkUrl(merged.images)
                : '',
          };
          _nativePreparing = true;
          nativeLoadStarted = true;
          try {
            await NativeDrmPlayer.instance.load(nativeArgs);
          } on PlatformException catch (error) {
            final message = '${error.message ?? error.code}'
                .replaceFirst(RegExp(r'^Exception:\s*'), '');
            throw Exception(message);
          } finally {
            if (token == _loadToken) _nativePreparing = false;
          }
          if (token != _loadToken) {
            await _stopNativePlayback(force: true);
            return false;
          }
          _usingNativeDrm = true;
          _nativeCompletedHandled = false;
          _nativePlaying = false;
          _nativePlayWhenReady = _playIntent;
          _lastPosition = restorePos ?? Duration.zero;
          _lastBuffered = Duration.zero;
          try {
            final state = await NativeDrmPlayer.instance.getState();
            if (state.isNotEmpty) {
              _applyNativeDrmState(state);
            }
          } catch (_) {}
          AppLog.instance.info(
            'drm',
            'native Apple Widevine playback loading ${merged.id} '
                'type=${info.streamType} quality=${info.quality}',
          );
        } else if (info.isHls) {
          final uri = Uri.parse(info.hlsSourceUri);
          try {
            await _player.setAudioSource(
              HlsAudioSource(uri, headers: effectiveHeaders, tag: merged),
              initialPosition: restorePos ?? Duration.zero,
            );
          } catch (hlsError) {
            final fallbackMaster = info.hlsMasterUrl;
            if (fallbackMaster.isNotEmpty &&
                fallbackMaster != info.hlsSourceUri &&
                token == _loadToken) {
              AppLog.instance.warn(
                'player',
                'direct HLS playlist failed ($hlsError); trying master playlist',
              );
              await _player.setAudioSource(
                HlsAudioSource(
                  Uri.parse(fallbackMaster),
                  headers: effectiveHeaders,
                  tag: merged,
                ),
                initialPosition: restorePos ?? Duration.zero,
              );
            } else {
              rethrow;
            }
          }
        } else {
          await _player.setAudioSource(
            AudioSource.uri(
              Uri.parse(info.url),
              headers: effectiveHeaders,
              tag: merged,
            ),
            initialPosition: restorePos ?? Duration.zero,
          );
        }
      }

      if (token != _loadToken) {
        AppLog.instance.debug('player', 'stale source ignored for ${track.id}');
        return false;
      }

      if (!_usingNativeDrm) {
        if (restorePos != null && restorePos > Duration.zero) {
          try {
            await _player.seek(restorePos);
            _lastPosition = restorePos;
            _emitProgress(force: true);
          } catch (_) {}
        } else {
          if (_player.position > const Duration(milliseconds: 500)) {
            try {
              await _player.seek(Duration.zero);
            } catch (_) {}
          }
          _lastPosition = Duration.zero;
          _emitProgress(force: true);
        }

        if (_speed != 1.0) {
          try {
            await _player.setSpeed(_speed);
          } catch (_) {}
        }
      }

      AppLog.instance.info(
        'player',
        'source ready ${merged.id} in ${stopwatch.elapsedMilliseconds}ms '
            '(cached=$playedFromCache offline=$playedOffline '
            'nativeDrm=$_usingNativeDrm)',
      );
      if (_playIntent) {
        await _startPlayback(restartIfPlaying: true);
      }
      if (token != _loadToken) {
        AppLog.instance.debug('player', 'stale start ignored for ${merged.id}');
        return false;
      }
      _loading = false;
      _recordHistory(merged.id);
      _scheduleSessionSave(immediate: true);
      notifyListeners();
      _publishState();
      unawaited(LibraryStore.instance.addRecent(merged));

      // Immediately start full parallel caching of the currently playing song
      // (so Repeat / Replay never re-buffers), then keep the next 3 queue
      // tracks pre-resolved & cached!
      // DRM-protected streams cannot be cached as plain files (they need the
      // license server to decrypt), so skip caching for those.
      final keep = _keepCacheIds();
      final hasOfflineCopy = !isAppleTrack &&
          (playedOffline ||
              DownloadsManager.instance.isDownloadedSync(
                track.id,
                source: track.source,
              ));
      if (isAppleTrack) {
        AppLog.instance.info(
          'cache',
          'skipping cache for online-only Apple Music track ${track.id}',
        );
      } else if (hasOfflineCopy) {
        AppLog.instance.debug(
          'cache',
          'skipping temp cache prefetch for offline song ${track.id}',
        );
      } else if (info != null &&
          !info.needsDrm &&
          !track.id.startsWith('local:')) {
        SongCacheManager.instance.prefetch(
          track.id,
          info,
          source: track.source,
          keep: keep,
        );
      } else if (info != null && info.needsDrm) {
        AppLog.instance.info(
          'cache',
          'skipping DRM cache for ${track.id} (license-server decryption)',
        );
      }
      unawaited(
        Future<void>.delayed(const Duration(milliseconds: 250)).then((_) {
          if (token != _loadToken) return;
          unawaited(_ensureRecommendations());
          _prefetchUpcoming(token, _keepCacheIds());
        }),
      );
      return true;
    } on PlayerInterruptedException catch (e) {
      if (token != _loadToken) return false;
      _loading = false;
      if (!autoAdvance) _playIntent = false;
      _publishState();
      notifyListeners();
      AppLog.instance.debug(
        'player',
        'load interrupted for ${track.id}: ${e.message}',
      );
      return false;
    } catch (error, stack) {
      if (token != _loadToken) return false;
      if (_nativePreparing || _usingNativeDrm || nativeLoadStarted) {
        final wasNative = _usingNativeDrm || nativeLoadStarted;
        await _stopNativePlayback(force: nativeLoadStarted);
        if (wasNative) _processing = ProcessingState.idle;
      }
      final message =
          error.toString().replaceFirst(RegExp(r'^Exception:\s*'), '');
      // Retry once with a freshly resolved URL on HTTP 403 / 410 expiry.
      if (!isRetry &&
          !track.id.startsWith('local:') &&
          _isExpiredUrlError(error)) {
        final quality = LibraryStore.instance.audioQuality;
        _evictStreamCache(track, quality);
        if (!isAppleTrack) {
          await SongCacheManager.instance.remove(
            track.id,
            source: track.source,
          );
        }
        if (token != _loadToken) return false;
        AppLog.instance.warn(
          'player',
          'expired stream (403/410) for ${track.id}; retrying once with fresh URL',
        );
        return _loadCurrent(
          autoAdvance: autoAdvance,
          isRetry: true,
          initialPosition: restorePos,
        );
      }
      _loading = false;
      final regionUnavailable =
          isAppleTrack && _isRegionUnavailableError(message, '');
      if (isAppleTrack && _isAppleAuthError(message)) {
        final shared = AppleMusicAuthService.hasSharedOwnerSession;
        _appleAuthRequired = !shared;
        _error = shared
            ? 'Apple Music session is unavailable. Please try again later or update the app.'
            : 'Apple Music sign-in is required. Tap Reconnect to sign in again.';
        _playIntent = false;
        _needsReload = true;
        _nativePlaying = false;
        _nativePlayWhenReady = false;
        _processing = ProcessingState.idle;
      } else if (regionUnavailable) {
        _error = _regionUnavailableMessage;
        // Keep play intent so an explicit play can auto-skip; the async
        // native handler makes the same decision after a license refusal.
      } else {
        _error = message;
        if (!autoAdvance) {
          _playIntent = false;
        }
      }
      AppLog.instance.error(
        'player',
        'load failed ${track.id} after ${stopwatch.elapsedMilliseconds}ms',
        error,
        stack,
      );
      _playingOffline = false;
      _publishState();
      notifyListeners();
      if (regionUnavailable) {
        if (fromAdvance) {
          _regionUnavailableKeys.add(_trackIdentity(track));
          showAppNotice(_regionUnavailableMessage);
        } else {
          await _handleRegionUnavailable(track, _trackIdentity(track));
        }
      }
      return false;
    }
  }

  Set<String> _keepCacheIds() {
    final keep = <String>{};
    if (_index >= 0 && _index < _queue.length) {
      keep.add(_trackIdentity(_queue[_index]));
      for (var step = 1; step <= _prefetchAheadCount; step++) {
        final idx = _index + step;
        if (idx < _queue.length) {
          keep.add(_trackIdentity(_queue[idx]));
        } else if (_queue.length > 1) {
          keep.add(_trackIdentity(_queue[idx % _queue.length]));
        }
      }
    }
    return keep;
  }

  void _warmUpcomingArtwork() {
    if (_queue.isEmpty || _index < 0) return;
    final urls = <String>[];
    final total = _queue.length;
    final seen = <int>{};
    for (var step = 1; step <= _prefetchAheadCount && step < total; step++) {
      final candidate = _index + step;
      final int idx;
      if (candidate < total) {
        idx = candidate;
      } else if (_loopMode == LoopMode.all || _shuffle) {
        idx = candidate % total;
      } else {
        break;
      }
      if (idx == _index || !seen.add(idx)) continue;
      final url = _queue[idx].images;
      if (url.isNotEmpty) {
        urls.add(url);
        unawaited(ArtworkPaletteExtractor.instance.extract(url));
      }
    }
    if (urls.isNotEmpty) {
      ArtworkCache.instance.prefetchMany(urls);
    }
  }

  Future<void> _startPlayback({bool restartIfPlaying = false}) async {
    final token = _loadToken;
    _pauseAckDeadlineMs = 0;
    if (_usingNativeDrm) {
      _startAckDeadlineMs = DateTime.now().millisecondsSinceEpoch + 800;
      unawaited(() async {
        try {
          _nativeCompletedHandled = false;
          await NativeDrmPlayer.instance.play();
        } catch (error, stack) {
          if (token != _loadToken) return;
          _startAckDeadlineMs = 0;
          _loading = false;
          _playIntent = false;
          _error = error.toString().replaceFirst(RegExp(r'^Exception:\s*'), '');
          AppLog.instance.error(
            'player',
            'native player.play() failed',
            error,
            stack,
          );
          _publishState();
          notifyListeners();
        }
      }());
      return;
    }
    if (restartIfPlaying && _player.playing) {
      await _player.pause();
      if (token != _loadToken || !_playIntent) return;
    }
    _startAckDeadlineMs = DateTime.now().millisecondsSinceEpoch + 800;
    unawaited(() async {
      try {
        await _player.play();
      } catch (error, stack) {
        if (token != _loadToken) return;
        _startAckDeadlineMs = 0;
        _loading = false;
        _playIntent = false;
        _error = error.toString().replaceFirst(RegExp(r'^Exception:\s*'), '');
        AppLog.instance.error('player', 'player.play() failed', error, stack);
        _publishState();
        notifyListeners();
      }
    }());
  }

  void _onPlayerState(PlayerState state) {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    _processing = state.processingState;
    if (state.processingState == ProcessingState.completed) {
      _startAckDeadlineMs = 0;
      if (_playIntent && !_loading) {
        unawaited(_handleCompleted());
      }
    } else if (state.playing) {
      _startAckDeadlineMs = 0;
      if (_regionUnavailableKeys.isNotEmpty) {
        _regionUnavailableKeys.clear();
      }
      if (nowMs >= _pauseAckDeadlineMs &&
          !_playIntent &&
          current != null &&
          !_loading &&
          !_advancing) {
        _playIntent = true;
        AppLog.instance.info(
          'player',
          'resynced playing=true from playerStateStream '
              'state=${state.processingState}',
        );
      }
    } else {
      _pauseAckDeadlineMs = 0;
      if (_playIntent &&
          !_loading &&
          !_advancing &&
          nowMs >= _startAckDeadlineMs &&
          (state.processingState == ProcessingState.ready ||
              state.processingState == ProcessingState.buffering)) {
        _playIntent = false;
        AppLog.instance.info(
          'player',
          'paused externally (focus loss / audio interruption) '
              'state=${state.processingState}',
        );
      }
    }
    notifyListeners();
    _publishState();
  }

  Track _mergeMetadata(Track track, StreamInfo info) {
    final infoArt = info.coverUrl;
    final String art;
    if (infoArt.contains('googleusercontent.com')) {
      art = infoArt;
    } else if (track.images.isNotEmpty) {
      art = track.images;
    } else {
      art = infoArt;
    }

    return track.copyWith(
      name: info.title.isNotEmpty ? info.title : track.name,
      artists: track.artists.isNotEmpty ? track.artists : info.artist,
      durationMs: info.durationMs > 0 ? info.durationMs : track.durationMs,
      images: art,
    );
  }

  Future<void> _handleCompleted() async {
    if (_advancing) return;
    _advancing = true;
    final token = _loadToken;
    try {
      final duration = _usingNativeDrm
          ? (_duration > Duration.zero ? _duration : null)
          : _player.duration;
      final position = _playbackPosition;
      final expectedMs = current?.durationMs ?? 0;
      final expected =
          expectedMs > 0 ? Duration(milliseconds: expectedMs) : null;
      bool atEnd(Duration? total) =>
          total == null ||
          total <= Duration.zero ||
          position >= total - _completedEndTolerance;

      if (!atEnd(duration) || !atEnd(expected)) {
        AppLog.instance.warn(
          'player',
          'suspicious completed at ${position.inMilliseconds}ms '
              '(${duration?.inMilliseconds ?? 0}ms / '
              '${expected?.inMilliseconds ?? 0}ms); verifying',
        );
        await Future<void>.delayed(_completedVerifyDelay);
        if (!_playIntent || _loading || token != _loadToken) return;
        if (_processing != ProcessingState.completed) {
          if (!_playerIsPlaying) {
            _playIntent = false;
            notifyListeners();
            _publishState();
          }
          return;
        }
      }

      if (_sleepEndOfTrack) {
        _sleepEndOfTrack = false;
        _playIntent = false;
        AppLog.instance.info('player', 'sleep timer: stopped at end of track');
        notifyListeners();
        _publishState();
        return;
      }

      if (_loopMode == LoopMode.one && _playIntent) {
        final track = current;
        if (track != null) {
          unawaited(LibraryStore.instance.recordComplete(track));
        }
        // If we were streaming remotely and the full song finished caching
        // during playback, switch transparently to local disk so Repeat has
        // zero re-buffering! Online-only Apple Music tracks are never cached.
        if (track != null &&
            !_playingFromCache &&
            !_playingOffline &&
            !isAppleMusicSource(track.source)) {
          final cached = track.id.startsWith('local:')
              ? null
              : await SongCacheManager.instance.getCached(
                  track.id,
                  source: track.source,
                );
          if (cached != null && token == _loadToken && _playIntent) {
            AppLog.instance.info(
              'cache',
              'repeat one: switching to fully cached local copy ${track.id}',
            );
            try {
              if (cached.isHls) {
                await _player.setAudioSource(
                  HlsAudioSource(cached.uri, tag: track),
                  initialPosition: Duration.zero,
                );
              } else {
                await _player.setAudioSource(
                  AudioSource.uri(cached.uri, tag: track),
                  initialPosition: Duration.zero,
                );
              }
              _playingFromCache = true;
              notifyListeners();
              _publishState();
              await _startPlayback();
              return;
            } catch (_) {
              await SongCacheManager.instance.remove(
                track.id,
                source: track.source,
              );
            }
          }
        }
        AppLog.instance.info('player', 'repeat one: replaying');
        if (token != _loadToken || !_playIntent) return;
        try {
          if (_usingNativeDrm) {
            await NativeDrmPlayer.instance.seek(Duration.zero);
          } else {
            await _player.seek(Duration.zero);
          }
        } catch (_) {}
        if (token != _loadToken || !_playIntent) return;
        _nativeCompletedHandled = false;
        _publishState();
        await _startPlayback();
        return;
      }
      final finishedTrack = current;
      if (finishedTrack != null) {
        unawaited(LibraryStore.instance.recordComplete(finishedTrack));
      }
      await _advance(auto: true);
    } finally {
      _advancing = false;
    }
  }

  /// Ensures the queue NEVER runs dry when Autoplay is enabled.
  /// Works seamlessly for single songs AND after albums/playlists finish!
  Future<void> _ensureRecommendations({bool force = false}) async {
    final backend = _backend;
    final seed = force && _queue.isNotEmpty ? _queue.last : current;
    if (!_autoplayRecommendations || backend == null || seed == null) return;
    if (seed.id.startsWith('local:')) return;
    if (_loadingRecommendations) return;

    final remaining = _queue.length - _index - 1;
    if (!force && remaining > 4) return;
    if (!force && _recommendationSeedId == seed.id && remaining > 1) return;

    final epoch = _queueEpoch;
    final tokenBeforeRecs = _loadToken;
    _loadingRecommendations = true;
    try {
      final store = LibraryStore.instance;
      final profile = store.tasteProfile();
      final suppressed = store.suppressedArtists().toSet();
      final exclude = <String>{
        ..._queue.map((t) => t.id),
        ..._playedHistoryIds,
        ...store.dislikedIds,
      }.toList();
      AppLog.instance.info(
        'player',
        'extending infinite queue from ${seed.id} (excluding=${exclude.length})',
      );
      final raw = await backend.callProvider(
        'metadata_provider',
        'getRecommendations',
        args: [seed.id, 15, exclude, profile],
        source: seed.source,
      );
      if (epoch != _queueEpoch ||
          tokenBeforeRecs != _loadToken ||
          _queue.isEmpty) {
        return;
      }
      final seen = _queue.map((t) => t.id).toSet();
      final added = <Track>[];
      bool isSuppressed(Track t) {
        if (store.isDisliked(t.id)) return true;
        for (final name in LibraryStore.splitArtists(t.artists)) {
          if (suppressed.contains(name.toLowerCase())) return true;
        }
        return false;
      }

      if (raw is List) {
        for (final item in raw) {
          if (item is! Map) continue;
          final track = Track.fromJson(Map<String, dynamic>.from(item));
          if (track.id.isEmpty ||
              seen.contains(track.id) ||
              isSuppressed(track)) {
            continue;
          }
          seen.add(track.id);
          added.add(track);
          if (added.length >= 10) break;
        }
      }

      // Secondary infinite fallback: search by seed artist if radio returned dry.
      if (added.isEmpty && seed.artists.isNotEmpty) {
        final fallbackRaw = await backend.callProvider(
          'metadata_provider',
          'searchTracks',
          args: ['${seed.artists} songs', 15],
          source: seed.source,
        );
        if (epoch != _queueEpoch ||
            tokenBeforeRecs != _loadToken ||
            _queue.isEmpty) {
          return;
        }
        if (fallbackRaw is List) {
          for (final item in fallbackRaw) {
            if (item is! Map) continue;
            final track = Track.fromJson(Map<String, dynamic>.from(item));
            if (track.id.isEmpty ||
                seen.contains(track.id) ||
                _playedHistoryIds.contains(track.id) ||
                isSuppressed(track)) {
              continue;
            }
            seen.add(track.id);
            added.add(track);
            if (added.length >= 8) break;
          }
        }
      }

      if (added.isEmpty) {
        _recommendationSeedId = seed.id;
        return;
      }

      if (_radioStartIndex < 0) {
        _radioStartIndex = _queue.length;
      }
      _queue.addAll(added);
      _recommendationSeedId = seed.id;

      // Keep queue list tidy by trimming very old played tracks from the front
      // when queue grows beyond 80 entries (never removes current or upcoming).
      if (_queue.length > 80 && _index > 25) {
        final trim = _index - 15;
        _queue.removeRange(0, trim);
        _index -= trim;
        if (_radioStartIndex >= 0) {
          _radioStartIndex = math.max(0, _radioStartIndex - trim);
        }
        _shuffleHistory.clear();
      }

      _publishQueue();
      _warmUpcomingArtwork();
      _prefetchUpcoming(_loadToken, _keepCacheIds());
      AppLog.instance.info(
        'player',
        'appended ${added.length} infinity tracks (queue=${_queue.length})',
      );
      notifyListeners();
    } catch (e) {
      AppLog.instance.warn('player', 'recommendations failed: $e');
    } finally {
      _loadingRecommendations = false;
    }
  }

  /// Pre-resolves and caches the next 3 upcoming tracks so skipping is instant.
  void _prefetchUpcoming(int token, Set<String> keep) {
    final backend = _backend;
    if (backend == null || _queue.isEmpty || token != _loadToken) return;
    final candidates = <Track>[];
    final total = _queue.length;
    final seen = <int>{};
    for (var step = 0;
        step < total && candidates.length < _prefetchAheadCount;
        step++) {
      final candidate = _index + 1 + step;
      final int next;
      if (candidate < total) {
        next = candidate;
      } else if (_loopMode == LoopMode.all || _shuffle) {
        next = candidate % total;
      } else {
        break;
      }
      if (next == _index || seen.contains(next)) continue;
      seen.add(next);
      candidates.add(_queue[next]);
    }

    final active = current;
    if (active == null || !isAppleMusicSource(active.source)) {
      unawaited(SongCacheManager.instance.evictExcept(keep));
    }
    // Chain sequentially so we don't overwhelm the QuickJS thread while still
    // downloading HLS segments in 6-way parallel per song!
    unawaited(() async {
      for (final t in candidates) {
        if (token != _loadToken) return;
        await _prefetchTrack(t, token, keep);
      }
    }());
  }

  Future<void> _prefetchTrack(Track track, int token, Set<String> keep) async {
    if (token != _loadToken) return;
    // Always warm artwork, palette mesh & lyrics/pronunciation even when audio
    // is already cached on disk so skipping to this track is instant everywhere.
    if (track.images.isNotEmpty) {
      ArtworkCache.instance.prefetchMany([track.images]);
      unawaited(ArtworkPaletteExtractor.instance.extract(track.images));
    }
    if (!track.id.startsWith('local:')) {
      // Do not prefetch lyrics or provider metadata for upcoming Apple tracks;
      // shared-account Apple API calls stay limited to the active playback.
      if (!isAppleMusicSource(track.source)) {
        unawaited(LyricsService.instance.prefetch(track));
        unawaited(_enrichTrack(track));
      }
    }
    if (track.id.startsWith('local:')) return;
    if (isAppleMusicSource(track.source)) {
      // Online streaming only: never resolve, pre-cache, or download Apple
      // Music tracks.
      return;
    }
    if (DownloadsManager.instance.isDownloadedSync(
      track.id,
      source: track.source,
    )) {
      return;
    }
    try {
      final quality = LibraryStore.instance.audioQuality;
      final cached = await SongCacheManager.instance.getCached(
        track.id,
        source: track.source,
      );
      if (token != _loadToken) return;
      // Still resolve StreamInfo if missing so Song Details & quick replay stay instant.
      final info = await _resolveStream(track, quality);
      if (token != _loadToken) return;
      if (cached != null) return;
      // Skip DRM-protected streams — they can't be cached as plain files.
      if (info.needsDrm) {
        AppLog.instance.debug(
          'cache',
          'prefetch skipped for DRM track ${track.id}',
        );
        return;
      }
      SongCacheManager.instance.prefetch(
        track.id,
        info,
        source: track.source,
        keep: keep,
      );
      AppLog.instance.info('cache', 'prefetch started for ${track.id}');
    } catch (e) {
      AppLog.instance.debug('cache', 'prefetch skipped for ${track.id}: $e');
    }
  }

  /// Enrich track metadata asynchronously and merge the result back into the
  /// live queue / now-playing state without blocking playback start.
  Future<void> _enrichTrack(Track track, {int? token}) async {
    if (track.id.isEmpty || track.id.startsWith('local:')) return;
    try {
      final enriched = await MetadataService.instance.enrich(track);
      if (jsonEncode(enriched.toJson()) == jsonEncode(track.toJson())) return;
      final index = _queue.indexWhere(
        (entry) => entry.id == track.id && entry.source == track.source,
      );
      if (index >= 0) {
        _queue[index] = _queue[index].mergeMissing(enriched);
      }
      final isCurrent = current != null &&
          current!.id == track.id &&
          current!.source == track.source &&
          (token == null || token == _loadToken);
      if (isCurrent && _index >= 0 && _index < _queue.length) {
        final merged = _queue[_index];
        _publishNowPlaying(merged);
        _scheduleSessionSave();
        LyricsService.instance.invalidateMiss(merged);
        unawaited(LyricsService.instance.prefetch(merged));
        unawaited(LibraryStore.instance.updateTrack(merged));
        notifyListeners();
      } else if (index >= 0) {
        unawaited(LibraryStore.instance.updateTrack(_queue[index]));
      }
    } catch (error) {
      AppLog.instance.debug('metadata', 'enrichment skipped: $error');
    }
  }

  Track? removeAt(int index) {
    if (index < 0 || index >= _queue.length) return null;
    final removed = _queue.removeAt(index);
    _shuffleHistory.clear();
    if (_radioStartIndex >= 0 && index < _radioStartIndex) {
      _radioStartIndex--;
    } else if (_radioStartIndex >= _queue.length) {
      _radioStartIndex = -1;
    }

    if (_queue.isEmpty) {
      _index = -1;
      _radioStartIndex = -1;
      _loading = false;
      _playIntent = false;
      _needsReload = false;
      _playingFromCache = false;
      _playingOffline = false;
      _error = null;
      _duration = Duration.zero;
      _lastPosition = Duration.zero;
      _lastBuffered = Duration.zero;
      _lastStreamInfo = null;
      _loadToken++;
      _queueEpoch++;
      unawaited(_stopNativePlayback());
      unawaited(_player.stop());
      _emitProgress(force: true);
      notifyListeners();
      _publishState();
      _publishQueue();
      return removed;
    }

    if (index < _index) {
      _index -= 1;
    } else if (index == _index) {
      if (_index >= _queue.length) _index = _queue.length - 1;
      _loadToken++;
      _loading = false;
      _error = null;
      final nextTrack = _queue[_index];
      _duration = nextTrack.durationMs > 0
          ? Duration(milliseconds: nextTrack.durationMs)
          : Duration.zero;
      if (_playIntent) {
        unawaited(_loadCurrent());
      } else {
        _needsReload = true;
        _playingFromCache = false;
        _playingOffline = false;
        _lastPosition = Duration.zero;
        _lastBuffered = Duration.zero;
        _lastStreamInfo = null;
        unawaited(_stopNativePlayback());
        unawaited(_player.stop());
        _processing = ProcessingState.idle;
        _emitProgress(force: true);
        _publishNowPlaying(nextTrack);
        _publishState();
      }
    }

    notifyListeners();
    _publishQueue();
    return removed;
  }

  void insertTrack(int index, Track track) {
    final safeIndex = index.clamp(0, _queue.length);
    _queue.insert(safeIndex, track);
    if (_index < 0) {
      _index = safeIndex;
    } else if (safeIndex <= _index) {
      _index += 1;
    }
    if (_radioStartIndex >= 0 && safeIndex <= _radioStartIndex) {
      _radioStartIndex += 1;
    }
    notifyListeners();
    _publishQueue();
  }

  void moveQueueItem(int oldIndex, int newIndex) {
    if (oldIndex < 0 || oldIndex >= _queue.length) return;
    var target = newIndex;
    if (target > oldIndex) target -= 1;
    target = target.clamp(0, _queue.length - 1);
    if (oldIndex == target) return;

    final moved = _queue.removeAt(oldIndex);
    _queue.insert(target, moved);

    if (_index == oldIndex) {
      _index = target;
    } else if (oldIndex < _index && target >= _index) {
      _index -= 1;
    } else if (oldIndex > _index && target <= _index) {
      _index += 1;
    }
    if (_radioStartIndex >= 0) {
      if (oldIndex < _radioStartIndex && target >= _radioStartIndex) {
        _radioStartIndex -= 1;
      } else if (oldIndex >= _radioStartIndex && target < _radioStartIndex) {
        _radioStartIndex += 1;
      }
    }
    _shuffleHistory.clear();
    _warmUpcomingArtwork();
    _prefetchUpcoming(_loadToken, _keepCacheIds());
    _publishQueue();
    notifyListeners();
  }

  /// Remove occurrences of a newly disliked track from the upcoming queue
  /// without interrupting whatever is currently playing.
  int removeDislikedFromUpcoming(String trackId) {
    if (trackId.isEmpty || _queue.isEmpty) return 0;
    var removed = 0;
    for (var i = _queue.length - 1; i > _index; i--) {
      if (_queue[i].id == trackId) {
        _queue.removeAt(i);
        if (_radioStartIndex >= 0 && i < _radioStartIndex) {
          _radioStartIndex--;
        }
        removed++;
      }
    }
    if (removed > 0) {
      if (_radioStartIndex >= _queue.length) _radioStartIndex = -1;
      _shuffleHistory.clear();
      _publishQueue();
      notifyListeners();
    }
    return removed;
  }

  void clearQueue({bool keepCurrent = true}) {
    _queueEpoch++;
    _shuffleHistory.clear();
    _radioStartIndex = -1;
    _regionUnavailableKeys.clear();
    if (keepCurrent && current != null) {
      final active = current!;
      _queue
        ..clear()
        ..add(active);
      _index = 0;
    } else {
      _queue.clear();
      _index = -1;
      _playIntent = false;
      _loading = false;
      _needsReload = false;
      _playingFromCache = false;
      _playingOffline = false;
      _error = null;
      _duration = Duration.zero;
      _lastPosition = Duration.zero;
      _lastBuffered = Duration.zero;
      _lastStreamInfo = null;
      _loadToken++;
      unawaited(_stopNativePlayback());
      unawaited(_player.stop());
      _processing = ProcessingState.idle;
      _emitProgress(force: true);
    }
    _publishQueue();
    _publishState();
    notifyListeners();
  }

  void _pushShuffleHistory(int index) {
    _shuffleHistory.add(index);
    if (_shuffleHistory.length > 50) {
      _shuffleHistory.removeAt(0);
    }
  }

  Future<void> next() {
    _regionUnavailableKeys.clear();
    return _advance(auto: false);
  }

  int? _nextIndex({Set<int> excluding = const {}, bool wrapAllowed = false}) {
    final total = _queue.length;
    if (total == 0) return null;

    if (_shuffle) {
      final candidates = <int>[
        for (var i = 0; i < total; i++)
          if (!excluding.contains(i) && (total == 1 || i != _index)) i,
      ];
      if (candidates.isEmpty) {
        if (total == 1 && !excluding.contains(0) && wrapAllowed) return 0;
        return null;
      }
      return candidates[math.Random().nextInt(candidates.length)];
    }

    var candidate = _index + 1;
    while (candidate < total) {
      if (!excluding.contains(candidate)) return candidate;
      candidate++;
    }

    if (wrapAllowed || _loopMode == LoopMode.all) {
      for (var i = 0; i < total; i++) {
        if (!excluding.contains(i)) return i;
      }
    }
    return null;
  }

  Future<void> _advance({
    required bool auto,
    Set<String>? excludedKeys,
  }) async {
    if (_queue.isEmpty) return;
    if (!auto) {
      _appleAuthPrompted = false;
      _captureOutgoingOutcome();
    }
    final previousIndex = _index;
    AppLog.instance.info(
      'player',
      '${auto ? 'auto-advance' : 'next'} from idx=$_index/${_queue.length} '
          'loop=$_loopMode shuffle=$_shuffle autoplay=$_autoplayRecommendations',
    );
    final failed = <int>{};
    if (excludedKeys != null && excludedKeys.isNotEmpty) {
      for (var i = 0; i < _queue.length; i++) {
        if (excludedKeys.contains(_trackIdentity(_queue[i]))) {
          failed.add(i);
        }
      }
    }
    while (true) {
      var next = _nextIndex(
        excluding: failed,
        wrapAllowed: _loopMode == LoopMode.all,
      );
      if (next == null) {
        // Infinity playback: always extend with fresh YT Music radio songs
        // when Autoplay is ON (even after an album/playlist ends!).
        if (_autoplayRecommendations) {
          final beforeLen = _queue.length;
          final epochBefore = _queueEpoch;
          final tokenBeforeRecs = _loadToken;
          await _ensureRecommendations(force: true);
          if (epochBefore != _queueEpoch ||
              tokenBeforeRecs != _loadToken ||
              (auto && !_playIntent)) {
            return;
          }
          next = _nextIndex(excluding: failed, wrapAllowed: false);
          if (next == null && _queue.length == beforeLen) {
            // If radio returned completely empty, loop the queue if >1 song so
            // music never goes dead silent.
            if (_queue.length > 1) {
              next = _nextIndex(excluding: failed, wrapAllowed: true);
            }
          }
        }
        if (next == null) {
          if (!auto && _queue.length > 1) {
            next = _nextIndex(excluding: failed, wrapAllowed: true);
          } else {
            AppLog.instance.info('player', 'queue finished');
            _playIntent = false;
            notifyListeners();
            _publishState();
            return;
          }
        }
      }

      if (next == null) {
        _playIntent = false;
        notifyListeners();
        _publishState();
        return;
      }
      if (previousIndex >= 0 && previousIndex != next) {
        _pushShuffleHistory(previousIndex);
      }
      _lastSkipDirection = 1;
      _index = next;
      final tokenBefore = _loadToken;
      final loaded = await _loadCurrent(
        autoAdvance: auto,
        fromAdvance: true,
      );
      if (loaded) return;
      if (!_playIntent || _loadToken != tokenBefore + 1) {
        return;
      }
      final regionFailed =
          _regionUnavailableKeys.contains(_trackIdentity(_queue[next]));
      if (!auto && !regionFailed) return;
      failed.add(next);
      final limit = math.min(_queue.length, _maxAutoSkip);
      if (failed.length >= limit) {
        AppLog.instance.warn(
          'player',
          'stopping auto-advance after ${failed.length} unplayable track(s)',
        );
        _playIntent = false;
        notifyListeners();
        _publishState();
        return;
      }
    }
  }

  Future<void> previous() async {
    if (_queue.isEmpty) return;
    _appleAuthPrompted = false;
    _regionUnavailableKeys.clear();
    if (_playbackPosition > const Duration(seconds: 4)) {
      await seek(Duration.zero);
      return;
    }
    if (_shuffle && _shuffleHistory.isNotEmpty) {
      final prev = _shuffleHistory.removeLast();
      if (prev >= 0 && prev < _queue.length) {
        _lastSkipDirection = -1;
        _index = prev;
        await _loadCurrent();
        return;
      }
    }
    if (_index > 0) {
      _lastSkipDirection = -1;
      _index--;
    } else if (_loopMode == LoopMode.all) {
      _lastSkipDirection = -1;
      _index = _queue.length - 1;
    } else {
      await seek(Duration.zero);
      return;
    }
    await _loadCurrent();
  }

  Future<void> toggle() => _playIntent ? pause() : play();

  Future<void> play() async {
    if (current == null) return;
    if (_loading) {
      _playIntent = true;
      notifyListeners();
      _publishState();
      return;
    }
    if (_needsReload || _processing == ProcessingState.idle) {
      _appleAuthPrompted = false;
      _regionUnavailableKeys.clear();
      await _loadCurrent();
      return;
    }
    if (_processing == ProcessingState.completed) {
      final token = ++_loadToken;
      final track = current!;
      final cached =
          (isAppleMusicSource(track.source) || track.id.startsWith('local:'))
              ? null
              : await SongCacheManager.instance.getCached(
                  track.id,
                  source: track.source,
                );
      if (token != _loadToken || current == null) return;
      if (cached != null && !_playingFromCache && !_playingOffline) {
        try {
          if (cached.isHls) {
            await _player.setAudioSource(
              HlsAudioSource(cached.uri, tag: track),
            );
          } else {
            await _player.setAudioSource(
              AudioSource.uri(cached.uri, tag: track),
            );
          }
          if (token != _loadToken) return;
          _playingFromCache = true;
        } catch (_) {
          try {
            await _player.seek(Duration.zero);
          } catch (_) {}
        }
      } else {
        try {
          if (_usingNativeDrm) {
            await NativeDrmPlayer.instance.seek(Duration.zero);
          } else {
            await _player.seek(Duration.zero);
          }
          _nativeCompletedHandled = false;
        } catch (error, stack) {
          _error = '$error';
          AppLog.instance.error(
            'player',
            'restart seek failed after completion',
            error,
            stack,
          );
        }
      }
      if (token != _loadToken) return;
    }
    _pauseAckDeadlineMs = 0;
    _playIntent = true;
    notifyListeners();
    _publishState();
    // If ExoPlayer is already actively playing (e.g., UI was out of sync),
    // avoid pausing/restarting the live audio stream. Native play() is
    // idempotent and state events lag behind commands, so call it directly.
    if (!_usingNativeDrm &&
        _player.playing &&
        _processing != ProcessingState.completed) {
      return;
    }
    await _startPlayback();
  }

  Future<void> pause() async {
    _startAckDeadlineMs = 0;
    _pauseAckDeadlineMs = DateTime.now().millisecondsSinceEpoch + 800;
    _playIntent = false;
    _scheduleSessionSave(immediate: true);
    notifyListeners();
    _publishState();
    try {
      if (_usingNativeDrm) {
        await NativeDrmPlayer.instance.pause();
      } else {
        await _player.pause();
      }
    } catch (error, stack) {
      AppLog.instance.error('player', 'player.pause() failed', error, stack);
    }
  }

  Future<void> stop() async {
    _startAckDeadlineMs = 0;
    _pauseAckDeadlineMs = DateTime.now().millisecondsSinceEpoch + 800;
    _playIntent = false;
    _loading = false;
    _regionUnavailableKeys.clear();
    _loadToken++;
    _scheduleSessionSave(immediate: true);
    try {
      if (_usingNativeDrm || _nativePreparing) {
        await _stopNativePlayback();
      }
      await _player.stop();
    } catch (error, stack) {
      AppLog.instance.error('player', 'player.stop() failed', error, stack);
    }
    _processing = ProcessingState.idle;
    _lastPosition = Duration.zero;
    _lastBuffered = Duration.zero;
    _emitProgress(force: true);
    notifyListeners();
    _publishState();
  }

  Future<void> enqueue(Track track) async {
    if (_queue.isEmpty) return playTrack(track);
    if (_radioStartIndex >= 0) {
      // Insert manual queue additions at the end of "Up next" (before Radio).
      _queue.insert(_radioStartIndex, track);
      _radioStartIndex++;
    } else {
      _queue.add(track);
    }
    _warmUpcomingArtwork();
    _publishQueue();
    notifyListeners();
  }

  Future<void> playNext(Track track) async {
    if (_queue.isEmpty || _index < 0) return playTrack(track);
    final insertAt = _index + 1;
    _queue.insert(insertAt, track);
    if (_radioStartIndex >= 0 && insertAt <= _radioStartIndex) {
      _radioStartIndex++;
    }
    _warmUpcomingArtwork();
    // Immediately start pre-caching the Play Next song!
    final token = _loadToken;
    unawaited(_prefetchTrack(track, token, _keepCacheIds()));
    _publishQueue();
    notifyListeners();
  }

  Future<void> seek(Duration position) async {
    try {
      var clamped = position < Duration.zero ? Duration.zero : position;
      if (_duration > Duration.zero && clamped > _duration) {
        clamped = _duration;
      }
      // Optimistically update progress immediately so scrubbers & synced lyrics
      // never snap back to the old position while ExoPlayer completes the seek.
      _lastPosition = clamped;
      _seekHoldUntilMs = DateTime.now().millisecondsSinceEpoch + 320;
      _emitProgress(force: true);
      if (_usingNativeDrm) {
        await NativeDrmPlayer.instance.seek(clamped);
      } else if (_processing != ProcessingState.idle) {
        await _player.seek(clamped);
      } else if (_pendingRestoreTrackId == current?.id) {
        _pendingRestorePosition = clamped;
      }
      _scheduleSessionSave();
    } catch (error, stack) {
      _seekHoldUntilMs = 0;
      AppLog.instance.error('player', 'seek failed', error, stack);
    }
    _publishState();
  }

  void setShuffle(bool enabled) {
    if (_shuffle == enabled) return;
    _shuffle = enabled;
    if (!_shuffle) _shuffleHistory.clear();
    _scheduleSessionSave();
    notifyListeners();
    _publishState();
  }

  void toggleShuffle() => setShuffle(!_shuffle);

  void setLoopMode(LoopMode mode) {
    if (_loopMode == mode) return;
    _loopMode = mode;
    _scheduleSessionSave();
    notifyListeners();
    _publishState();
  }

  void cycleLoopMode() {
    setLoopMode(switch (_loopMode) {
      LoopMode.off => LoopMode.all,
      LoopMode.all => LoopMode.one,
      LoopMode.one => LoopMode.off,
    });
  }

  /// Cycles notification playback mode in order:
  /// Repeat off -> Repeat all -> Repeat one -> Shuffle play -> Repeat off.
  void cycleNotificationPlaybackMode() {
    if (_shuffle) {
      _shuffle = false;
      _shuffleHistory.clear();
      _loopMode = LoopMode.off;
    } else {
      switch (_loopMode) {
        case LoopMode.off:
          _loopMode = LoopMode.all;
          break;
        case LoopMode.all:
          _loopMode = LoopMode.one;
          break;
        case LoopMode.one:
          _loopMode = LoopMode.off;
          _shuffle = true;
          break;
      }
    }
    _scheduleSessionSave();
    notifyListeners();
    _publishState();
  }

  /// Toggles liked/favorite status for the currently active track.
  Future<void> toggleLikeCurrent() async {
    final track = current;
    if (track == null) return;
    await LibraryStore.instance.toggleLike(track);
    _publishState();
  }

  MediaItem _mediaItemFor(Track track) => MediaItem(
        id: track.id,
        title: track.name,
        artist: track.artists,
        album: track.albumName,
        artUri: track.images.isNotEmpty
            ? Uri.tryParse(originalArtworkUrl(track.images))
            : null,
        duration: track.durationMs > 0
            ? Duration(milliseconds: track.durationMs)
            : null,
      );

  void _publishNowPlaying([Track? track]) {
    final item = track ?? current;
    if (item == null) return;
    audioHandler.mediaItem.add(_mediaItemFor(item));
    ArtworkCache.instance.pin(item.images);
  }

  void _syncListeningRecorder() {
    final active = current;
    final actuallyPlaying = active != null &&
        _playIntent &&
        !_loading &&
        _error == null &&
        _processing == ProcessingState.ready &&
        _playerIsPlaying;
    listeningRecorder.update(
      active == null ? null : ListeningTrack.fromTrack(active),
      playing: actuallyPlaying,
      ended: _processing == ProcessingState.completed,
    );
    if (actuallyPlaying) {
      _listeningFlushTimer ??= Timer.periodic(
        const Duration(seconds: 30),
        (_) => unawaited(listeningRecorder.flush()),
      );
    } else {
      _listeningFlushTimer?.cancel();
      _listeningFlushTimer = null;
      if (!listeningRecorder.idle) {
        unawaited(listeningRecorder.flush());
      }
    }
  }

  void _publishQueue() {
    audioHandler.queue.add(_queue.map(_mediaItemFor).toList());
    _scheduleSessionSave();
  }

  void _publishState() {
    final hasTrack = current != null;
    final AudioProcessingState state;
    if (_loading) {
      state = AudioProcessingState.loading;
    } else {
      state = switch (_processing) {
        ProcessingState.idle => AudioProcessingState.idle,
        ProcessingState.loading => AudioProcessingState.loading,
        ProcessingState.buffering => AudioProcessingState.buffering,
        ProcessingState.ready => AudioProcessingState.ready,
        ProcessingState.completed => AudioProcessingState.completed,
      };
    }
    final playing =
        _playIntent && hasTrack && state != AudioProcessingState.idle;
    final signature = '$state|$playing|idx=$_index|loading=$_loading';
    if (signature != _lastStateLog) {
      _lastStateLog = signature;
      AppLog.instance.info(
        'player',
        'state=$state playing=$playing '
            'track=${current?.id ?? '-'} idx=$_index/${_queue.length}',
      );
    }
    final liked = hasTrack && LibraryStore.instance.isLiked(current!.id);
    _lastPublishedLiked = liked;
    _syncListeningRecorder();
    final modeControl = _shuffle
        ? MediaControl.custom(
            androidIcon: 'drawable/ic_media_shuffle',
            label: 'Shuffle play',
            name: 'cycle_mode',
          )
        : switch (_loopMode) {
            LoopMode.off => MediaControl.custom(
                androidIcon: 'drawable/ic_media_repeat_off',
                label: 'Repeat off',
                name: 'cycle_mode',
              ),
            LoopMode.all => MediaControl.custom(
                androidIcon: 'drawable/ic_media_repeat_all',
                label: 'Repeat all',
                name: 'cycle_mode',
              ),
            LoopMode.one => MediaControl.custom(
                androidIcon: 'drawable/ic_media_repeat_one',
                label: 'Repeat one',
                name: 'cycle_mode',
              ),
          };
    final likeControl = MediaControl.custom(
      androidIcon: liked
          ? 'drawable/ic_media_heart_filled'
          : 'drawable/ic_media_heart_outline',
      label: liked ? 'Unlike' : 'Like',
      name: 'toggle_like',
    );
    final controls = <MediaControl>[
      modeControl,
      MediaControl.skipToPrevious,
      if (playing) MediaControl.pause else MediaControl.play,
      MediaControl.skipToNext,
      likeControl,
    ];
    final repeatMode = switch (_loopMode) {
      LoopMode.off => AudioServiceRepeatMode.none,
      LoopMode.all => AudioServiceRepeatMode.all,
      LoopMode.one => AudioServiceRepeatMode.one,
    };
    audioHandler.publishPlaybackState(
      PlaybackState(
        controls: controls,
        systemActions: const {
          MediaAction.seek,
          MediaAction.seekForward,
          MediaAction.seekBackward,
          MediaAction.play,
          MediaAction.pause,
          MediaAction.skipToNext,
          MediaAction.skipToPrevious,
          MediaAction.stop,
        },
        androidCompactActionIndices: const [1, 2, 3],
        processingState: state,
        playing: playing,
        updatePosition: _lastPosition,
        bufferedPosition:
            _usingNativeDrm ? _lastBuffered : _player.bufferedPosition,
        speed: _usingNativeDrm ? _speed : _player.speed,
        repeatMode: repeatMode,
        shuffleMode: _shuffle
            ? AudioServiceShuffleMode.all
            : AudioServiceShuffleMode.none,
        queueIndex: _index >= 0 ? _index : null,
      ),
    );
  }
}
