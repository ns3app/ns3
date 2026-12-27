import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../models.dart';
import '../services/artwork_palette.dart';
import '../services/lyric_models.dart';
import '../services/lyrics_service.dart';
import '../services/player_controller.dart';
import 'cover_art.dart';
import 'glow_button.dart';

/// Shared script detection for Urdu / Arabic / Persian shaping and RTL layout.
class LyricScripts {
  const LyricScripts._();

  static final RegExp urduArabic = RegExp(
    r'[\u0600-\u06FF\u0750-\u077F\u08A0-\u08FF\uFB50-\uFDFF\uFE70-\uFEFF]',
  );
  static final RegExp latin = RegExp(r'[A-Za-z]');

  static bool hasUrdu(String text) => urduArabic.hasMatch(text);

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
  static const double height = 1.18;
  static const double tracking = -0.45;
  static const double blockGap = 22.0;
  static const double unlitAlpha = 0.35;
  static const double anchor = 0.26;

  static const double dotSize = 12.0;
  static const double dotGap = 10.0;
  static const double dotPadV = 10.0;

  /// Background-vocal (`ttm:role="x-bg"`) presentation.
  static const double bgScale = 0.72;
  static const double bgIndent = 28.0;

  static const Color sheet = Color(0xFF1C1C1E);
  static const Color ink = Color(0xFF0E0E10);

  static double fontSize({required bool fullscreen, required bool urdu}) =>
      (fullscreen ? 32.0 : 30.0) + (urdu ? 2.0 : 0.0);

  static double secondarySize({required bool fullscreen, required bool urdu}) =>
      (fullscreen ? 17.5 : 16.0) + (urdu ? 0.5 : 0.0);

  static List<String> familyFallback(bool urdu) =>
      urdu ? LyricScripts.urduFallback : fallback;

  static String? familyFor(bool urdu) => urdu ? 'Noto Sans Arabic' : family;

  /// Monotonic depth-of-field ladder. Never resets to sharp far away.
  static double blurFor(int d, {required bool past}) {
    if (d == 0) return 0.0;
    if (past) return d == 1 ? 3.0 : 6.0;
    switch (d) {
      case 1:
        return 0.0;
      case 2:
        return 2.0;
      case 3:
        return 4.0;
      default:
        return 6.0;
    }
  }

