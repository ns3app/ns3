import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart' show ProcessingState;

import '../models.dart';
import '../services/artwork_palette.dart';
import '../services/lyric_models.dart';
import '../services/lyrics_service.dart';
import '../services/player_controller.dart';
import 'cover_art.dart';
import 'frosted_popup.dart';
import 'glow_button.dart';

/// Shared script detection for Urdu / Arabic / Persian shaping and RTL layout.
class LyricScripts {
  const LyricScripts._();

  static final RegExp urduArabic = RegExp(
    r'[\u0600-\u06FF\u0750-\u077F\u08A0-\u08FF\uFB50-\uFDFF\uFE70-\uFEFF]',
  );
  static final RegExp latin = RegExp(r'[A-Za-z]');
  static final RegExp indic = RegExp(r'[\u0900-\u0DFF]');
  static final RegExp combiningMarks = RegExp(
    r'[\u0900-\u0903\u093A-\u094F\u0951-\u0957\u0962\u0963'
    r'\u0981-\u0983\u09BC\u09BE-\u09CD\u09D7\u09E2\u09E3'
    r'\u0A01-\u0A03\u0A3C\u0A3E-\u0A4D\u0A70\u0A71'
    r'\u0A81-\u0A83\u0ABC\u0ABE-\u0ACD\u0B01-\u0B03\u0B3C\u0B3E-\u0B4D'
    r'\u0B82\u0BBE-\u0BCD\u0C00-\u0C03\u0C3E-\u0C4D'
    r'\u0C81-\u0C83\u0CBC\u0CBE-\u0CCD\u0D00-\u0D03\u0D3E-\u0D4D'
    r'\u0300-\u036F\u064B-\u065F\u0670]',
  );

  static bool hasUrdu(String text) => urduArabic.hasMatch(text);
  static bool hasIndic(String text) => indic.hasMatch(text);
  static int baseCharCount(String text) =>
      text.replaceAll(combiningMarks, '').length;

  static bool isRtl(String text) {
    final rtl = urduArabic.allMatches(text).length;
    if (rtl == 0) return false;
    return rtl >= latin.allMatches(text).length;
  }

  static bool isMarker(String text) {
    final t = text.trim();
    return t.isEmpty || t == '♪' || t == '♫' || t == '🎵' || t == '...';
  }

  static const List<String> urduFallback = [
    'Noto Sans Arabic',
    'Noto Nastaliq Urdu',
    'Jameel Noori Nastaleeq',
    'Noto Naskh Arabic',
    'Geeza Pro',
  ];
}

/// Which script gets the large type — mirrors Apple Music's
/// Settings > Apps > Music > Larger Text.
enum LyricLargerText { lyrics, pronunciation }

/// Design tokens for the Apple Music live-lyrics surface.
class LyricLook {
  const LyricLook._();

  static const String family = 'Inter';
  static const List<String> fallback = [
    'SF Pro Display',
    'SF Pro Text',
    'Roboto',
    'Noto Sans',
  ];

  static const FontWeight weight = FontWeight.w700;
  static const double height = 1.16;
  static const double tracking = -0.5;
  static const double blockGap = 20.0;
  static const double unlitAlpha = 0.36;
  static const double anchor = 0.24;

  static const double dotSize = 12.0;
  static const double dotGap = 10.0;
  static const double dotPadV = 10.0;

  /// Background-vocal (`ttm:role="x-bg"`) presentation.
  static const double bgScale = 0.72;
  static const double bgIndent = 28.0;

  static const Color sheet = Color(0xFF1C1C1E);
  static const Color ink = Color(0xFF0E0E10);

  static double fontSize({required bool fullscreen, required bool urdu}) =>
      (fullscreen ? 36.0 : 33.0) + (urdu ? 2.0 : 0.0);

  static double secondarySize({required bool fullscreen, required bool urdu}) =>
      (fullscreen ? 18.0 : 16.5) + (urdu ? 0.5 : 0.0);

  static List<String> familyFallback(bool urdu) =>
      urdu ? LyricScripts.urduFallback : fallback;

  static String? familyFor(bool urdu) => urdu ? 'Noto Sans Arabic' : family;

  /// Blur is disabled in the scrolling list to avoid per-line offscreen GPU
  /// passes; depth-of-field is conveyed via the crisp opacity + scale ladder.
  static double blurFor(int d, {required bool past}) => 0.0;

  static double opacityFor(int d, {required bool past}) {
    if (d == 0) return 1.0;
    if (past) return d == 1 ? 0.26 : 0.16;
    switch (d) {
      case 1:
        return 0.50;
      case 2:
        return 0.36;
      case 3:
        return 0.26;
      default:
        return 0.20;
    }
  }

  static TextStyle ui({
    required double size,
    required FontWeight weight,
    required Color color,
    bool urdu = false,
    double letterSpacing = 0.0,
    double lineHeight = 1.2,
  }) {
    return TextStyle(
      color: color,
      fontFamily: familyFor(urdu),
      fontFamilyFallback: familyFallback(urdu),
      fontSize: urdu ? size + 1.0 : size,
      fontWeight: urdu && weight.value >= FontWeight.w700.value
          ? FontWeight.w700
          : weight,
      letterSpacing: urdu ? 0.0 : letterSpacing,
      height: urdu ? 1.48 : lineHeight,
    );
  }
}

/// Apple Music-style live synchronized lyrics with full TTML support:
/// word/syllable karaoke sweep, background vocals rendered as smaller offset
/// lines that sing concurrently, and duet agents laid out on opposite sides.
class LiveLyricsView extends StatefulWidget {
  final Track track;
  final ArtworkPalette palette;
  final bool fullscreen;
  final bool showHeader;
  final VoidCallback? onToggleFullscreen;
  final VoidCallback? onClose;
  final ValueListenable<bool>? isFullyExpanded;

  const LiveLyricsView({
    super.key,
    required this.track,
    required this.palette,
    this.fullscreen = false,
    this.showHeader = true,
    this.onToggleFullscreen,
    this.onClose,
    this.isFullyExpanded,
  });

  @override
  State<LiveLyricsView> createState() => _LiveLyricsViewState();
}

