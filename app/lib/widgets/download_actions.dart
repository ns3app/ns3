import 'package:flutter/material.dart';

import '../models.dart';
import '../services/downloads_manager.dart';
import '../services/provider_guard.dart';
import '../services/song_cache.dart';

String _onlineOnlyMessage = 'Online streaming only — downloads and offline '
    'caching are not available for Apple Music tracks';

bool _isOnlineOnlyTrack(DownloadEntry? entry, String source) =>
    isOnlineOnlySource(source) || isOnlineOnlySource(entry?.track.source);

/// Human-readable status for an offline download entry (or its absence).
String downloadStatusLabel(DownloadEntry? entry, {String source = ''}) {
  if (_isOnlineOnlyTrack(entry, source)) return 'Online streaming only';
  if (entry == null) return 'Not downloaded';
  switch (entry.status) {
    case DownloadStatus.queued:
      return 'Queued for download';
    case DownloadStatus.downloading:
      final total = entry.totalBytes;
      final detail = total != null && total > 0
          ? '${formatBytes(entry.bytes)} / ${formatBytes(total)}'
          : (entry.bytes > 0 ? formatBytes(entry.bytes) : '');
      return detail.isEmpty
          ? 'Downloading… ${entry.percent}%'
          : 'Downloading… ${entry.percent}% • $detail';
    case DownloadStatus.paused:
      return entry.percent > 0 ? 'Paused • ${entry.percent}%' : 'Paused';
    case DownloadStatus.completed:
      return 'Available offline • ${formatBytes(entry.bytes)}';
    case DownloadStatus.failed:
      return entry.error.isEmpty
          ? 'Download failed'
          : 'Download failed • ${entry.error}';
  }
}

IconData downloadActionIcon(DownloadEntry? entry, {String source = ''}) {
  if (_isOnlineOnlyTrack(entry, source)) return Icons.cloud_outlined;
  if (entry == null) return Icons.download_rounded;
  switch (entry.status) {
    case DownloadStatus.queued:
    case DownloadStatus.downloading:
      return Icons.pause_circle_outline_rounded;
    case DownloadStatus.paused:
      return Icons.play_circle_outline_rounded;
    case DownloadStatus.failed:
      return Icons.refresh_rounded;
    case DownloadStatus.completed:
      return Icons.delete_outline_rounded;
  }
}

String downloadActionLabel(DownloadEntry? entry, {String source = ''}) {
  if (_isOnlineOnlyTrack(entry, source)) return 'Online streaming only';
  if (entry == null) return 'Download offline';
  switch (entry.status) {
    case DownloadStatus.queued:
    case DownloadStatus.downloading:
      return 'Pause download';
    case DownloadStatus.paused:
      return 'Resume download';
    case DownloadStatus.failed:
      return 'Retry download';
    case DownloadStatus.completed:
      return 'Remove download';
  }
}

/// Handles the primary download action for [track] and shows a confirmation
/// toast. The action toggles through download → pause/resume/retry → remove.
Future<void> handleTrackDownloadAction(
  BuildContext context,
  Track track,
) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (isOnlineOnlySource(track.source)) {
    messenger
      ?..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(_onlineOnlyMessage)));
    return;
  }
  if (track.id.startsWith('local:')) {
    messenger?.showSnackBar(
      const SnackBar(
          content: Text('Local files are already available offline')),
    );
    return;
  }
  final manager = DownloadsManager.instance;
  final entry = manager.entryForTrack(track);
  String message;
  if (entry == null) {
    final added = await manager.downloadTrack(track);
    message = added
        ? 'Added "${track.name}" to offline downloads'
        : 'Already downloaded or queued';
  } else if (entry.status == DownloadStatus.completed) {
    await manager.removeTrack(track);
    message = 'Removed download "${track.name}"';
  } else if (entry.status == DownloadStatus.queued ||
      entry.status == DownloadStatus.downloading) {
    final paused = await manager.pause(entry.key);
    message = paused ? 'Download paused' : 'Could not pause download';
  } else if (entry.status == DownloadStatus.paused) {
    final resumed = await manager.resume(entry.key);
    message = resumed ? 'Download resumed' : 'Could not resume download';
  } else {
    final retried = await manager.retry(entry.key);
    message = retried ? 'Retrying download' : 'Could not retry download';
  }
  messenger
    ?..clearSnackBars()
    ..showSnackBar(SnackBar(content: Text(message)));
}

/// Queues all downloadable tracks in [tracks] and shows a summary toast.
Future<void> downloadTracksFromUi(
  BuildContext context,
  Iterable<Track> tracks, {
  String? label,
}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final all = tracks
      .where((track) => track.id.isNotEmpty && !track.id.startsWith('local:'))
      .toList(growable: false);
  final list = all
      .where((track) => !isOnlineOnlySource(track.source))
      .toList(growable: false);
  if (list.isEmpty) {
    final hasOnlineOnly = all.any((t) => isOnlineOnlySource(t.source));
    messenger
      ?..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text(
            hasOnlineOnly
                ? _onlineOnlyMessage
                : 'No downloadable songs in this list',
          ),
        ),
      );
    return;
  }
  final added = await DownloadsManager.instance.downloadTracks(list);
  final where = label == null || label.isEmpty ? '' : ' from "$label"';
  final message = added > 0
      ? 'Added $added ${added == 1 ? 'song' : 'songs'}$where to offline downloads'
      : 'Already downloaded or queued';
  messenger
    ?..clearSnackBars()
    ..showSnackBar(SnackBar(content: Text(message)));
}

/// Small live badge shown next to song rows when a track is downloaded or
/// actively downloading.
class TrackOfflineBadge extends StatelessWidget {
  final Track track;
  final double size;

  const TrackOfflineBadge({super.key, required this.track, this.size = 16});

  @override
  Widget build(BuildContext context) {
    if (track.id.startsWith('local:') ||
        isOnlineOnlySource(track.source)) {
      return const SizedBox.shrink();
    }
    return ListenableBuilder(
      listenable: DownloadsManager.instance,
      builder: (context, _) {
        final entry = DownloadsManager.instance.entryForTrack(track);
        if (entry == null) return const SizedBox.shrink();
        final scheme = Theme.of(context).colorScheme;
        switch (entry.status) {
          case DownloadStatus.completed:
            return Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Tooltip(
                message: 'Available offline',
                child: Icon(
                  Icons.download_done_rounded,
                  size: size,
                  color: scheme.primary,
                ),
              ),
            );
          case DownloadStatus.downloading:
            return Padding(
              padding: const EdgeInsets.only(right: 6),
              child: SizedBox(
                width: size,
                height: size,
                child: CircularProgressIndicator(
                  value: entry.progress > 0 ? entry.progress : null,
                  strokeWidth: 2,
                ),
              ),
            );
          case DownloadStatus.queued:
          case DownloadStatus.paused:
          case DownloadStatus.failed:
            return Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Tooltip(
                message: downloadStatusLabel(entry),
                child: Icon(
                  entry.status == DownloadStatus.failed
                      ? Icons.error_outline_rounded
                      : (entry.status == DownloadStatus.paused
                          ? Icons.pause_circle_outline_rounded
                          : Icons.downloading_rounded),
                  size: size,
                  color: entry.status == DownloadStatus.failed
                      ? scheme.error
                      : scheme.onSurfaceVariant,
                ),
              ),
            );
        }
      },
    );
  }
}