  static double opacityFor(int d, {required bool past}) {
    if (d == 0) return 1.0;
    if (past) return d == 1 ? 0.16 : 0.10;
    switch (d) {
      case 1:
        return 0.42;
      case 2:
        return 0.30;
      case 3:
        return 0.24;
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
  final ValueChanged<double>? onOverscrollDragUpdate;
  final ValueChanged<double>? onOverscrollDragEnd;

  const LiveLyricsView({
    super.key,
    required this.track,
    required this.palette,
    this.fullscreen = false,
    this.showHeader = true,
    this.onToggleFullscreen,
    this.onClose,
    this.isFullyExpanded,
    this.onOverscrollDragUpdate,
    this.onOverscrollDragEnd,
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
  bool _hideOriginal = false;
  bool _loadingPronunciation = false;
  bool _loadingTranslation = false;
  bool _pronunciationFailed = false;
  bool _translationFailed = false;
  LyricLargerText _largerText = LyricLargerText.lyrics;

  int _activeLeadPos = -1;
  int _activeIndex = -1;
  int _waveSeq = 0;
  bool _waveForward = true;
  bool _userScrolling = false;
  Timer? _resumeScrollTimer;
  String? _loadedTrackKey;

  int? _seekPendingMs;
  final Stopwatch _seekClock = Stopwatch();

  bool _handingOffPullDown = false;
  final VelocityTracker _pullTracker =
      VelocityTracker.withKind(PointerDeviceKind.touch);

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

  void _onLyricsPointerDown(PointerDownEvent e) {
    _pullTracker.addPosition(e.timeStamp, e.position);
    if (_handingOffPullDown) setState(() => _handingOffPullDown = false);
  }

  void _onLyricsPointerMove(PointerMoveEvent e) {
    final onUpdate = widget.onOverscrollDragUpdate;
    if (onUpdate == null) return;
    final expanded = widget.isFullyExpanded?.value ?? true;
    final atTop = _scroll.hasClients && _scroll.offset <= 0.5;
    if ((!_handingOffPullDown && expanded && atTop && e.delta.dy > 0) ||
        (_handingOffPullDown && e.delta.dy != 0)) {
      if (!_handingOffPullDown) {
        if (_scroll.hasClients && _scroll.offset != 0.0) _scroll.jumpTo(0.0);
        setState(() => _handingOffPullDown = true);
      }
      _pullTracker.addPosition(e.timeStamp, e.position);
      onUpdate(e.delta.dy);
    }
  }

  void _onLyricsPointerEnd(PointerEvent e) {
    if (!_handingOffPullDown) return;
    _pullTracker.addPosition(e.timeStamp, e.position);
    final vy = _pullTracker.getVelocity().pixelsPerSecond.dy;
    setState(() => _handingOffPullDown = false);
    widget.onOverscrollDragEnd?.call(vy);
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
        _isCurrentTrack() &&
        _lyrics?.isSynced == true;
    if (shouldTick) {
      final pos = _authoritativePosMs;
      _anchorPosMs = pos;
      _clock
        ..reset()
        ..start();
      if ((pos - _positionMs.value).abs() > 250 || pos > _positionMs.value) {
        _positionMs.value = pos;
      }
      if (!_clockTicker.isActive) _clockTicker.start();
    } else if (_clockTicker.isActive) {
      _clockTicker.stop();
      _clock.stop();
    }
  }

  void _onClockTick(Duration _) {
    if (!mounted) return;
    if (!PlayerController.instance.playing || !_isCurrentTrack()) {
      if (_clockTicker.isActive) _clockTicker.stop();
      _clock.stop();
      return;
    }
    final speed = PlayerController.instance.speed;
    final elapsedMs = (_clock.elapsedMilliseconds * speed).round();
    final predicted = _anchorPosMs + elapsedMs.clamp(0, 320);
    if (predicted > _positionMs.value ||
        (_positionMs.value - predicted) > 250) {
      _positionMs.value = predicted;
    }
    _updateActiveIndex(_positionMs.value);
  }

  void _onProgressChanged() {
    if (!mounted) return;
    if (!_isCurrentTrack()) return;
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
    if ((ms - _positionMs.value).abs() > 250 || ms > _positionMs.value) {
      _positionMs.value = ms;
    }
    _updateActiveIndex(ms);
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
    if (p == _activeLeadPos) return;
    final forward = p > _activeLeadPos;
    final lineIndex = _leadIdx[p];
    _safeSetState(() {
      _waveForward = forward;
      _waveSeq++;
      _activeLeadPos = p;
      _activeIndex = lineIndex;
    });
    if (!_userScrolling && lineIndex >= 0) {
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
    _loadedTrackKey = _identityFor(track);
    _seekPendingMs = null;
    _seekClock.stop();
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
      _hideOriginal = false;
      _translationVisible = false;
      _leadIdx = const [];
      _leadPos = const {};
      _bgAnchor = const {};
      _agentFirstLines = const {};
      _activeLeadPos = -1;
      _activeIndex = -1;
      _userScrolling = false;
      _lineKeys.clear();
      _pronWordsCache.clear();
    });

    final data = await LyricsService.instance.load(track);
    if (!mounted || _loadedTrackKey != _identityFor(track)) return;

    final nonLatin =
        data.hasLyrics && LyricsService.hasNonLatinScript(data.plainText);
    final currentPos = PlayerController.instance.player.position.inMilliseconds;
    _anchorPosMs = currentPos;
    _clock
      ..reset()
      ..start();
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
    });
    _syncClockState();

    if (_activeIndex >= 0) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _scrollToLine(_activeIndex, instant: true),
      );
    }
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
        _loadedTrackKey != LyricsService.cacheKey(trackId, source: source)) {
      return;
    }
    setState(() {
      _pronunciations = result;
      _pronunciationFailed = result == null;
      _pronWordsCache.clear();
      _loadingPronunciation = false;
    });
    if (result != null && !_userScrolling && _activeIndex >= 0) {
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
        _loadedTrackKey != LyricsService.cacheKey(trackId, source: source)) {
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
      if (next) _pronunciationVisible = false;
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
    if (_activeLeadPos < 0) return index;
    final line = _lyrics!.lines[index];
    final p = line.isLead
        ? (_leadPos[index] ?? 0)
        : (_leadPos[_bgAnchor[index] ?? -1] ?? _activeLeadPos);
    return (p - _activeLeadPos).abs();
  }

  bool _isPastFor(int index) {
    if (_activeLeadPos < 0) return false;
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
      if (total > 0 && retry < 2) {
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
    if (instant) {
      _scroll.jumpTo(clamped);
    } else {
      _scroll.animateTo(
        clamped,
        duration: const Duration(milliseconds: 580),
        curve: const Cubic(0.18, 1.0, 0.30, 1.0),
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
    showModalBottomSheet<void>(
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
                    checked: _hideOriginal,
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
                        Navigator.of(sheetCtx).pop();
                        if (lyrics != null) {
                          unawaited(
                            _fetchPronunciation(widget.track.id, lyrics,
                                source: widget.track.source),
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
                        Navigator.of(sheetCtx).pop();
                        if (lyrics != null) {
                          unawaited(_fetchTranslation(widget.track.id, lyrics,
                              source: widget.track.source));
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

  void _openShareSheet({int? lineIndex}) {
    final lyrics = _lyrics;
    if (lyrics == null || !lyrics.hasLyrics) return;
    final initial =
        (lineIndex != null && lineIndex >= 0 && lineIndex < lyrics.lines.length)
            ? lineIndex
            : (_activeIndex >= 0 && _activeIndex < lyrics.lines.length)
                ? _activeIndex
                : 0;
    showModalBottomSheet<void>(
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
        secondaryFor: _secondaryFor,
        largerText: _largerText,
        hideOriginal: _hideOriginal,
        initialIndex: initial,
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
    _positionMs.value = line.startMs;

    final forward = index >= _activeIndex;
    setState(() {
      _userScrolling = false;
      _waveForward = forward;
      _waveSeq++;
      if (line.isLead) {
        _activeLeadPos = _leadPos[index] ?? _activeLeadPos;
        _activeIndex = index;
      }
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
    final hasIntro = lyrics != null && _hasIntroGap(lyrics);
    final showControlsBar = lyrics?.hasLyrics == true;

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
                ShaderMask(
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
                    child: Listener(
                      onPointerDown: _onLyricsPointerDown,
                      onPointerMove: _onLyricsPointerMove,
                      onPointerUp: _onLyricsPointerEnd,
                      onPointerCancel: _onLyricsPointerEnd,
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
                      if (_hasNonLatin)
                        _LyricIconButton(
                          tooltip: 'Translation & Pronunciation',
                          icon: Icons.translate_rounded,
                          onTap: _openTextOptionsSheet,
                          active: _hasSecondary,
                          loading: _loadingPronunciation || _loadingTranslation,
                        ),
                      const Spacer(),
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
                  ),
                ),
            ],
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
    final scrollable = canScroll && !_handingOffPullDown;
    final duet = lyrics.isDuet;

    return ListView.builder(
      controller: _scroll,
      scrollCacheExtent: const ScrollCacheExtent.pixels(900),
      physics: scrollable
          ? const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics())
          : const NeverScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(
        10,
        widget.fullscreen ? 116 : 74,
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
            child: AnimatedOpacity(
              opacity: showIntroDots ? 1.0 : 0.0,
              duration: const Duration(milliseconds: 280),
              curve: Curves.easeOutCubic,
              child: Padding(
                padding: const EdgeInsets.only(
                  bottom: LyricLook.blockGap,
                  left: 6,
                  right: 6,
                ),
                child: Align(
                  alignment:
                      isRtlIntro ? Alignment.centerRight : Alignment.centerLeft,
                  child: _InstrumentalDots(
                    positionMs: _positionMs,
                    startMs: 0,
                    endMs: firstLine.startMs,
                  ),
                ),
              ),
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
        final isActive = !isBg && isSynced && index == _activeIndex;
        final distance = _distanceFor(index);
        final isPast = _isPastFor(index);

        final double targetOpacity;
        final double targetBlur;
        if (!isSynced) {
          targetOpacity = 0.92;
          targetBlur = 0.0;
        } else if (_userScrolling) {
          targetOpacity = isActive ? 1.0 : (isBg ? 0.55 : 0.55);
          targetBlur = 0.0;
        } else if (isBg) {
          // Background vocals stay a tier below the lead ladder.
          targetOpacity = (LyricLook.opacityFor(distance, past: isPast) * 0.85)
              .clamp(0.10, 0.80);
          targetBlur = LyricLook.blurFor(distance, past: isPast) * 0.6;
        } else {
          targetOpacity = LyricLook.opacityFor(distance, past: isPast);
          targetBlur = LyricLook.blurFor(distance, past: isPast);
        }

        final double waveLagPx;
        final int waveDelayMs;
        if (!isSynced || _userScrolling || _activeLeadPos < 0 || distance > 6) {
          waveLagPx = 0.0;
          waveDelayMs = 0;
        } else if (_waveForward) {
          final ahead = distance.clamp(0, 5);
          waveLagPx = ahead == 0 ? 7.0 : (ahead * 10.0 + 6.0);
          waveDelayMs = ahead * 55;
        } else {
          final behind = distance.clamp(0, 4);
          waveLagPx = behind == 0 ? -6.0 : -(behind * 8.0);
          waveDelayMs = behind * 45;
        }

        final targetScale = !isSynced
            ? 1.0
            : isActive
                ? 1.0
                : _userScrolling
                    ? 0.98
                    : 0.96;

        final isRtl = LyricScripts.isRtl(line.text);
        final hasUrdu = LyricScripts.hasUrdu(line.text);
        final isMarker = LyricScripts.isMarker(line.text);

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

        final showAgentCaption = duet &&
            !isBg &&
            _agentFirstLines.contains(index) &&
            (line.agentId != null &&
                (lyrics.agents[line.agentId] ?? '').isNotEmpty);

        return RepaintBoundary(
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
                  blurSigma: targetBlur,
                  isRtl: rightSide ? !primaryIsRtl : primaryIsRtl,
                  waveSeq: _waveSeq,
                  waveLagPx: waveLagPx,
                  waveDelayMs: waveDelayMs,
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
                      if (isMarker && isSynced)
                        Align(
                          alignment: rightSide
                              ? Alignment.centerRight
                              : Alignment.centerLeft,
                          child: isActive || _activeIndex < 0
                              ? _InstrumentalDots(
                                  positionMs: _positionMs,
                                  startMs: line.startMs,
                                  endMs: nextStartMs,
                                )
                              : const _InstrumentalDots.idle(),
                        )
                      else if (isBg)
                        // Background vocals sing concurrently with the lead.
                        ValueListenableBuilder<int>(
                          valueListenable: _positionMs,
                          builder: (context, now, _) {
                            final lit = isSynced &&
                                now >= line.startMs - 90 &&
                                now <= line.endMs + 300;
                            if (lit && line.words.isNotEmpty) {
                              return _KaraokeWordLine(
                                words: line.words,
                                positionMs: _positionMs,
                                fontSize: lineSize,
                                isRtl: primaryIsRtl,
                                hasUrdu: primaryHasUrdu,
                                alignment: rightSide
                                    ? WrapAlignment.end
                                    : WrapAlignment.start,
                              );
                            }
                            return Directionality(
                              textDirection: primaryIsRtl
                                  ? TextDirection.rtl
                                  : TextDirection.ltr,
                              child: Text(
                                line.text,
                                textAlign:
                                    rightSide ? TextAlign.end : TextAlign.start,
                                style: TextStyle(
                                  color: Colors.white.withValues(
                                    alpha: lit ? 0.90 : 0.60,
                                  ),
                                  fontFamily:
                                      LyricLook.familyFor(primaryHasUrdu),
                                  fontFamilyFallback:
                                      LyricLook.familyFallback(primaryHasUrdu),
                                  fontSize: lineSize,
                                  fontWeight: LyricLook.weight,
                                  height:
                                      primaryHasUrdu ? 1.6 : LyricLook.height,
                                  letterSpacing:
                                      primaryHasUrdu ? 0.0 : LyricLook.tracking,
                                ),
                              ),
                            );
                          },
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
                              letterSpacing:
                                  primaryHasUrdu ? 0.0 : LyricLook.tracking,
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
                      AnimatedSize(
                        duration: const Duration(milliseconds: 220),
                        curve: Curves.easeOutCubic,
                        alignment:
                            rightSide ? Alignment.topRight : Alignment.topLeft,
                        child: secondaryText != null
                            ? Padding(
                                padding: EdgeInsets.only(
                                    top: secondaryHasUrdu ? 2 : 5),
                                child: Directionality(
                                  textDirection: secondaryIsRtl
                                      ? TextDirection.rtl
                                      : TextDirection.ltr,
                                  child: Text(
                                    secondaryText,
                                    textAlign: rightSide
                                        ? TextAlign.end
                                        : TextAlign.start,
                                    style: TextStyle(
                                      color: isActive || !isSynced
                                          ? Colors.white.withValues(alpha: 0.72)
                                          : Colors.white
                                              .withValues(alpha: 0.44),
                                      fontFamily: LyricLook.familyFor(
                                        secondaryHasUrdu,
                                      ),
                                      fontFamilyFallback:
                                          LyricLook.familyFallback(
                                        secondaryHasUrdu,
                                      ),
                                      fontSize: LyricLook.secondarySize(
                                        fullscreen: widget.fullscreen,
                                        urdu: secondaryHasUrdu,
                                      ),
                                      fontWeight: isActive
                                          ? FontWeight.w600
                                          : FontWeight.w500,
                                      letterSpacing:
                                          secondaryHasUrdu ? 0.0 : -0.1,
                                      height: secondaryHasUrdu ? 1.56 : 1.28,
                                    ),
                                  ),
                                ),
                              )
                            : const SizedBox.shrink(),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _AppleLyricLineShell extends StatefulWidget {
  final double scale;
  final double opacity;
  final double blurSigma;
  final bool isRtl;
  final int waveSeq;
  final double waveLagPx;
  final int waveDelayMs;
  final Widget child;

  const _AppleLyricLineShell({
    required this.scale,
    required this.opacity,
    required this.blurSigma,
    required this.isRtl,
    required this.waveSeq,
    required this.waveLagPx,
    required this.waveDelayMs,
    required this.child,
  });

  @override
  State<_AppleLyricLineShell> createState() => _AppleLyricLineShellState();
}

class _AppleLyricLineShellState extends State<_AppleLyricLineShell>
    with SingleTickerProviderStateMixin {
  late final AnimationController _waveCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 680),
    value: 1.0,
  );
  double _startOffset = 0.0;
  double _delayFrac = 0.0;

  double _currentDy() {
    final raw = _waveCtrl.value;
    if (raw >= 1.0 || _startOffset == 0.0) return 0.0;
    return _startOffset *
        (1.0 -
            const Cubic(0.16, 1.0, 0.30, 1.0).transform(
              ((raw - _delayFrac) / (1.0 - _delayFrac)).clamp(0.0, 1.0),
            ));
  }

  @override
  void didUpdateWidget(_AppleLyricLineShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.waveSeq != widget.waveSeq && widget.waveLagPx.abs() > 0.5) {
      _startOffset = (_currentDy() + widget.waveLagPx).clamp(-56.0, 64.0);
      _delayFrac = (widget.waveDelayMs / 680.0).clamp(0.0, 0.48);
      _waveCtrl.forward(from: 0.0);
    }
  }

  @override
  void dispose() {
    _waveCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _waveCtrl,
      builder: (context, child) {
        final dy = _currentDy();
        return dy == 0.0
            ? child!
            : Transform.translate(offset: Offset(0, dy), child: child);
      },
      child: AnimatedScale(
        scale: widget.scale,
        alignment: widget.isRtl ? Alignment.centerRight : Alignment.centerLeft,
        duration: const Duration(milliseconds: 380),
        curve: const Cubic(0.20, 1.0, 0.32, 1.0),
        child: AnimatedOpacity(
          opacity: widget.opacity,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut,
          child: TweenAnimationBuilder<double>(
            tween: Tween<double>(end: widget.blurSigma),
            duration: const Duration(milliseconds: 280),
            curve: Curves.easeOutCubic,
            child: widget.child,
            builder: (context, sigma, child) {
              final q = (sigma * 4).round() / 4.0;
              if (q <= 0.1) return child!;
              return ImageFiltered(
                imageFilter: ui.ImageFilter.blur(
                  sigmaX: q,
                  sigmaY: q,
                  tileMode: TileMode.decal,
                ),
                child: child,
              );
            },
          ),
        ),
      ),
    );
  }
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
    return ValueListenableBuilder<int>(
      valueListenable: positionMs,
      builder: (context, nowMs, _) {
        return MergeSemantics(
          child: Directionality(
            textDirection: textDir,
            child: Wrap(
              textDirection: textDir,
              alignment: alignment,
              spacing: hasUrdu ? 9 : (fontSize >= 30 ? 7.6 : 6.4),
              runSpacing: 2,
              children: [
                for (final word in words)
                  _KaraokeWordToken(
                    word: word,
                    nowMs: nowMs,
                    fontSize: fontSize,
                    isRtl: isRtl,
                    hasUrdu: hasUrdu || LyricScripts.hasUrdu(word.text),
                  ),
              ],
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
    final dur = (word.endMs - word.startMs).clamp(60, 10000);
    final rawProgress = ((nowMs - word.startMs) / dur).clamp(0.0, 1.0);
    final sustained = ((dur - 260) / 560.0).clamp(0.0, 1.0);
    final afterMs = nowMs - word.endMs;

    final double scale;
    final double glow;
    if (nowMs < word.startMs) {
      scale = 1.0;
      glow = 0.0;
    } else if (rawProgress < 1.0) {
      scale = 1.0 + (0.030 * sustained * math.sin(rawProgress * math.pi));
      glow = math.sin(rawProgress * math.pi * 0.5);
    } else {
      final settleT =
          Curves.easeOutCubic.transform((afterMs / 420.0).clamp(0.0, 1.0));
      scale = 1.0;
      glow = ui.lerpDouble(1.0, 0.0, settleT)!;
    }

    final unlitColor = Colors.white.withValues(alpha: LyricLook.unlitAlpha);
    final glyphStyle = TextStyle(
      color: rawProgress <= 0.0 ? unlitColor : Colors.white,
      fontFamily: LyricLook.familyFor(hasUrdu),
      fontFamilyFallback: LyricLook.familyFallback(hasUrdu),
      fontSize: fontSize,
      fontWeight: hasUrdu ? FontWeight.w700 : LyricLook.weight,
      height: hasUrdu ? 1.68 : LyricLook.height,
      letterSpacing: hasUrdu ? 0.0 : LyricLook.tracking,
    );

    final bloomShadows = glow > 0.02
        ? [
            Shadow(
              color: Colors.white
                  .withValues(alpha: (0.20 + 0.10 * sustained) * glow),
              blurRadius: 11 + 3 * sustained,
            ),
            Shadow(
              color: Colors.white
                  .withValues(alpha: (0.08 + 0.06 * sustained) * glow),
              blurRadius: 22 + 6 * sustained,
            ),
          ]
        : null;

    final pad =
        hasUrdu ? const EdgeInsets.symmetric(vertical: 3) : EdgeInsets.zero;

    Widget rendered;
    if (rawProgress > 0.0 && rawProgress < 1.0) {
      const feather = 0.20;
      final lead = rawProgress * (1.0 + feather) - feather;
      final s1 = lead.clamp(0.0, 1.0);
      final s2 = (lead + feather).clamp(0.0, 1.0);
      final sweptGlyph = ShaderMask(
        blendMode: BlendMode.srcIn,
        shaderCallback: (bounds) => LinearGradient(
          begin: isRtl ? Alignment.centerRight : Alignment.centerLeft,
          end: isRtl ? Alignment.centerLeft : Alignment.centerRight,
          colors: [Colors.white, Colors.white, unlitColor, unlitColor],
          stops: [0.0, s1, s2, 1.0],
        ).createShader(bounds),
        child: Padding(
          padding: pad,
          child: Text(word.text, style: glyphStyle),
        ),
      );
      rendered = bloomShadows == null
          ? sweptGlyph
          : Stack(
              clipBehavior: Clip.none,
              children: [
                ExcludeSemantics(
                  child: Padding(
                    padding: pad,
                    child: Text(
                      word.text,
                      style: glyphStyle.copyWith(
                        color: Colors.transparent,
                        shadows: bloomShadows,
                      ),
                    ),
                  ),
                ),
                sweptGlyph,
              ],
            );
    } else {
      rendered = Padding(
        padding: pad,
        child: Text(
          word.text,
          style: bloomShadows == null
              ? glyphStyle
              : glyphStyle.copyWith(shadows: bloomShadows),
        ),
      );
    }

    return scale == 1.0
        ? rendered
        : Transform.scale(
            scale: scale,
            alignment: Alignment.bottomCenter,
            child: rendered,
          );
  }
}

class _InstrumentalDots extends StatelessWidget {
  final ValueNotifier<int>? positionMs;
  final int startMs;
  final int endMs;

  const _InstrumentalDots({
    required this.positionMs,
    required this.startMs,
    required this.endMs,
  });

  const _InstrumentalDots.idle()
      : positionMs = null,
        startMs = 0,
        endMs = 0;

  static Widget _dot(double scale, double alpha, double glow, bool last) {
    return Padding(
      padding: EdgeInsets.only(right: last ? 0 : LyricLook.dotGap),
      child: Transform.scale(
        scale: scale,
        child: Container(
          width: LyricLook.dotSize,
          height: LyricLook.dotSize,
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: alpha),
            shape: BoxShape.circle,
            boxShadow: glow > 0.01
                ? [
                    BoxShadow(
                      color: Colors.white.withValues(alpha: glow),
                      blurRadius: 8,
                    ),
                  ]
                : null,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final notifier = positionMs;
    if (notifier == null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: LyricLook.dotPadV),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: List.generate(3, (i) => _dot(1.0, 0.30, 0.0, i == 2)),
        ),
      );
    }
    final total = (endMs - startMs).clamp(500, 120000);
    return ValueListenableBuilder<int>(
      valueListenable: notifier,
      builder: (context, nowMs, _) {
        final p = ((nowMs - startMs) / total).clamp(0.0, 1.0);
        final breath = (nowMs % 1600) / 1600.0;
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: LyricLook.dotPadV),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: List.generate(3, (i) {
              final segStart = i / 3.0;
              final segEnd = (i + 1) / 3.0;
              final fill =
                  ((p - segStart) / (segEnd - segStart)).clamp(0.0, 1.0);
              final wave =
                  0.5 + 0.5 * math.sin(2 * math.pi * (breath - i * 0.18));
              return _dot(
                0.94 + 0.14 * fill + 0.06 * wave,
                0.30 + 0.55 * fill,
                fill > 0.35 ? 0.22 * fill : 0.0,
                i == 2,
              );
            }),
          ),
        );
      },
    );
  }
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

class _LyricShareSheet extends StatefulWidget {
  final Track track;
  final ArtworkPalette palette;
  final SyncedLyrics lyrics;
  final String Function(int index, String original) secondaryFor;
  final LyricLargerText largerText;
  final bool hideOriginal;
  final int initialIndex;

  const _LyricShareSheet({
    required this.track,
    required this.palette,
    required this.lyrics,
    required this.secondaryFor,
    required this.largerText,
    required this.hideOriginal,
    required this.initialIndex,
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
    final secondary = widget.secondaryFor(i, original);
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
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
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