class _LiveLyricsViewState extends State<LiveLyricsView>
    with SingleTickerProviderStateMixin {
  final ScrollController _scroll = ScrollController();
  final Map<int, GlobalKey> _lineKeys = {};
  final Map<int, List<LyricWord>> _pronWordsCache = {};
  final ValueNotifier<int> _positionMs = ValueNotifier<int>(0);
  final Stopwatch _clock = Stopwatch();
  late final Ticker _clockTicker;
  int _anchorPosMs = 0;

  SyncedLyrics? _lyrics;
  List<String>? _pronunciations;
  List<String>? _translations;

  // TTML indexes: lead lines drive the anchor; bg lines hang off a lead anchor.
  List<int> _leadIdx = const [];
  Map<int, int> _leadPos = const {};
  Map<int, int> _bgAnchor = const {};
  Set<int> _agentFirstLines = const {};

  bool _loading = true;
  bool _hasNonLatin = false;
  bool _pronunciationVisible = true;
  bool _translationVisible = false;
  bool _hideOriginal = true;
  bool _loadingPronunciation = false;
  bool _loadingTranslation = false;
  bool _pronunciationFailed = false;
  bool _translationFailed = false;
  LyricLargerText _largerText = LyricLargerText.lyrics;

  int _activeLeadPos = -1;
  int _activeIndex = -1;
  bool _inMusicBreak = false;
  Set<int> _activeLeadSet = const {};
  Set<int> _activeBgSet = const {};
  int _lastTickNotifyMs = -1;
  bool _userScrolling = false;
  Timer? _resumeScrollTimer;
  String? _loadedTrackKey;

  int? _seekPendingMs;
  final Stopwatch _seekClock = Stopwatch();

  void _safeSetState(VoidCallback fn) {
    if (!mounted) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(fn);
      });
    } else {
      setState(fn);
    }
  }

  @override
  void initState() {
    super.initState();
    _anchorPosMs =
        PlayerController.instance.progress.value.position.inMilliseconds;
    _clock
      ..reset()
      ..start();
    _positionMs.value = _anchorPosMs;
    _clockTicker = createTicker(_onClockTick);
    _loadForTrack(widget.track);
    PlayerController.instance.progress.addListener(_onProgressChanged);
    PlayerController.instance.addListener(_syncClockState);
    _syncClockState();
  }

  int get _authoritativePosMs =>
      _seekPendingMs ??
      PlayerController.instance.progress.value.position.inMilliseconds;

  String _identityFor(Track track) =>
      LyricsService.cacheKey(track.id, source: track.source);

  bool _isCurrentTrack([Track? track]) {
    final target = track ?? widget.track;
    final current = PlayerController.instance.current;
    return current != null &&
        current.id == target.id &&
        current.source == target.source;
  }

  void _syncClockState() {
    if (!mounted) return;
    final shouldTick = PlayerController.instance.playing &&
        !PlayerController.instance.loading &&
        _isCurrentTrack() &&
        _lyrics?.isSynced == true;
    if (shouldTick) {
      final pos = _authoritativePosMs;
      _anchorPosMs = pos;
      _clock
        ..reset()
        ..start();
      if (pos != _positionMs.value) {
        _lastTickNotifyMs = pos;
        _positionMs.value = pos;
      }
      if (!_clockTicker.isActive) _clockTicker.start();
    } else if (_clockTicker.isActive) {
      _clockTicker.stop();
      _clock.stop();
    }
  }

  bool get _needsHighFreqPosition {
    final lyrics = _lyrics;
    if (lyrics == null || !lyrics.isSynced) return false;
    if (_activeIndex < 0) return _hasIntroGap(lyrics);
    if (_activeBgSet.isNotEmpty) return true;
    for (final idx in _activeLeadSet) {
      final line = lyrics.lines[idx];
      if (line.words.isNotEmpty || LyricScripts.isMarker(line.text)) {
        return true;
      }
    }
    final line = lyrics.lines[_activeIndex];
    if (line.words.isNotEmpty || LyricScripts.isMarker(line.text)) return true;
    for (var i = _activeIndex + 1; i < lyrics.lines.length; i++) {
      final next = lyrics.lines[i];
      if (next.isInstrumentalGap || LyricScripts.isMarker(next.text)) {
        return true;
      }
      if (next.isLead) break;
    }
    return lyrics.hasBackgroundVocals;
  }

  void _onClockTick(Duration _) {
    if (!mounted) return;
    final player = PlayerController.instance;
    if (!player.playing || player.loading || !_isCurrentTrack()) {
      if (_clockTicker.isActive) _clockTicker.stop();
      _clock.stop();
      return;
    }
    final speed = player.speed;
    final elapsedMs = (_clock.elapsedMilliseconds * speed).round();
    final maxDrift =
        player.processingState == ProcessingState.ready ? 850 : 250;
    final predicted = _anchorPosMs + elapsedMs.clamp(0, maxDrift);
    _updateActiveIndex(predicted);
    if (_needsHighFreqPosition) {
      // Cap per-word karaoke updates to ~60Hz for liquid sweep without burning
      // 120Hz ShaderMask passes on high-refresh Android displays.
      if (predicted > _positionMs.value ||
          (_positionMs.value - predicted) > 250) {
        if (_lastTickNotifyMs < 0 ||
            (predicted - _lastTickNotifyMs).abs() >= 16) {
          _lastTickNotifyMs = predicted;
          _positionMs.value = predicted;
        }
      }
    }
  }

  void _onProgressChanged() {
    if (!mounted) return;
    if (!_isCurrentTrack() || PlayerController.instance.loading) return;
    final ms = PlayerController.instance.progress.value.position.inMilliseconds;

    if (_seekPendingMs != null) {
      final settled = (ms - _seekPendingMs!).abs() < 400 ||
          _seekClock.elapsedMilliseconds > 1200;
      if (!settled) return;
      _seekPendingMs = null;
      _seekClock.stop();
    }

    _anchorPosMs = ms;
    _clock
      ..reset()
      ..start();
    if (ms != _positionMs.value) {
      _lastTickNotifyMs = ms;
      _positionMs.value = ms;
    }
    _updateActiveIndex(ms);
  }

  int _speakEndOf(LyricLine line) {
    if (line.words.isNotEmpty) {
      final lastWordEnd = line.words.last.endMs;
      if (lastWordEnd > line.startMs) return lastWordEnd;
    }
    return line.endMs;
  }

  bool _setsEqual(Set<int> a, Set<int> b) =>
      a.length == b.length && a.containsAll(b);

  Set<int> _computeActiveBgSet(SyncedLyrics lyrics, int ms) {
    if (!lyrics.isSynced) return const {};
    final out = <int>{};
    for (var i = 0; i < lyrics.lines.length; i++) {
      final l = lyrics.lines[i];
      if (!l.isBackground) continue;
      if (ms >= l.startMs - 180 && ms < _speakEndOf(l) + 180) {
        out.add(i);
      }
    }
    return out;
  }

  bool _computeInMusicBreak(
    SyncedLyrics lyrics,
    int ms,
    int activeIndex, {
    required bool hasBgNow,
  }) {
    if (!lyrics.isSynced || activeIndex < 0) return false;
    for (var i = activeIndex + 1; i < lyrics.lines.length; i++) {
      final next = lyrics.lines[i];
      if (next.isInstrumentalGap || LyricScripts.isMarker(next.text)) {
        final gapEnd = next.endMs > next.startMs
            ? next.endMs
            : (i + 1 < lyrics.lines.length
                ? lyrics.lines[i + 1].startMs
                : next.startMs + 4000);
        final cutoff = gapEnd - 90 > next.startMs ? gapEnd - 90 : gapEnd;
        if (ms >= next.startMs && ms < cutoff) {
          return !hasBgNow;
        }
      }
      if (next.isLead) break;
    }
    if (_leadIdx.isNotEmpty && activeIndex == _leadIdx.last) {
      final lastLine = lyrics.lines[activeIndex];
      final speakEnd = _speakEndOf(lastLine);
      if (speakEnd > lastLine.startMs && ms >= speakEnd + 600) {
        return !hasBgNow;
      }
    }
    return false;
  }

  Set<int> _computeActiveLeadSet(
    SyncedLyrics lyrics,
    int ms,
    int anchorIndex, {
    required bool anchorInBreak,
  }) {
    if (!lyrics.isSynced || anchorIndex < 0) return const {};
    final anchor = lyrics.lines[anchorIndex];
    final anchorSpeakEnd = _speakEndOf(anchor);
    final out = <int>{};
    if (!anchorInBreak) out.add(anchorIndex);

    // Include any other lead lines genuinely overlapping the anchor (duet
    // harmonies, simultaneous call-and-response, or identical LRC timestamps).
    for (final li in _leadIdx) {
      if (li == anchorIndex) continue;
      final l = lyrics.lines[li];
      final speakEnd = _speakEndOf(l);
      final sameStart = (l.startMs - anchor.startMs).abs() <= 150;
      if (sameStart) {
        final effectiveEnd =
            speakEnd <= l.startMs + 250 ? anchorSpeakEnd : speakEnd;
        if (ms >= l.startMs - 90 && ms < effectiveEnd - 50) {
          out.add(li);
        }
      } else if (l.startMs < anchor.startMs &&
          speakEnd > anchor.startMs + 250 &&
          ms >= l.startMs - 90 &&
          ms < speakEnd - 50) {
        out.add(li);
      }
    }
    return out;
  }

  /// Lead-lines-only neighbour walk; background vocals never move the anchor.
  void _updateActiveIndex(int ms) {
    final lyrics = _lyrics;
    if (lyrics == null || !lyrics.isSynced || _leadIdx.isEmpty) return;
    var p = _activeLeadPos;
    while (p + 1 < _leadIdx.length &&
        ms >= lyrics.lines[_leadIdx[p + 1]].startMs - 90) {
      p++;
    }
    while (p >= 0 && ms < lyrics.lines[_leadIdx[p]].startMs - 90) {
      p--;
    }
    final lineIndex = p >= 0 ? _leadIdx[p] : -1;
    final activeBgs = _computeActiveBgSet(lyrics, ms);
    final inBreak = _computeInMusicBreak(
      lyrics,
      ms,
      lineIndex,
      hasBgNow: activeBgs.isNotEmpty,
    );
    final activeLeads = _computeActiveLeadSet(
      lyrics,
      ms,
      lineIndex,
      anchorInBreak: inBreak,
    );
    if (p == _activeLeadPos &&
        inBreak == _inMusicBreak &&
        _setsEqual(activeLeads, _activeLeadSet) &&
        _setsEqual(activeBgs, _activeBgSet)) {
      return;
    }
    final lineChanged = p != _activeLeadPos;
    _safeSetState(() {
      _activeLeadPos = p;
      _activeIndex = lineIndex;
      _inMusicBreak = inBreak;
      _activeLeadSet = activeLeads;
      _activeBgSet = activeBgs;
    });
    if (lineChanged && !_userScrolling && lineIndex >= 0) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _scrollToLine(lineIndex),
      );
    }
  }

  @override
  void didUpdateWidget(LiveLyricsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.track.id != widget.track.id ||
        oldWidget.track.source != widget.track.source) {
      _loadForTrack(widget.track);
    }
  }

  @override
  void dispose() {
    PlayerController.instance.removeListener(_syncClockState);
    PlayerController.instance.progress.removeListener(_onProgressChanged);
    _clockTicker.dispose();
    _clock.stop();
    _seekClock.stop();
    _resumeScrollTimer?.cancel();
    _positionMs.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _indexLines(SyncedLyrics d) {
    final lead = <int>[];
    final pos = <int, int>{};
    for (var i = 0; i < d.lines.length; i++) {
      final l = d.lines[i];
      if (l.isLead && !l.isInstrumentalGap) {
        pos[i] = lead.length;
        lead.add(i);
      }
    }
    final anchor = <int, int>{};
    final firsts = <int>{};
    final seenAgents = <String>{};
    for (var i = 0; i < d.lines.length; i++) {
      final l = d.lines[i];
      if (l.isLead && !l.isInstrumentalGap) {
        final id = l.agentId;
        if (id != null && !seenAgents.contains(id)) {
          seenAgents.add(id);
          firsts.add(i);
        }
        continue;
      }
      if (!l.isBackground) continue;
      var best = -1;
      for (final li in lead) {
        if (d.lines[li].overlaps(l)) {
          best = li;
          break;
        }
        if (li < i) best = li;
      }
      if (best >= 0) anchor[i] = best;
    }
    _leadIdx = lead;
    _leadPos = pos;
    _bgAnchor = anchor;
    _agentFirstLines = firsts;
  }

  Future<void> _loadForTrack(Track track) async {
    final requestedKey = _identityFor(track);
    _loadedTrackKey = requestedKey;
    _seekPendingMs = null;
    _seekClock.stop();
    _resumeScrollTimer?.cancel();
    _lastTickNotifyMs = -1;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _loadedTrackKey != requestedKey) return;
      if (_scroll.hasClients && _scroll.offset != 0.0) {
        _scroll.jumpTo(0.0);
      }
    });
    setState(() {
      _loading = true;
      _lyrics = null;
      _pronunciations = null;
      _translations = null;
      _hasNonLatin = false;
      _loadingPronunciation = false;
      _loadingTranslation = false;
      _pronunciationFailed = false;
      _translationFailed = false;
      _hideOriginal = true;
      _translationVisible = false;
      _leadIdx = const [];
      _leadPos = const {};
      _bgAnchor = const {};
      _agentFirstLines = const {};
      _activeLeadPos = -1;
      _activeIndex = -1;
      _inMusicBreak = false;
      _activeLeadSet = const {};
      _activeBgSet = const {};
      _userScrolling = false;
      _lineKeys.clear();
      _pronWordsCache.clear();
    });

    final data = await LyricsService.instance.load(track);
    if (!mounted || _loadedTrackKey != _identityFor(track)) return;

    final nonLatin =
        data.hasLyrics && LyricsService.hasNonLatinScript(data.plainText);
    // Use PlayerController's normalized progress snapshot (reset immediately on
    // song change) instead of raw ExoPlayer position, which can still hold the
    // previous track's timestamp while the new track loads.
    final player = PlayerController.instance;
    final rawPos = _isCurrentTrack(track) && !player.loading
        ? player.progress.value.position.inMilliseconds
        : 0;
    final maxDur = track.durationMs > 0 ? track.durationMs : 0;
    final currentPos = (maxDur > 0 && rawPos > maxDur) ? 0 : rawPos;
    _anchorPosMs = currentPos;
    _clock
      ..reset()
      ..start();
    _lastTickNotifyMs = currentPos;
    _positionMs.value = currentPos;
    _indexLines(data);
    final initialPos =
        data.isSynced ? _findActiveLeadPos(currentPos, data) : -1;

    setState(() {
      _lyrics = data;
      _hasNonLatin = nonLatin;
      _loading = false;
      _activeLeadPos = initialPos;
      _activeIndex = initialPos >= 0 ? _leadIdx[initialPos] : -1;
      _activeBgSet = _computeActiveBgSet(data, currentPos);
      _inMusicBreak = _computeInMusicBreak(
        data,
        currentPos,
        _activeIndex,
        hasBgNow: _activeBgSet.isNotEmpty,
      );
      _activeLeadSet = _computeActiveLeadSet(
        data,
        currentPos,
        _activeIndex,
        anchorInBreak: _inMusicBreak,
      );
    });
    _syncClockState();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _loadedTrackKey != _identityFor(track)) return;
      if (_activeIndex > 0) {
        _scrollToLine(_activeIndex, instant: true);
      } else if (_scroll.hasClients && _scroll.offset != 0.0) {
        _scroll.jumpTo(0.0);
      }
    });
    if (nonLatin && _pronunciationVisible) {
      unawaited(_fetchPronunciation(track.id, data, source: track.source));
    }
  }

  Future<void> _fetchPronunciation(
    String trackId,
    SyncedLyrics lyrics, {
    String source = '',
  }) async {
    if (_loadingPronunciation || _pronunciations != null) return;
    setState(() {
      _loadingPronunciation = true;
      _pronunciationFailed = false;
    });
    final result = await LyricsService.instance.pronounce(
      trackId,
      lyrics,
      source: source,
    );
    if (!mounted ||
        _loadedTrackKey != LyricsService.cacheKey(trackId, source: source) ||
        !identical(_lyrics, lyrics)) {
      return;
    }
    setState(() {
      _pronunciations = result;
      _pronunciationFailed = result == null;
      _pronWordsCache.clear();
      _loadingPronunciation = false;
    });
    if (result != null && !_userScrolling && _activeIndex > 0) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _scrollToLine(_activeIndex),
      );
    }
  }

  Future<void> _fetchTranslation(
    String trackId,
    SyncedLyrics lyrics, {
    String source = '',
  }) async {
    if (_loadingTranslation || _translations != null) return;
    setState(() {
      _loadingTranslation = true;
      _translationFailed = false;
    });
    final result = await LyricsService.instance.translate(
      trackId,
      lyrics,
      source: source,
    );
    if (!mounted ||
        _loadedTrackKey != LyricsService.cacheKey(trackId, source: source) ||
        !identical(_lyrics, lyrics)) {
      return;
    }
    setState(() {
      _translations = result;
      _translationFailed = result == null;
      _loadingTranslation = false;
    });
  }

  bool get _hasPronunciation =>
      _pronunciations != null && _pronunciations!.any((s) => s.isNotEmpty);

  bool get _hasTranslation =>
      _translations != null && _translations!.any((s) => s.isNotEmpty);

  bool get _hasSecondary =>
      (_pronunciationVisible && _hasPronunciation) ||
      (_translationVisible && _hasTranslation);

  void _togglePronunciation() {
    HapticFeedback.selectionClick();
    final next = !_pronunciationVisible;
    setState(() {
      _pronunciationVisible = next;
      if (!next && !_translationVisible) _hideOriginal = false;
      if (next) _translationVisible = false;
    });
    final lyrics = _lyrics;
    if (next && lyrics != null && _pronunciations == null) {
      unawaited(_fetchPronunciation(widget.track.id, lyrics,
          source: widget.track.source));
    }
  }

  void _toggleTranslation() {
    HapticFeedback.selectionClick();
    final next = !_translationVisible;
    setState(() {
      _translationVisible = next;
      if (!next && !_pronunciationVisible) _hideOriginal = false;
      if (next) {
        _pronunciationVisible = false;
        _hideOriginal = false;
      }
    });
    final lyrics = _lyrics;
    if (next && lyrics != null && _translations == null) {
      unawaited(_fetchTranslation(widget.track.id, lyrics,
          source: widget.track.source));
    }
  }

  int _findActiveLeadPos(int ms, [SyncedLyrics? source]) {
    final lyrics = source ?? _lyrics;
    if (lyrics == null || !lyrics.isSynced) return -1;
    var best = -1;
    for (var p = 0; p < _leadIdx.length; p++) {
      if (ms >= lyrics.lines[_leadIdx[p]].startMs - 90) {
        best = p;
      } else {
        break;
      }
    }
    return best;
  }

  int _distanceFor(int index) {
    final line = _lyrics!.lines[index];
    final p = line.isLead
        ? (_leadPos[index] ?? index)
        : (_leadPos[_bgAnchor[index] ?? -1] ?? index);
    // During intro music before line 0 begins (_activeLeadPos == -1), shift
    // distances by +1 so no lyric line lights up at active opacity (1.0)
    // while the intro dots are still playing.
    if (_activeLeadPos < 0) return p + 1;
    if (_activeLeadSet.contains(index)) return 0;
    if (_inMusicBreak && index == _activeIndex) return 1;
    return (p - _activeLeadPos).abs();
  }

  bool _isPastFor(int index) {
    if (_activeLeadPos < 0) return false;
    if (_activeLeadSet.contains(index)) return false;
    if (_inMusicBreak && index == _activeIndex) return true;
    final line = _lyrics!.lines[index];
    final p = line.isLead
        ? (_leadPos[index] ?? 0)
        : (_leadPos[_bgAnchor[index] ?? -1] ?? _activeLeadPos);
    return p < _activeLeadPos;
  }

  GlobalKey _keyFor(int index) =>
      _lineKeys.putIfAbsent(index, () => GlobalKey());

  void _scrollToLine(int index, {bool instant = false, int retry = 0}) {
    if (!mounted || !_scroll.hasClients) return;
    final ctx = _lineKeys[index]?.currentContext;
    if (ctx == null) {
      final total = _lyrics?.lines.length ?? 0;
      if (instant && total > 0 && retry < 2) {
        final approx = (index / total) * _scroll.position.maxScrollExtent;
        _scroll.jumpTo(approx.clamp(0.0, _scroll.position.maxScrollExtent));
        final expectedTrack = _loadedTrackKey;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_loadedTrackKey == expectedTrack) {
            _scrollToLine(index, instant: instant, retry: retry + 1);
          }
        });
      }
      return;
    }
    final renderBox = ctx.findRenderObject() as RenderBox?;
    if (renderBox == null || !renderBox.attached) return;
    final viewport = RenderAbstractViewport.of(renderBox);
    final target =
        viewport.getOffsetToReveal(renderBox, LyricLook.anchor).offset;
    final clamped = target.clamp(0.0, _scroll.position.maxScrollExtent);
    if ((_scroll.offset - clamped).abs() < 1.5) return;
    if (instant) {
      _scroll.jumpTo(clamped);
    } else {
      _scroll.animateTo(
        clamped,
        duration: const Duration(milliseconds: 520),
        curve: const Cubic(0.22, 1.0, 0.36, 1.0),
      );
    }
  }

  List<LyricWord> _pronWordsFor(
    int index,
    String pronunciation,
    List<LyricWord> originalWords,
  ) {
    final cached = _pronWordsCache[index];
    if (cached != null) return cached;
    final tokens =
        pronunciation.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    if (tokens.isEmpty || originalWords.isEmpty) return const [];
    final List<LyricWord> words;
    if (tokens.length == originalWords.length) {
      words = [
        for (var i = 0; i < tokens.length; i++)
          LyricWord(
            text: tokens[i],
            startMs: originalWords[i].startMs,
            endMs: originalWords[i].endMs,
          ),
      ];
    } else {
      final startMs = originalWords.first.startMs;
      final endMs = originalWords.last.endMs;
      final span = (endMs - startMs).clamp(180, 12000);
      final weights = tokens.map((w) => w.length + 1.4).toList();
      final totalW = weights.fold<double>(0, (s, w) => s + w);
      words = [];
      var cursor = startMs.toDouble();
      for (var i = 0; i < tokens.length; i++) {
        final dur = span * (weights[i] / totalW);
        words.add(
          LyricWord(
            text: tokens[i],
            startMs: cursor.round(),
            endMs: i == tokens.length - 1
                ? (startMs + span)
                : (cursor + dur).round(),
          ),
        );
        cursor += dur;
      }
    }
    _pronWordsCache[index] = words;
    return words;
  }

  String _secondaryFor(int index, String original) {
    if (_translationVisible &&
        _translations != null &&
        index < _translations!.length) {
      final t = _translations![index];
      if (t.isNotEmpty && t.toLowerCase() != original.toLowerCase()) return t;
    }
    if (_pronunciationVisible &&
        _pronunciations != null &&
        index < _pronunciations!.length) {
      final p = _pronunciations![index];
      if (p.isNotEmpty && p.toLowerCase() != original.toLowerCase()) return p;
    }
    return '';
  }

  void _openTextOptionsSheet() {
    HapticFeedback.selectionClick();
    showFrostedPopup<void>(
      context: context,
      backgroundColor: LyricLook.sheet,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (sheetCtx) => StatefulBuilder(
        builder: (sheetCtx, refresh) {
          void apply(VoidCallback fn) {
            if (mounted) setState(fn);
            refresh(() {});
          }

          final canHide = _hasSecondary;
          return SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 22),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Translation & Pronunciation',
                    style: LyricLook.ui(
                      size: 19,
                      weight: FontWeight.w700,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 10),
                  _LyricOptionRow(
                    icon: Icons.abc_rounded,
                    label: 'Show Pronunciation',
                    checked: _pronunciationVisible,
                    busy: _loadingPronunciation,
                    onTap: () => apply(_togglePronunciation),
                  ),
                  _LyricOptionRow(
                    icon: Icons.translate_rounded,
                    label: 'Show Translation',
                    checked: _translationVisible,
                    busy: _loadingTranslation,
                    onTap: () => apply(_toggleTranslation),
                  ),
                  _LyricOptionRow(
                    icon: Icons.visibility_off_outlined,
                    label: 'Hide Original',
                    checked: _hideOriginal && canHide,
                    enabled: canHide,
                    onTap: () => apply(() => _hideOriginal = !_hideOriginal),
                  ),
                  if (_pronunciationFailed && _pronunciationVisible)
                    _LyricOptionRow(
                      icon: Icons.refresh_rounded,
                      label: 'Pronunciation unavailable — Retry',
                      checked: false,
                      tone: const Color(0xFFFFB340),
                      onTap: () {
                        final lyrics = _lyrics;
                        final target = widget.track;
                        Navigator.of(sheetCtx).pop();
                        if (lyrics != null &&
                            _loadedTrackKey == _identityFor(target)) {
                          unawaited(
                            _fetchPronunciation(target.id, lyrics,
                                source: target.source),
                          );
                        }
                      },
                    ),
                  if (_translationFailed && _translationVisible)
                    _LyricOptionRow(
                      icon: Icons.refresh_rounded,
                      label: 'Translation unavailable — Retry',
                      checked: false,
                      tone: const Color(0xFFFFB340),
                      onTap: () {
                        final lyrics = _lyrics;
                        final target = widget.track;
                        Navigator.of(sheetCtx).pop();
                        if (lyrics != null &&
                            _loadedTrackKey == _identityFor(target)) {
                          unawaited(_fetchTranslation(target.id, lyrics,
                              source: target.source));
                        }
                      },
                    ),
                  const Divider(color: Color(0x26FFFFFF), height: 20),
                  Padding(
                    padding: const EdgeInsets.only(left: 2, bottom: 4),
                    child: Text(
                      'LARGER TEXT',
                      style: LyricLook.ui(
                        size: 11.5,
                        weight: FontWeight.w700,
                        color: Colors.white.withValues(alpha: 0.45),
                        letterSpacing: 0.8,
                      ),
                    ),
                  ),
                  _LyricOptionRow(
                    icon: Icons.lyrics_outlined,
                    label: 'Lyrics',
                    checked: _largerText == LyricLargerText.lyrics,
                    enabled: canHide,
                    onTap: () =>
                        apply(() => _largerText = LyricLargerText.lyrics),
                  ),
                  _LyricOptionRow(
                    icon: Icons.record_voice_over_outlined,
                    label: 'Pronunciation',
                    checked: _largerText == LyricLargerText.pronunciation,
                    enabled: canHide,
                    onTap: () => apply(
                        () => _largerText = LyricLargerText.pronunciation),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  void _openSourcePickerSheet() {
    HapticFeedback.selectionClick();
    final target = widget.track;
    final targetKey = _identityFor(target);
    showFrostedPopup<void>(
      context: context,
      backgroundColor: LyricLook.sheet,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (_) => _LyricsSourceSheet(
        track: target,
        currentLyrics: _lyrics,
        onSelect: (chosen) {
          if (!mounted || _loadedTrackKey != targetKey) return;
          _applySelectedLyrics(chosen);
        },
      ),
    );
  }

  void _applySelectedLyrics(SyncedLyrics chosen) {
    LyricsService.instance.selectLyrics(widget.track, chosen);
    _seekPendingMs = null;
    _seekClock.stop();
    _resumeScrollTimer?.cancel();
    _lastTickNotifyMs = -1;

    final nonLatin =
        chosen.hasLyrics && LyricsService.hasNonLatinScript(chosen.plainText);
    final player = PlayerController.instance;
    final rawPos = _isCurrentTrack(widget.track) && !player.loading
        ? player.progress.value.position.inMilliseconds
        : 0;
    final maxDur = widget.track.durationMs > 0 ? widget.track.durationMs : 0;
    final currentPos = (maxDur > 0 && rawPos > maxDur) ? 0 : rawPos;
    _anchorPosMs = currentPos;
    _clock
      ..reset()
      ..start();
    _lastTickNotifyMs = currentPos;
    _positionMs.value = currentPos;

    setState(() {
      _loading = false;
      _lyrics = chosen;
      _pronunciations = null;
      _translations = null;
      _hasNonLatin = nonLatin;
      _loadingPronunciation = false;
      _loadingTranslation = false;
      _pronunciationFailed = false;
      _translationFailed = false;
      _hideOriginal = true;
      _translationVisible = false;
      _userScrolling = false;
      _lineKeys.clear();
      _pronWordsCache.clear();
      _indexLines(chosen);
      final initialPos = _findActiveLeadPos(currentPos, chosen);
      _activeLeadPos = initialPos;
      _activeIndex = initialPos >= 0 ? _leadIdx[initialPos] : -1;
      _activeBgSet = _computeActiveBgSet(chosen, currentPos);
      _inMusicBreak = _computeInMusicBreak(
        chosen,
        currentPos,
        _activeIndex,
        hasBgNow: _activeBgSet.isNotEmpty,
      );
      _activeLeadSet = _computeActiveLeadSet(
        chosen,
        currentPos,
        _activeIndex,
        anchorInBreak: _inMusicBreak,
      );
    });
    _syncClockState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_activeIndex > 0) {
        _scrollToLine(_activeIndex, instant: true);
      } else if (_scroll.hasClients && _scroll.offset != 0.0) {
        _scroll.jumpTo(0.0);
      }
    });
    if (nonLatin && _pronunciationVisible) {
      unawaited(
        _fetchPronunciation(
          widget.track.id,
          chosen,
          source: widget.track.source,
        ),
      );
    }
  }

  void _openShareSheet({int? lineIndex}) {
    final lyrics = _lyrics;
    if (lyrics == null || !lyrics.hasLyrics) return;
    final initial =
        (lineIndex != null && lineIndex >= 0 && lineIndex < lyrics.lines.length)
            ? lineIndex
            : (_activeIndex >= 0 && _activeIndex < lyrics.lines.length)
                ? _activeIndex
                : 0;
    final secondaryByIndex = <int, String>{
      for (var i = 0; i < lyrics.lines.length; i++)
        i: _secondaryFor(i, lyrics.lines[i].text),
    };
    final largerText = _largerText;
    final hideOriginal = _hideOriginal;
    final messenger = ScaffoldMessenger.maybeOf(context);
    showFrostedPopup<void>(
      context: context,
      backgroundColor: LyricLook.sheet,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (_) => _LyricShareSheet(
        track: widget.track,
        palette: widget.palette,
        lyrics: lyrics,
        secondaryByIndex: secondaryByIndex,
        largerText: largerText,
        hideOriginal: hideOriginal,
        initialIndex: initial,
        messenger: messenger,
      ),
    );
  }

  void _onSeekToLine(int index, LyricLine line) {
    final lyrics = _lyrics;
    if (lyrics == null || !lyrics.isSynced) return;
    if (!_isCurrentTrack()) return;
    HapticFeedback.lightImpact();
    _resumeScrollTimer?.cancel();

    _seekPendingMs = line.startMs;
    _seekClock
      ..reset()
      ..start();
    PlayerController.instance.seek(Duration(milliseconds: line.startMs));
    _anchorPosMs = line.startMs;
    _clock
      ..reset()
      ..start();
    _lastTickNotifyMs = line.startMs;
    _positionMs.value = line.startMs;

    setState(() {
      _userScrolling = false;
      if (line.isLead) {
        _activeLeadPos = _leadPos[index] ?? _activeLeadPos;
        _activeIndex = index;
        _inMusicBreak = false;
      } else if (line.isBackground) {
        final anchor = _bgAnchor[index];
        if (anchor != null) {
          _activeLeadPos = _leadPos[anchor] ?? _activeLeadPos;
          _activeIndex = anchor;
          _inMusicBreak = false;
        }
      }
      _activeBgSet = _computeActiveBgSet(lyrics, line.startMs);
      _activeLeadSet = _computeActiveLeadSet(
        lyrics,
        line.startMs,
        _activeIndex,
        anchorInBreak: _inMusicBreak,
      );
    });
    _syncClockState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToLine(index));
  }

  bool _hasIntroGap(SyncedLyrics lyrics) =>
      lyrics.isSynced &&
      _leadIdx.isNotEmpty &&
      lyrics.lines[_leadIdx.first].startMs > 3500;

  @override
  Widget build(BuildContext context) {
    final lyrics = _lyrics;
    final hasLyrics = lyrics?.hasLyrics == true;
    final hasIntro = lyrics != null && _hasIntroGap(lyrics);
    final showControlsBar = !_loading;

    return Column(
      children: [
        if (widget.showHeader)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 2, 4, 8),
            child: Row(
              children: [
                if (widget.onClose != null) ...[
                  GestureDetector(
                    onTap: widget.onClose,
                    child: CoverArt(
                      url: widget.track.images,
                      size: 42,
                      radius: 8,
                    ),
                  ),
                  const SizedBox(width: 11),
                  Expanded(
                    child: GestureDetector(
                      onTap: widget.onClose,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.track.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: LyricLook.ui(
                              size: 16,
                              weight: FontWeight.w700,
                              color: Colors.white,
                              urdu: LyricScripts.hasUrdu(widget.track.name),
                              letterSpacing: -0.2,
                            ),
                          ),
                          Text(
                            widget.track.artists.isEmpty
                                ? 'Unknown artist'
                                : widget.track.artists,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: LyricLook.ui(
                              size: 13.5,
                              weight: FontWeight.w500,
                              color: Colors.white.withValues(alpha: 0.62),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ] else
                  Expanded(
                    child: Text(
                      'Lyrics',
                      style: LyricLook.ui(
                        size: 16,
                        weight: FontWeight.w700,
                        color: Colors.white.withValues(alpha: 0.72),
                        letterSpacing: -0.2,
                      ),
                    ),
                  ),
                if (widget.onClose != null)
                  _LyricIconButton(
                    tooltip: 'Close lyrics',
                    icon: Icons.close_rounded,
                    onTap: widget.onClose!,
                  ),
              ],
            ),
          ),
        Expanded(
          // Absorb vertical drags anywhere inside the lyrics pane (including
          // loading / empty / instrumental states) so swiping down only reacts
          // in the lyrics list and never collapses or stalls Now Playing.
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onVerticalDragStart: (_) {},
            onVerticalDragUpdate: (_) {},
            onVerticalDragEnd: (_) {},
            child: Stack(
            children: [
              if (_loading)
                const Center(
                  child: SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.3,
                      color: Colors.white70,
                    ),
                  ),
                )
              else if (lyrics == null ||
                  (!lyrics.hasLyrics && !lyrics.isInstrumental))
                Center(
                  child: Padding(
                    padding: const EdgeInsets.all(28),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.lyrics_outlined,
                          size: 44,
                          color: Colors.white.withValues(alpha: 0.30),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          'Lyrics unavailable',
                          style: LyricLook.ui(
                            size: 18,
                            weight: FontWeight.w700,
                            color: Colors.white,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Enjoy the music — no lyrics were found for this song.',
                          textAlign: TextAlign.center,
                          style: LyricLook.ui(
                            size: 13.5,
                            weight: FontWeight.w400,
                            color: Colors.white.withValues(alpha: 0.56),
                            lineHeight: 1.4,
                          ),
                        ),
                        const SizedBox(height: 16),
                        FilledButton.tonalIcon(
                          onPressed: _openSourcePickerSheet,
                          style: FilledButton.styleFrom(
                            backgroundColor:
                                Colors.white.withValues(alpha: 0.14),
                            foregroundColor: Colors.white,
                            side: BorderSide.none,
                          ),
                          icon: const Icon(Icons.layers_outlined, size: 18),
                          label: const Text('Choose source'),
                        ),
                      ],
                    ),
                  ),
                )
              else if (lyrics.isInstrumental)
                Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.music_note_rounded,
                        size: 50,
                        color: Colors.white.withValues(alpha: 0.55),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'Instrumental',
                        style: LyricLook.ui(
                          size: 22,
                          weight: FontWeight.w800,
                          color: Colors.white,
                        ),
                      ),
                    ],
                  ),
                )
              else
                RepaintBoundary(
                  child: ShaderMask(
                    shaderCallback: (bounds) => const LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.transparent,
                        Colors.white,
                        Colors.white,
                        Colors.transparent,
                      ],
                      stops: [0.0, 0.11, 0.82, 1.0],
                    ).createShader(bounds),
                    blendMode: BlendMode.dstIn,
                    child: NotificationListener<UserScrollNotification>(
                      onNotification: (notification) {
                        if (notification.direction != ScrollDirection.idle) {
                          _resumeScrollTimer?.cancel();
                          if (!_userScrolling && lyrics.isSynced) {
                            setState(() => _userScrolling = true);
                          }
                          _resumeScrollTimer = Timer(
                            const Duration(seconds: 4),
                            () {
                              if (mounted && _userScrolling) {
                                setState(() => _userScrolling = false);
                                if (_activeIndex >= 0)
                                  _scrollToLine(_activeIndex);
                              }
                            },
                          );
                        }
                        return false;
                      },
                      child: widget.isFullyExpanded == null
                          ? _buildLyricsListView(
                              lyrics: lyrics,
                              hasIntro: hasIntro,
                              canScroll: true,
                            )
                          : ValueListenableBuilder<bool>(
                              valueListenable: widget.isFullyExpanded!,
                              builder: (context, expanded, _) =>
                                  _buildLyricsListView(
                                lyrics: lyrics,
                                hasIntro: hasIntro,
                                canScroll: expanded,
                              ),
                            ),
                    ),
                  ),
                ),
              if (showControlsBar)
                Positioned(
                  left: 6,
                  right: 6,
                  bottom: 8,
                  child: Row(
                    children: [
                      if (hasLyrics && _hasNonLatin) ...[
                        _LyricIconButton(
                          tooltip: 'Translation & Pronunciation',
                          icon: Icons.translate_rounded,
                          onTap: _openTextOptionsSheet,
                          active: _hasSecondary,
                          loading: _loadingPronunciation || _loadingTranslation,
                        ),
                        const SizedBox(width: 8),
                      ],
                      _LyricIconButton(
                        tooltip: 'Lyrics sources',
                        icon: Icons.layers_outlined,
                        onTap: _openSourcePickerSheet,
                      ),
                      const Spacer(),
                      if (hasLyrics) ...[
                        AnimatedSwitcher(
                          duration: const Duration(milliseconds: 200),
                          child: (_userScrolling && lyrics?.isSynced == true)
                              ? Padding(
                                  key: const ValueKey('sync-pill'),
                                  padding: const EdgeInsets.only(right: 8),
                                  child: _LyricPillToggle(
                                    tooltip: 'Sync to current line',
                                    icon: Icons.my_location_rounded,
                                    label: 'Sync',
                                    active: true,
                                    onTap: () {
                                      _resumeScrollTimer?.cancel();
                                      setState(() => _userScrolling = false);
                                      if (_activeIndex >= 0) {
                                        _scrollToLine(_activeIndex);
                                      }
                                    },
                                  ),
                                )
                              : const SizedBox.shrink(),
                        ),
                        _LyricIconButton(
                          tooltip: 'Share lyrics',
                          icon: Icons.ios_share_rounded,
                          onTap: () => _openShareSheet(),
                        ),
                        if (widget.onToggleFullscreen != null) ...[
                          const SizedBox(width: 8),
                          _LyricIconButton(
                            tooltip: widget.fullscreen
                                ? 'Exit fullscreen'
                                : 'Fullscreen',
                            icon: widget.fullscreen
                                ? Icons.fullscreen_exit_rounded
                                : Icons.fullscreen_rounded,
                            onTap: widget.onToggleFullscreen!,
                          ),
                        ],
                      ],
                    ],
                  ),
                ),
            ],
          ),
          ),
        ),
      ],
    );
  }

  Widget _buildLyricsListView({
    required SyncedLyrics lyrics,
    required bool hasIntro,
    required bool canScroll,
  }) {
    final duet = lyrics.isDuet;
    return ListView.builder(
      controller: _scroll,
      scrollCacheExtent: const ScrollCacheExtent.pixels(400),
      physics: canScroll
          ? const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics())
          : const NeverScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(
        10,
        widget.fullscreen ? 92 : 44,
        10,
        widget.fullscreen ? 160 : 120,
      ),
      itemCount: lyrics.lines.length + (hasIntro ? 2 : 1),
      itemBuilder: (context, rawIndex) {
        if (hasIntro && rawIndex == 0) {
          final firstLine = lyrics.lines[_leadIdx.first];
          final isRtlIntro = LyricScripts.isRtl(firstLine.text);
          final showIntroDots = _activeIndex < 0;
          return IgnorePointer(
            ignoring: !showIntroDots,
            child: _SmoothLineReveal(
              key: ValueKey('intro-gap-${lyrics.source}-${firstLine.startMs}'),
              visible: showIntroDots,
              child: showIntroDots
                  ? Padding(
                      padding: const EdgeInsets.only(
                        bottom: LyricLook.blockGap,
                        left: 6,
                        right: 6,
                      ),
                      child: Align(
                        alignment: isRtlIntro
                            ? Alignment.centerRight
                            : Alignment.centerLeft,
                        child: _InstrumentalDots(
                          positionMs: _positionMs,
                          startMs: 0,
                          endMs: firstLine.startMs,
                          isRtl: isRtlIntro,
                        ),
                      ),
                    )
                  : null,
            ),
          );
        }

        final index = hasIntro ? rawIndex - 1 : rawIndex;

        if (index == lyrics.lines.length) {
          final trackIsRtl = _leadIdx.isNotEmpty &&
              LyricScripts.isRtl(lyrics.lines[_leadIdx.first].text);
          return Padding(
            padding:
                const EdgeInsets.only(top: 28, bottom: 24, left: 6, right: 6),
            child: Text(
              lyrics.source,
              textAlign: trackIsRtl ? TextAlign.right : TextAlign.left,
              style: LyricLook.ui(
                size: 12,
                weight: FontWeight.w600,
                color: Colors.white.withValues(alpha: 0.34),
              ),
            ),
          );
        }

        final line = lyrics.lines[index];
        final nextStartMs = index + 1 < lyrics.lines.length
            ? lyrics.lines[index + 1].startMs
            : line.startMs + 4000;

        final isSynced = lyrics.isSynced;
        final isBg = line.isBackground;
        final column = duet ? lyrics.agentColumn(line.agentId) : 0;
        final rightSide = column == 1;
        final isActive = !isBg && isSynced && _activeLeadSet.contains(index);
        final isBgActive = isBg && isSynced && _activeBgSet.contains(index);
        // Apple Music hides synced background vocals until their exact part
        // enters, then smoothly unfolds/fades them in and collapses them back
        // out once finished. Keep the wrapper mounted at zero height while
        // hidden so its AnimationController can animate both appear and exit.
        final bgRevealKey = isBg && isSynced
            ? ValueKey('bg-reveal-${lyrics.source}-${line.startMs}-$index')
            : null;
        if (isBg && isSynced && !isBgActive) {
          return _SmoothLineReveal(
            key: bgRevealKey,
            visible: false,
          );
        }
        final distance = _distanceFor(index);
        final isPast = _isPastFor(index);

        final double targetOpacity;
        if (!isSynced) {
          targetOpacity = 0.92;
        } else if (_userScrolling) {
          targetOpacity = (isActive || isBgActive) ? 1.0 : 0.62;
        } else if (isBg) {
          // Only active synced background vocals reach here; highlight them
          // cleanly right beneath the lead line.
          targetOpacity = 0.90;
        } else {
          targetOpacity = LyricLook.opacityFor(distance, past: isPast);
        }

        // Apple Music hierarchy: active line renders razor-sharp at native
        // 1.0 scale using larger fontSize, while inactive lines step down
        // cleanly so the singing line pops without clipping or blurry upscaling.
        final targetScale = !isSynced
            ? 1.0
            : isActive
                ? 1.0
                : isBgActive
                    ? 0.96
                    : _userScrolling
                        ? 0.88
                        : 0.84;

        final isRtl = LyricScripts.isRtl(line.text);
        final hasUrdu = LyricScripts.hasUrdu(line.text);
        final isMarker =
            line.isInstrumentalGap || LyricScripts.isMarker(line.text);
        if (isMarker && isSynced) {
          final gapEnd = line.endMs > line.startMs ? line.endMs : nextStartMs;
          return _InstrumentalGapLine(
            key: ValueKey('gap-${lyrics.source}-${line.startMs}-$index'),
            lineKey: _keyFor(index),
            positionMs: _positionMs,
            startMs: line.startMs,
            endMs: gapEnd,
            enabled: _activeIndex >= 0,
            isRtl: isRtl,
            rightSide: rightSide,
            duet: duet,
            onTap: () => _onSeekToLine(index, line),
          );
        }

        final secondary =
            isMarker || isBg ? '' : _secondaryFor(index, line.text);
        final hasSecondary = secondary.isNotEmpty;
        final secondaryIsPron = hasSecondary &&
            _pronunciationVisible &&
            !(_translationVisible &&
                _translations != null &&
                index < _translations!.length &&
                _translations![index] == secondary);

        final bool pronIsPrimary;
        final String? secondaryText;
        if (!hasSecondary) {
          pronIsPrimary = false;
          secondaryText = null;
        } else if (_hideOriginal) {
          pronIsPrimary = true;
          secondaryText = null;
        } else if (secondaryIsPron &&
            _largerText == LyricLargerText.pronunciation) {
          pronIsPrimary = true;
          secondaryText = line.text;
        } else {
          pronIsPrimary = false;
          secondaryText = secondary;
        }

        final primaryText = pronIsPrimary ? secondary : line.text;
        final primaryIsRtl = pronIsPrimary ? false : isRtl;
        final primaryHasUrdu = pronIsPrimary ? false : hasUrdu;
        final primaryHasIndic =
            pronIsPrimary ? false : LyricScripts.hasIndic(primaryText);
        final secondaryIsRtl =
            secondaryText == null ? false : LyricScripts.isRtl(secondaryText);
        final secondaryHasUrdu =
            secondaryText == null ? false : LyricScripts.hasUrdu(secondaryText);
        final primaryWords = pronIsPrimary && line.words.isNotEmpty
            ? _pronWordsFor(index, secondary, line.words)
            : line.words;

        final baseSize = LyricLook.fontSize(
          fullscreen: widget.fullscreen,
          urdu: primaryHasUrdu,
        );
        final lineSize = isBg ? baseSize * LyricLook.bgScale : baseSize;

        final rawAgentLabel =
            line.agentId == null ? '' : (lyrics.agents[line.agentId] ?? '').trim();
        final isSyntheticAgentId = rawAgentLabel.isEmpty ||
            rawAgentLabel == line.agentId ||
            RegExp(r'^(?:v|agent)\d+$', caseSensitive: false)
                .hasMatch(rawAgentLabel);
        final showAgentCaption = duet &&
            !isBg &&
            _agentFirstLines.contains(index) &&
            !isSyntheticAgentId;

        final lineWidget = RepaintBoundary(
          key: _keyFor(index),
          child: Container(
            margin: EdgeInsets.symmetric(
              vertical:
                  isBg ? LyricLook.blockGap * 0.30 : LyricLook.blockGap / 2,
            ),
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              splashFactory: NoSplash.splashFactory,
              highlightColor: Colors.white.withValues(alpha: 0.06),
              onTap: isSynced ? () => _onSeekToLine(index, line) : null,
              onLongPress: () {
                HapticFeedback.mediumImpact();
                _openShareSheet(lineIndex: index);
              },
              child: Padding(
                padding: EdgeInsets.symmetric(
                  vertical: 4,
                  horizontal: isBg ? LyricLook.bgIndent : 4,
                ).add(
                  EdgeInsets.only(
                    left: !isBg && rightSide ? 24 : 0,
                    right: !isBg && !rightSide && duet ? 24 : 0,
                  ),
                ),
                child: _AppleLyricLineShell(
                  scale: targetScale,
                  opacity: targetOpacity,
                  isRtl: rightSide ? !primaryIsRtl : primaryIsRtl,
                  child: Column(
                    crossAxisAlignment: rightSide
                        ? CrossAxisAlignment.end
                        : CrossAxisAlignment.start,
                    children: [
                      if (showAgentCaption)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: Text(
                            lyrics.agents[line.agentId]!,
                            style: LyricLook.ui(
                              size: 11.5,
                              weight: FontWeight.w700,
                              color: Colors.white.withValues(alpha: 0.40),
                              letterSpacing: 0.6,
                            ),
                          ),
                        ),
                      if (isBg)
                        // Background vocals sing concurrently with the lead.
                        (isBgActive && line.words.isNotEmpty)
                            ? _KaraokeWordLine(
                                words: line.words,
                                positionMs: _positionMs,
                                fontSize: lineSize,
                                isRtl: primaryIsRtl,
                                hasUrdu: primaryHasUrdu,
                                alignment: rightSide
                                    ? WrapAlignment.end
                                    : WrapAlignment.start,
                              )
                            : Directionality(
                                textDirection: primaryIsRtl
                                    ? TextDirection.rtl
                                    : TextDirection.ltr,
                                child: Text(
                                  line.text,
                                  textAlign: rightSide
                                      ? TextAlign.end
                                      : TextAlign.start,
                                  style: TextStyle(
                                    color: Colors.white.withValues(
                                      alpha: isBgActive ? 0.94 : 0.72,
                                    ),
                                    fontFamily:
                                        LyricLook.familyFor(primaryHasUrdu),
                                    fontFamilyFallback:
                                        LyricLook.familyFallback(
                                      primaryHasUrdu,
                                    ),
                                    fontSize: lineSize,
                                    fontWeight: LyricLook.weight,
                                    height:
                                        primaryHasUrdu ? 1.6 : LyricLook.height,
                                    letterSpacing:
                                        (primaryHasUrdu || primaryHasIndic)
                                            ? 0.0
                                            : LyricLook.tracking,
                                  ),
                                ),
                              )
                      else if (isActive && primaryWords.isNotEmpty)
                        _KaraokeWordLine(
                          words: primaryWords,
                          positionMs: _positionMs,
                          fontSize: lineSize,
                          isRtl: primaryIsRtl,
                          hasUrdu: primaryHasUrdu,
                          alignment: rightSide
                              ? WrapAlignment.end
                              : WrapAlignment.start,
                        )
                      else
                        Directionality(
                          textDirection: primaryIsRtl
                              ? TextDirection.rtl
                              : TextDirection.ltr,
                          child: Text(
                            primaryText,
                            textAlign:
                                rightSide ? TextAlign.end : TextAlign.start,
                            style: TextStyle(
                              color: isActive || !isSynced
                                  ? Colors.white
                                  : Colors.white.withValues(alpha: 0.94),
                              fontFamily: LyricLook.familyFor(primaryHasUrdu),
                              fontFamilyFallback:
                                  LyricLook.familyFallback(primaryHasUrdu),
                              fontSize: lineSize,
                              fontWeight: primaryHasUrdu
                                  ? (isActive
                                      ? FontWeight.w700
                                      : FontWeight.w600)
                                  : LyricLook.weight,
                              height: primaryHasUrdu ? 1.68 : LyricLook.height,
                              letterSpacing: (primaryHasUrdu || primaryHasIndic)
                                  ? 0.0
                                  : LyricLook.tracking,
                              shadows: isActive
                                  ? [
                                      Shadow(
                                        color: Colors.white
                                            .withValues(alpha: 0.18),
                                        blurRadius: 12,
                                      ),
                                    ]
                                  : null,
                            ),
                          ),
                        ),
                      if (secondaryText != null && (!isSynced || isActive))
                        Padding(
                          padding:
                              EdgeInsets.only(top: secondaryHasUrdu ? 2 : 5),
                          child: Directionality(
                            textDirection: secondaryIsRtl
                                ? TextDirection.rtl
                                : TextDirection.ltr,
                            child: Text(
                              secondaryText,
                              textAlign:
                                  rightSide ? TextAlign.end : TextAlign.start,
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.72),
                                fontFamily: LyricLook.familyFor(
                                  secondaryHasUrdu,
                                ),
                                fontFamilyFallback: LyricLook.familyFallback(
                                  secondaryHasUrdu,
                                ),
                                fontSize: LyricLook.secondarySize(
                                  fullscreen: widget.fullscreen,
                                  urdu: secondaryHasUrdu,
                                ),
                                fontWeight: FontWeight.w600,
                                letterSpacing: secondaryHasUrdu ? 0.0 : -0.1,
                                height: secondaryHasUrdu ? 1.56 : 1.28,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        if (isBg && isSynced) {
          return _SmoothLineReveal(
            key: bgRevealKey,
            visible: true,
            child: lineWidget,
          );
        }
        return lineWidget;
      },
    );
  }
}

/// Smoothly unfolds and fades in temporary lyric rows (synced `x-bg` vocals
/// and instrumental breaks), then folds and fades them back out once done —
/// reserving zero height when hidden and avoiding any snap or vertical lift.
class _SmoothLineReveal extends StatefulWidget {
  final bool visible;
  final Widget? child;

  const _SmoothLineReveal({
    super.key,
    required this.visible,
    this.child,
  });

  @override
  State<_SmoothLineReveal> createState() => _SmoothLineRevealState();
}

class _SmoothLineRevealState extends State<_SmoothLineReveal>
    with SingleTickerProviderStateMixin {
  static const _expandDuration = Duration(milliseconds: 360);
  static const _collapseDuration = Duration(milliseconds: 320);

  late final AnimationController _ctrl;
  late final CurvedAnimation _sizeAnim;
  late final CurvedAnimation _opacityAnim;
  Widget? _cachedChild;

  @override
  void initState() {
    super.initState();
    _cachedChild = widget.visible ? widget.child : null;
    _ctrl = AnimationController(
      vsync: this,
      duration: _expandDuration,
      reverseDuration: _collapseDuration,
      value: widget.visible ? 1.0 : 0.0,
    )..addStatusListener(_handleStatus);
    _sizeAnim = CurvedAnimation(
      parent: _ctrl,
      curve: const Cubic(0.22, 1.0, 0.36, 1.0),
      reverseCurve: Curves.easeInOutCubic,
    );
    _opacityAnim = CurvedAnimation(
      parent: _ctrl,
      curve: const Interval(0.08, 1.0, curve: Curves.easeOutCubic),
      reverseCurve: const Interval(0.20, 1.0, curve: Curves.easeInCubic),
    );
  }

  void _handleStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed &&
        !widget.visible &&
        _cachedChild != null &&
        mounted) {
      setState(() => _cachedChild = null);
    }
  }

  @override
  void didUpdateWidget(covariant _SmoothLineReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.child != null && widget.visible) {
      _cachedChild = widget.child;
    }
    if (widget.visible == oldWidget.visible) return;
    final disableAnim = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (disableAnim) {
      if (!widget.visible) _cachedChild = null;
      _ctrl.value = widget.visible ? 1.0 : 0.0;
      return;
    }
    if (widget.visible) {
      _ctrl.forward();
    } else {
      _ctrl.reverse();
    }
  }

  @override
  void dispose() {
    _ctrl.removeStatusListener(_handleStatus);
    _sizeAnim.dispose();
    _opacityAnim.dispose();
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final child = _cachedChild;
    if (child == null) return const SizedBox.shrink();
    return AnimatedBuilder(
      animation: _ctrl,
      child: FadeTransition(
        opacity: _opacityAnim,
        child: child,
      ),
      builder: (context, animatedChild) {
        final factor = _sizeAnim.value.clamp(0.0, 1.0);
        return ClipRect(
          clipBehavior: factor >= 0.999 ? Clip.none : Clip.hardEdge,
          child: Align(
            alignment: Alignment.topCenter,
            heightFactor: factor,
            child: animatedChild,
          ),
        );
      },
    );
  }
}

class _AppleLyricLineShell extends StatelessWidget {
  final double scale;
  final double opacity;
  final bool isRtl;
  final Widget child;

  const _AppleLyricLineShell({
    required this.scale,
    required this.opacity,
    required this.isRtl,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return AnimatedScale(
      scale: scale,
      alignment: isRtl ? Alignment.centerRight : Alignment.centerLeft,
      duration: const Duration(milliseconds: 340),
      curve: const Cubic(0.22, 1.0, 0.36, 1.0),
      child: AnimatedOpacity(
        opacity: opacity,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
        child: child,
      ),
    );
  }
}

final RegExp _kHyphenTrigger = RegExp(r'[-–—]');
final RegExp _kHyphenChunk = RegExp(r'[-–—]*[^-–—]+[-–—]+|[^-–—]+|[-–—]+');

/// Splits long hyphenated tokens (e.g. `(Hmm-hmm-hmm-hmm-hmm)`) into
/// sequential chunks keeping each dash attached to its preceding segment, so
/// wrapping onto multiple lines sweeps strictly top-to-bottom instead of
/// running a single horizontal ShaderMask across every wrapped line at once.
List<LyricWord> _expandHyphenWord(LyricWord word) {
  final text = word.text;
  if (text.length < 10 || !_kHyphenTrigger.hasMatch(text)) {
    return [word];
  }
  final chunks =
      _kHyphenChunk.allMatches(text).map((m) => m.group(0)!).toList();
  if (chunks.length < 2) return [word];

  final syls = word.syllables;
  if (syls.length > 1) {
    final sylJoined = syls.map((s) => s.text).join();
    if (sylJoined == text) {
      final ranges = <({int start, int end, int startMs, int endMs})>[];
      var sCursor = 0;
      for (final s in syls) {
        final sEnd = sCursor + s.text.length;
        ranges.add((
          start: sCursor,
          end: sEnd,
          startMs: s.startMs,
          endMs: s.endMs >= s.startMs ? s.endMs : s.startMs,
        ));
        sCursor = sEnd;
      }
      int timeAt(int offset, {required bool isEnd}) {
        for (final r in ranges) {
          final hit = isEnd ? (offset <= r.end) : (offset < r.end);
          if (hit) {
            final len = r.end - r.start;
            if (len <= 0) return isEnd ? r.endMs : r.startMs;
            final frac = ((offset - r.start) / len).clamp(0.0, 1.0);
            return (r.startMs + (r.endMs - r.startMs) * frac).round();
          }
        }
        return ranges.last.endMs;
      }

      final out = <LyricWord>[];
      var cCursor = 0;
      var prevEndMs = word.startMs;
      for (var i = 0; i < chunks.length; i++) {
        final chunk = chunks[i];
        final cEnd = cCursor + chunk.length;
        final segStart = i == 0 ? word.startMs : timeAt(cCursor, isEnd: false);
        final rawEnd =
            i == chunks.length - 1 ? word.endMs : timeAt(cEnd, isEnd: true);
        final clampedStart = segStart < prevEndMs ? prevEndMs : segStart;
        final clampedEnd = rawEnd < clampedStart ? clampedStart : rawEnd;
        out.add(LyricWord(
          text: chunk,
          startMs: clampedStart,
          endMs: clampedEnd,
        ));
        prevEndMs = clampedEnd;
        cCursor = cEnd;
      }
      return out;
    }
    if (syls.length == chunks.length) {
      final out = <LyricWord>[];
      var prevEndMs = word.startMs;
      for (var i = 0; i < chunks.length; i++) {
        final s = syls[i];
        final clampedStart = s.startMs < prevEndMs ? prevEndMs : s.startMs;
        final clampedEnd = s.endMs < clampedStart ? clampedStart : s.endMs;
        out.add(LyricWord(
          text: chunks[i],
          startMs: clampedStart,
          endMs: clampedEnd,
        ));
        prevEndMs = clampedEnd;
      }
      return out;
    }
  }

  final totalLen = chunks.fold<int>(0, (sum, c) => sum + c.length);
  final totalDur = word.endMs > word.startMs ? word.endMs - word.startMs : 0;
  final out = <LyricWord>[];
  var cCursor = 0;
  var prevEndMs = word.startMs;
  for (var i = 0; i < chunks.length; i++) {
    final chunk = chunks[i];
    final isLast = i == chunks.length - 1;
    cCursor += chunk.length;
    final segEnd = isLast
        ? word.endMs
        : word.startMs + (totalDur * cCursor / totalLen).round();
    final clampedEnd = segEnd < prevEndMs ? prevEndMs : segEnd;
    out.add(LyricWord(
      text: chunk,
      startMs: prevEndMs,
      endMs: clampedEnd,
    ));
    prevEndMs = clampedEnd;
  }
  return out;
}

class _KaraokeWordLine extends StatelessWidget {
  final List<LyricWord> words;
  final ValueNotifier<int> positionMs;
  final double fontSize;
  final bool isRtl;
  final bool hasUrdu;
  final WrapAlignment alignment;

  const _KaraokeWordLine({
    required this.words,
    required this.positionMs,
    required this.fontSize,
    required this.isRtl,
    required this.hasUrdu,
    this.alignment = WrapAlignment.start,
  });

  @override
  Widget build(BuildContext context) {
    final textDir = isRtl ? TextDirection.rtl : TextDirection.ltr;
    final lineHasIndic = words.any((w) => LyricScripts.hasIndic(w.text));
    final baseStyle = TextStyle(
      fontFamily: LyricLook.familyFor(hasUrdu),
      fontFamilyFallback: LyricLook.familyFallback(hasUrdu),
      fontSize: fontSize,
      fontWeight: hasUrdu ? FontWeight.w700 : LyricLook.weight,
      height: hasUrdu ? 1.68 : LyricLook.height,
      letterSpacing: (hasUrdu || lineHasIndic) ? 0.0 : LyricLook.tracking,
    );
    final entries = <({LyricWord word, bool hasTrailingSpace, bool hasUrdu})>[];
    for (var wi = 0; wi < words.length; wi++) {
      final isLastWord = wi == words.length - 1;
      final parts = _expandHyphenWord(words[wi]);
      for (var pi = 0; pi < parts.length; pi++) {
        final part = parts[pi];
        final isLastPart = pi == parts.length - 1;
        entries.add((
          word: part,
          hasTrailingSpace: isLastPart && !isLastWord,
          hasUrdu: hasUrdu || LyricScripts.hasUrdu(part.text),
        ));
      }
    }
    return ValueListenableBuilder<int>(
      valueListenable: positionMs,
      builder: (context, nowMs, _) {
        // Use Text.rich with baseline-aligned WidgetSpans instead of Wrap
        // (which top-aligns children) so mixed-script punctuation like "जी,"
        // and tall Devanagari matras like "है" stay locked to one straight
        // baseline / shirorekha across the entire line.
        return MergeSemantics(
          child: Directionality(
            textDirection: textDir,
            child: Text.rich(
              TextSpan(
                style: baseStyle,
                children: [
                  for (final entry in entries) ...[
                    WidgetSpan(
                      alignment: PlaceholderAlignment.baseline,
                      baseline: TextBaseline.alphabetic,
                      child: _KaraokeWordToken(
                        word: entry.word,
                        nowMs: nowMs,
                        fontSize: fontSize,
                        isRtl: isRtl,
                        hasUrdu: entry.hasUrdu,
                      ),
                    ),
                    if (entry.hasTrailingSpace) const TextSpan(text: ' '),
                  ],
                ],
              ),
              textAlign: alignment == WrapAlignment.end
                  ? TextAlign.end
                  : TextAlign.start,
              textDirection: textDir,
            ),
          ),
        );
      },
    );
  }
}

class _KaraokeWordToken extends StatelessWidget {
  final LyricWord word;
  final int nowMs;
  final double fontSize;
  final bool isRtl;
  final bool hasUrdu;

  const _KaraokeWordToken({
    required this.word,
    required this.nowMs,
    required this.fontSize,
    required this.isRtl,
    required this.hasUrdu,
  });

  @override
  Widget build(BuildContext context) {
    final span = word.endMs - word.startMs;
    final rawProgress = nowMs < word.startMs
        ? 0.0
        : (span <= 0 ? 1.0 : ((nowMs - word.startMs) / span).clamp(0.0, 1.0));
    final hasIndic = LyricScripts.hasIndic(word.text);
    final unlitColor = Colors.white.withValues(alpha: LyricLook.unlitAlpha);
    final glyphStyle = TextStyle(
      color: rawProgress <= 0.0 ? unlitColor : Colors.white,
      fontFamily: LyricLook.familyFor(hasUrdu),
      fontFamilyFallback: LyricLook.familyFallback(hasUrdu),
      fontSize: fontSize,
      fontWeight: hasUrdu ? FontWeight.w700 : LyricLook.weight,
      height: hasUrdu ? 1.68 : LyricLook.height,
      letterSpacing: (hasUrdu || hasIndic) ? 0.0 : LyricLook.tracking,
    );

    final pad =
        hasUrdu ? const EdgeInsets.symmetric(vertical: 3) : EdgeInsets.zero;

    if (rawProgress > 0.0 && rawProgress < 1.0) {
      final baseLen = LyricScripts.baseCharCount(word.text);
      final feather = baseLen <= 2
          ? 0.56
          : (hasIndic || baseLen <= 4)
              ? 0.38
              : 0.26;
      final start = rawProgress * (1.0 + feather) - feather;
      final end = start + feather;
      final tLeft = ((0.0 - start) / feather).clamp(0.0, 1.0);
      final tRight = ((1.0 - start) / feather).clamp(0.0, 1.0);
      final leftColor = Color.lerp(Colors.white, unlitColor, tLeft)!;
      final rightColor = Color.lerp(Colors.white, unlitColor, tRight)!;
      final s1 = start.clamp(0.0, 1.0);
      final s2 = end.clamp(0.0, 1.0);
      final stops = <double>[0.0];
      final colors = <Color>[leftColor];
      if (s1 > 0.0 && s1 < 1.0) {
        stops.add(s1);
        colors.add(Colors.white);
      }
      if (s2 > s1 && s2 < 1.0) {
        stops.add(s2);
        colors.add(unlitColor);
      }
      stops.add(1.0);
      colors.add(rightColor);
      // Expand the gradient rect slightly past tight layout bounds so
      // overhanging Indic matras (e.g. ू, ँ, ी) brighten smoothly instead of
      // staying clamped at unlitColor until rawProgress hits 1.0.
      final leftBleed = isRtl
          ? (hasUrdu ? fontSize * 0.14 : fontSize * 0.08)
          : (hasIndic ? fontSize * 0.06 : 0.0);
      final rightBleed = isRtl
          ? (hasUrdu ? fontSize * 0.06 : 0.0)
          : (hasIndic ? fontSize * 0.24 : fontSize * 0.06);
      // Only the single sweeping word allocates a ShaderMask; completed and
      // upcoming words stay as plain flat Text with zero vertical lift.
      return ShaderMask(
        blendMode: BlendMode.srcIn,
        shaderCallback: (bounds) => LinearGradient(
          begin: isRtl ? Alignment.centerRight : Alignment.centerLeft,
          end: isRtl ? Alignment.centerLeft : Alignment.centerRight,
          colors: colors,
          stops: stops,
        ).createShader(
          Rect.fromLTRB(
            bounds.left - leftBleed,
            bounds.top,
            bounds.right + rightBleed,
            bounds.bottom,
          ),
        ),
        child: Padding(
          padding: pad,
          child: Text(word.text, style: glyphStyle),
        ),
      );
    }

    return Padding(
      padding: pad,
      child: Text(
        word.text,
        style: rawProgress >= 1.0
            ? glyphStyle.copyWith(
                shadows: [
                  Shadow(
                    color: Colors.white.withValues(alpha: 0.14),
                    blurRadius: 10,
                  ),
                ],
              )
            : glyphStyle,
      ),
    );
  }
}

class _InstrumentalGapLine extends StatefulWidget {
  final GlobalKey lineKey;
  final ValueNotifier<int> positionMs;
  final int startMs;
  final int endMs;
  final bool enabled;
  final bool isRtl;
  final bool rightSide;
  final bool duet;
  final VoidCallback onTap;

  const _InstrumentalGapLine({
    super.key,
    required this.lineKey,
    required this.positionMs,
    required this.startMs,
    required this.endMs,
    required this.enabled,
    this.isRtl = false,
    this.rightSide = false,
    this.duet = false,
    required this.onTap,
  });

  @override
  State<_InstrumentalGapLine> createState() => _InstrumentalGapLineState();
}

class _InstrumentalGapLineState extends State<_InstrumentalGapLine> {
  bool _inGap = false;

  bool _computeInGap(int nowMs) {
    if (!widget.enabled) return false;
    final cutoff = widget.endMs - 90 > widget.startMs
        ? widget.endMs - 90
        : widget.endMs;
    return nowMs >= widget.startMs && nowMs < cutoff;
  }

  void _sync() {
    final next = _computeInGap(widget.positionMs.value);
    if (next == _inGap) return;
    setState(() => _inGap = next);
  }

  @override
  void initState() {
    super.initState();
    _inGap = _computeInGap(widget.positionMs.value);
    widget.positionMs.addListener(_sync);
  }

  @override
  void didUpdateWidget(covariant _InstrumentalGapLine oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.positionMs != widget.positionMs) {
      oldWidget.positionMs.removeListener(_sync);
      widget.positionMs.addListener(_sync);
    }
    if (oldWidget.startMs != widget.startMs ||
        oldWidget.endMs != widget.endMs ||
        oldWidget.enabled != widget.enabled) {
      _inGap = _computeInGap(widget.positionMs.value);
    }
  }

  @override
  void dispose() {
    widget.positionMs.removeListener(_sync);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      ignoring: !_inGap,
      child: _SmoothLineReveal(
        visible: _inGap,
        child: _inGap
            ? RepaintBoundary(
                key: widget.lineKey,
                child: Container(
                  margin: const EdgeInsets.symmetric(
                    vertical: LyricLook.blockGap / 2,
                  ),
                  padding: const EdgeInsets.symmetric(
                    vertical: 4,
                    horizontal: 4,
                  ).add(
                    EdgeInsets.only(
                      left: widget.rightSide ? 24 : 0,
                      right: !widget.rightSide && widget.duet ? 24 : 0,
                    ),
                  ),
                  child: Align(
                    alignment: widget.rightSide
                        ? Alignment.centerRight
                        : Alignment.centerLeft,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: widget.onTap,
                      child: _InstrumentalDots(
                        positionMs: widget.positionMs,
                        startMs: widget.startMs,
                        endMs: widget.endMs,
                        isRtl: widget.isRtl,
                      ),
                    ),
                  ),
                ),
              )
            : null,
      ),
    );
  }
}

/// Material 3 Expressive wavy linear progress indicator used for intro and
/// mid-song instrumental breaks.
class _InstrumentalDots extends StatelessWidget {
  static const double width = 172.0;
  static const double height = 20.0;
  static const double padV = 8.0;

  final ValueNotifier<int> positionMs;
  final int startMs;
  final int endMs;
  final bool isRtl;

  const _InstrumentalDots({
    required this.positionMs,
    required this.startMs,
    required this.endMs,
    this.isRtl = false,
  });

  @override
  Widget build(BuildContext context) {
    final total = (endMs - startMs).clamp(500, 120000);
    return RepaintBoundary(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: padV),
        child: SizedBox(
          width: width,
          height: height,
          child: ValueListenableBuilder<int>(
            valueListenable: positionMs,
            builder: (context, nowMs, _) {
              final progress = ((nowMs - startMs) / total).clamp(0.0, 1.0);
              final phase = (nowMs / 1000.0) * 2.1 * math.pi;
              return CustomPaint(
                painter: _M3WavyProgressPainter(
                  progress: progress,
                  phase: phase,
                  isRtl: isRtl,
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _M3WavyProgressPainter extends CustomPainter {
  final double progress;
  final double phase;
  final bool isRtl;

  final Path _wavePath = Path();

  _M3WavyProgressPainter({
    required this.progress,
    required this.phase,
    required this.isRtl,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    const strokeW = 4.4;
    const gap = 8.0;
    const wavelength = 24.0;
    const maxAmp = 3.4;
    const stopRadius = 2.6;

    final padX = strokeW / 2.0 + 1.0;
    final left = padX;
    final right = size.width - padX;
    final usableW = right - left;
    if (usableW <= 0) return;
    final cy = size.height / 2.0;

    canvas.save();
    if (isRtl) {
      canvas.translate(size.width, 0);
      canvas.scale(-1, 1);
    }

    final p = progress.clamp(0.0, 1.0);
    final activeEnd = left + usableW * p;

    // Inactive straight pill track ahead of the wave with an expressive gap.
    final trackStart = p <= 0.01 ? left : activeEnd + gap;
    final trackEnd = right - stopRadius * 2.0 - 2.0;
    if (trackStart < trackEnd) {
      final trackPaint = Paint()
        ..color = Colors.white.withValues(alpha: 0.24)
        ..strokeWidth = strokeW
        ..strokeCap = StrokeCap.round
        ..style = PaintingStyle.stroke;
      canvas.drawLine(
        Offset(trackStart, cy),
        Offset(trackEnd, cy),
        trackPaint,
      );
    }

    // Material 3 Expressive end stop dot at the trailing edge.
    final stopCenter = Offset(right - stopRadius, cy);
    final stopAlpha = p >= 0.96 ? 1.0 : 0.72;
    canvas.drawCircle(
      stopCenter,
      stopRadius,
      Paint()..color = Colors.white.withValues(alpha: stopAlpha),
    );

    // Active flowing sine wave segment.
    if (activeEnd > left + 0.5) {
      final span = activeEnd - left;
      final ampEnvelope = math.sin(p * math.pi).clamp(0.40, 1.0);
      final amp = maxAmp * ampEnvelope;
      const step = 2.0;

      _wavePath.reset();
      var x = left;
      var first = true;
      while (x <= activeEnd) {
        final localT = ((x - left) / span).clamp(0.0, 1.0);
        // Gently taper amplitude near both rounded caps so ends stay crisp.
        final edgeFade =
            span < 18.0 ? 0.5 : (math.sin(localT * math.pi) * 1.8).clamp(0.0, 1.0);
        final y = cy +
            math.sin(((x - left) / wavelength) * 2.0 * math.pi - phase) *
                amp *
                edgeFade;
        if (first) {
          _wavePath.moveTo(x, y);
          first = false;
        } else {
          _wavePath.lineTo(x, y);
        }
        if (x == activeEnd) break;
        x = (x + step).clamp(left, activeEnd);
      }

      // Soft ambient halo behind the glowing active wave.
      canvas.drawPath(
        _wavePath,
        Paint()
          ..color = Colors.white.withValues(alpha: 0.20)
          ..strokeWidth = strokeW + 3.5
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..style = PaintingStyle.stroke
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4.0),
      );
      canvas.drawPath(
        _wavePath,
        Paint()
          ..color = Colors.white.withValues(alpha: 0.96)
          ..strokeWidth = strokeW
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..style = PaintingStyle.stroke,
      );
    }

    canvas.restore();
  }

  @override
  bool shouldRepaint(_M3WavyProgressPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.phase != phase ||
      oldDelegate.isRtl != isRtl;
}

class _LyricOptionRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool checked;
  final bool enabled;
  final bool busy;
  final Color? tone;
  final VoidCallback onTap;

  const _LyricOptionRow({
    required this.icon,
    required this.label,
    required this.checked,
    required this.onTap,
    this.enabled = true,
    this.busy = false,
    this.tone,
  });

  @override
  Widget build(BuildContext context) {
    final fg = tone ??
        (!enabled
            ? Colors.white.withValues(alpha: 0.28)
            : checked
                ? Colors.white
                : Colors.white.withValues(alpha: 0.72));
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: enabled ? onTap : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 13),
        child: Row(
          children: [
            if (busy)
              SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2, color: fg),
              )
            else
              Icon(icon, size: 20, color: fg),
            const SizedBox(width: 14),
            Expanded(
              child: Text(
                label,
                style: LyricLook.ui(
                  size: 15.5,
                  weight: checked ? FontWeight.w700 : FontWeight.w500,
                  color: fg,
                ),
              ),
            ),
            if (checked)
              const Icon(Icons.check_rounded, size: 20, color: Colors.white),
          ],
        ),
      ),
    );
  }
}

class _LyricsSourceSheet extends StatefulWidget {
  final Track track;
  final SyncedLyrics? currentLyrics;
  final ValueChanged<SyncedLyrics> onSelect;

  const _LyricsSourceSheet({
    required this.track,
    required this.currentLyrics,
    required this.onSelect,
  });

  @override
  State<_LyricsSourceSheet> createState() => _LyricsSourceSheetState();
}

class _LyricsSourceSheetState extends State<_LyricsSourceSheet> {
  late final List<LyricsProviderOption> _providers =
      LyricsService.instance.providersFor(widget.track);
  final Map<String, LyricsProviderCandidate> _results = {};
  final Set<String> _loadingIds = {};
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _loadAll();
  }

  void _loadAll() {
    final gen = ++_generation;
    setState(() {
      _results.clear();
      _loadingIds
        ..clear()
        ..addAll(_providers.map((p) => p.id));
    });
    for (final provider in _providers) {
      unawaited(
        LyricsService.instance
            .fetchFromProvider(widget.track, provider)
            .then((candidate) {
          if (!mounted || gen != _generation) return;
          setState(() {
            _loadingIds.remove(provider.id);
            _results[provider.id] = candidate;
          });
        }),
      );
    }
  }

  bool _isCurrent(LyricsProviderOption provider) {
    final s = (widget.currentLyrics?.source ?? '').toLowerCase();
    if (s.isEmpty) return false;
    final label = provider.label.toLowerCase();
    switch (provider.id) {
      case 'extension':
        return !s.contains('lrc.red') &&
            !s.contains('apple music') &&
            !s.contains('zarz') &&
            !s.contains('betterlyrics') &&
            !s.contains('lyricsplus') &&
            !s.contains('lrclib') &&
            !s.contains('netease') &&
            !s.contains('musixmatch') &&
            !s.contains('qq music') &&
            !s.contains('kugou') &&
            !s.contains('spotify') &&
            !s.contains('deezer') &&
            !s.contains('youtube') &&
            !s.contains('genius') &&
            !s.contains('lyrics.ovh') &&
            !s.contains('cached lyrics') &&
            !s.contains('heuristic');
      case 'zarz':
        return s.contains('zarz');
      default:
        return s.contains(label);
    }
  }

  String _badgeFor(SyncedLyrics lyrics) {
    if (lyrics.isInstrumental) return 'Instrumental';
    if (lyrics.timing == LyricTiming.syllable ||
        lyrics.source.contains('TTML')) {
      return 'TTML';
    }
    if (lyrics.timing == LyricTiming.word) return 'Word synced';
    if (lyrics.isSynced) return 'Synced';
    return 'Plain';
  }

  String _previewFor(SyncedLyrics lyrics) {
    if (lyrics.isInstrumental) return 'Marked as instrumental';
    for (final line in lyrics.lines) {
      if (!line.isInstrumentalGap && !line.isBlank) {
        return line.text.trim();
      }
    }
    return '';
  }

  @override
  Widget build(BuildContext context) {
    final subtitle = widget.track.artists.isEmpty
        ? widget.track.name
        : '${widget.track.name} • ${widget.track.artists}';
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 22),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Lyrics Source',
                        style: LyricLook.ui(
                          size: 19,
                          weight: FontWeight.w700,
                          color: Colors.white,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: LyricLook.ui(
                          size: 12.5,
                          weight: FontWeight.w500,
                          color: Colors.white.withValues(alpha: 0.52),
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Refresh sources',
                  onPressed: _loadAll,
                  icon: Icon(
                    Icons.refresh_rounded,
                    color: Colors.white.withValues(alpha: 0.78),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: EdgeInsets.zero,
                children: [
                  for (final provider in _providers) _buildRow(provider),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRow(LyricsProviderOption provider) {
    final isLoading = _loadingIds.contains(provider.id);
    final candidate = _results[provider.id];
    final available = candidate?.available == true;
    final lyrics = candidate?.lyrics;
    final active = _isCurrent(provider);
    final preview = lyrics != null ? _previewFor(lyrics) : '';
    final previewRtl = preview.isNotEmpty && LyricScripts.isRtl(preview);

    final Color titleColor;
    if (available) {
      titleColor = Colors.white;
    } else if (isLoading) {
      titleColor = Colors.white.withValues(alpha: 0.82);
    } else {
      titleColor = Colors.white.withValues(alpha: 0.36);
    }

    return Material(
      color: active ? Colors.white.withValues(alpha: 0.10) : Colors.transparent,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: available && lyrics != null
            ? () {
                HapticFeedback.selectionClick();
                Navigator.of(context).pop();
                widget.onSelect(lyrics);
              }
            : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            provider.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: LyricLook.ui(
                              size: 15.5,
                              weight:
                                  active ? FontWeight.w700 : FontWeight.w600,
                              color: titleColor,
                            ),
                          ),
                        ),
                        if (available && lyrics != null) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(
                                alpha: active ? 0.22 : 0.12,
                              ),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              _badgeFor(lyrics),
                              style: LyricLook.ui(
                                size: 10.5,
                                weight: FontWeight.w700,
                                color: Colors.white.withValues(alpha: 0.90),
                                letterSpacing: 0.2,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    if (isLoading)
                      Text(
                        'Checking ${provider.subtitle.toLowerCase()}…',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: LyricLook.ui(
                          size: 12.5,
                          weight: FontWeight.w400,
                          color: Colors.white.withValues(alpha: 0.48),
                        ),
                      )
                    else if (available && preview.isNotEmpty)
                      Directionality(
                        textDirection:
                            previewRtl ? TextDirection.rtl : TextDirection.ltr,
                        child: Text(
                          preview,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: LyricLook.ui(
                            size: 12.5,
                            weight: FontWeight.w400,
                            color: Colors.white.withValues(alpha: 0.62),
                            urdu: LyricScripts.hasUrdu(preview),
                          ),
                        ),
                      )
                    else
                      Text(
                        candidate?.unavailableReason ?? provider.subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: LyricLook.ui(
                          size: 12.5,
                          weight: FontWeight.w400,
                          color: Colors.white.withValues(alpha: 0.32),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              if (isLoading)
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white70,
                  ),
                )
              else if (active && available)
                const Icon(Icons.check_rounded, size: 20, color: Colors.white)
              else if (active)
                Icon(
                  Icons.check_rounded,
                  size: 20,
                  color: Colors.white.withValues(alpha: 0.45),
                )
              else if (available)
                Icon(
                  Icons.chevron_right_rounded,
                  size: 20,
                  color: Colors.white.withValues(alpha: 0.45),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LyricShareSheet extends StatefulWidget {
  final Track track;
  final ArtworkPalette palette;
  final SyncedLyrics lyrics;
  final Map<int, String> secondaryByIndex;
  final LyricLargerText largerText;
  final bool hideOriginal;
  final int initialIndex;
  final ScaffoldMessengerState? messenger;

  const _LyricShareSheet({
    required this.track,
    required this.palette,
    required this.lyrics,
    required this.secondaryByIndex,
    required this.largerText,
    required this.hideOriginal,
    required this.initialIndex,
    this.messenger,
  });

  @override
  State<_LyricShareSheet> createState() => _LyricShareSheetState();
}

class _LyricShareSheetState extends State<_LyricShareSheet> {
  late final List<int> _selectable = [
    for (var i = 0; i < widget.lyrics.lines.length; i++)
      if (!widget.lyrics.lines[i].isInstrumentalGap &&
          !widget.lyrics.lines[i].isBlank)
        i,
  ];
  late final Set<int> _selected = {
    if (_selectable.contains(widget.initialIndex))
      widget.initialIndex
    else if (_selectable.isNotEmpty)
      _selectable.first,
  };

  String get _attribution => '${widget.track.name}'
      '${widget.track.artists.isNotEmpty ? ' • ${widget.track.artists}' : ''}';

  String _primaryFor(int i) {
    final line = widget.lyrics.lines[i];
    if (line.isBackground) return '(${line.text})';
    final original = line.text;
    final secondary = widget.secondaryByIndex[i] ?? '';
    if (secondary.isEmpty) return original;
    if (widget.hideOriginal ||
        widget.largerText == LyricLargerText.pronunciation) {
      return secondary;
    }
    return original;
  }

  String get _snippet {
    final ordered = _selected.toList()..sort();
    return '"${ordered.map(_primaryFor).join('\n')}"\n— $_attribution';
  }

  void _copy(String text, String message) {
    Clipboard.setData(ClipboardData(text: text));
    Navigator.of(context).pop();
    (widget.messenger ?? ScaffoldMessenger.maybeOf(context))?.showSnackBar(
      SnackBar(content: Text(message), backgroundColor: LyricLook.sheet),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ordered = _selected.toList()..sort();
    final preview = ordered.map(_primaryFor).join('\n');
    final previewRtl =
        ordered.isNotEmpty && LyricScripts.isRtl(_primaryFor(ordered.first));
    final maxListH = MediaQuery.sizeOf(context).height * 0.32;

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 22),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Share Lyrics',
              style: LyricLook.ui(
                size: 19,
                weight: FontWeight.w700,
                color: Colors.white,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              'Tap lines to select',
              style: LyricLook.ui(
                size: 12.5,
                weight: FontWeight.w500,
                color: Colors.white.withValues(alpha: 0.5),
              ),
            ),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              constraints: const BoxConstraints(maxHeight: 190),
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    widget.palette.dominant.withValues(alpha: 0.72),
                    widget.palette.secondary.withValues(alpha: 0.85),
                  ],
                ),
                borderRadius: BorderRadius.circular(20),
              ),
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: previewRtl
                      ? CrossAxisAlignment.end
                      : CrossAxisAlignment.start,
                  children: [
                    Directionality(
                      textDirection:
                          previewRtl ? TextDirection.rtl : TextDirection.ltr,
                      child: Text(
                        preview.isEmpty ? 'No lines selected' : preview,
                        textAlign: TextAlign.start,
                        style: LyricLook.ui(
                          size: 19,
                          weight: FontWeight.w700,
                          color: Colors.white,
                          urdu: LyricScripts.hasUrdu(preview),
                          letterSpacing: -0.3,
                          lineHeight: 1.32,
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      _attribution,
                      style: LyricLook.ui(
                        size: 12.5,
                        weight: FontWeight.w600,
                        color: Colors.white.withValues(alpha: 0.72),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxListH),
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: _selectable.length,
                itemBuilder: (context, i) {
                  final idx = _selectable[i];
                  final on = _selected.contains(idx);
                  final text = _primaryFor(idx);
                  final rtl = LyricScripts.isRtl(text);
                  return InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () {
                      HapticFeedback.selectionClick();
                      setState(
                        () => on ? _selected.remove(idx) : _selected.add(idx),
                      );
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 9,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            on
                                ? Icons.check_circle_rounded
                                : Icons.circle_outlined,
                            size: 19,
                            color:
                                Colors.white.withValues(alpha: on ? 1.0 : 0.32),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Directionality(
                              textDirection:
                                  rtl ? TextDirection.rtl : TextDirection.ltr,
                              child: Text(
                                text,
                                textAlign: TextAlign.start,
                                style: LyricLook.ui(
                                  size: 14.5,
                                  weight:
                                      on ? FontWeight.w600 : FontWeight.w500,
                                  color: Colors.white
                                      .withValues(alpha: on ? 1.0 : 0.55),
                                  urdu: LyricScripts.hasUrdu(text),
                                  lineHeight: 1.3,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _selected.isEmpty
                        ? null
                        : () => _copy(
                              _snippet,
                              '${_selected.length} line(s) copied',
                            ),
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.white,
                      foregroundColor: LyricLook.ink,
                      side: BorderSide.none,
                    ),
                    icon: const Icon(Icons.format_quote_rounded, size: 18),
                    label: const Text('Copy selection'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton.tonalIcon(
                    onPressed: () => _copy(
                      '$_attribution\n\n${widget.lyrics.plainText}',
                      'Full lyrics copied',
                    ),
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.white.withValues(alpha: 0.14),
                      foregroundColor: Colors.white,
                      side: BorderSide.none,
                    ),
                    icon: const Icon(Icons.copy_rounded, size: 18),
                    label: const Text('Copy all'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _LyricPillToggle extends StatelessWidget {
  final String tooltip;
  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _LyricPillToggle({
    required this.tooltip,
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final fg = active ? Colors.white : Colors.white.withValues(alpha: 0.50);
    return GlowSurface(
      onTap: onTap,
      tooltip: tooltip,
      glowColor: Colors.white,
      glowSize: 64,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 17, color: fg),
          const SizedBox(width: 5),
          Text(
            label,
            style: LyricLook.ui(
              size: 12.5,
              weight: FontWeight.w700,
              color: fg,
            ),
          ),
        ],
      ),
    );
  }
}

class _LyricIconButton extends StatelessWidget {
  final String tooltip;
  final IconData icon;
  final VoidCallback onTap;
  final bool active;
  final bool loading;

  const _LyricIconButton({
    required this.tooltip,
    required this.icon,
    required this.onTap,
    this.active = false,
    this.loading = false,
  });

  @override
  Widget build(BuildContext context) {
    return GlowIconButton(
      tooltip: tooltip,
      glowColor: Colors.white,
      size: 36,
      glowSize: 48,
      icon: loading
          ? const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: Colors.white70,
              ),
            )
          : Icon(
              icon,
              size: 19,
              color: Colors.white.withValues(alpha: active ? 1.0 : 0.78),
            ),
      onPressed: onTap,
    );
  }
}
