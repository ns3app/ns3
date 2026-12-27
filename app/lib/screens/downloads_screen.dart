import 'dart:async';

import 'package:flutter/material.dart';

import '../models.dart';
import '../play.dart';
import '../services/downloads_manager.dart';
import '../services/song_cache.dart';
import '../widgets/common.dart';
import '../widgets/cover_art.dart';

/// Persistent offline library: active queue, failed downloads and completed
/// downloads with pause/resume/retry/remove and playback controls.
class DownloadsScreen extends StatefulWidget {
  const DownloadsScreen({super.key});

  @override
  State<DownloadsScreen> createState() => _DownloadsScreenState();
}

class _DownloadsScreenState extends State<DownloadsScreen> {
  @override
  void initState() {
    super.initState();
    unawaited(DownloadsManager.instance.init());
  }

  Future<void> _confirmClearAll() async {
    final manager = DownloadsManager.instance;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('Clear offline downloads?'),
        content: Text(
          'Delete ${manager.entries.length} '
          '${manager.entries.length == 1 ? 'download' : 'downloads'} '
          '(${formatBytes(manager.totalBytes)}) from this device?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogCtx, true),
            child: const Text('Clear all'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await manager.clearAll();
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)
      ?..clearSnackBars()
      ..showSnackBar(
        const SnackBar(content: Text('Offline downloads cleared')),
      );
  }

  Future<void> _retryFailed(List<DownloadEntry> failed) async {
    final manager = DownloadsManager.instance;
    var retried = 0;
    for (final entry in failed) {
      if (await manager.retry(entry.key)) retried++;
    }
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)
      ?..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text(
            retried > 0
                ? 'Retrying $retried ${retried == 1 ? 'download' : 'downloads'}'
                : 'Nothing to retry',
          ),
        ),
      );
  }

  void _playEntry(DownloadEntry entry, List<Track> downloaded) {
    final index = downloaded.indexWhere(
      (track) =>
          track.id == entry.track.id && track.source == entry.track.source,
    );
    playTrack(
      context,
      entry.track,
      queue: downloaded,
      index: index >= 0 ? index : 0,
      contextLabel: 'Offline downloads',
    );
  }

  Future<void> _removeEntry(DownloadEntry entry) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final removed = await DownloadsManager.instance.remove(entry.key);
    if (!removed) return;
    messenger
      ?..clearSnackBars()
      ..showSnackBar(
        SnackBar(content: Text('Removed "${entry.track.name}" from downloads')),
      );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Offline downloads')),
      body: ListenableBuilder(
        listenable: DownloadsManager.instance,
        builder: (context, _) {
          final manager = DownloadsManager.instance;
          final entries = manager.entries;
          if (entries.isEmpty) {
            return const EmptyState(
              icon: Icons.download_for_offline_outlined,
              title: 'No offline downloads',
              subtitle:
                  'Use the 3-dot menu on any song or album to download it for offline listening',
            );
          }

          final active = entries
              .where((e) =>
                  e.status == DownloadStatus.queued ||
                  e.status == DownloadStatus.downloading ||
                  e.status == DownloadStatus.paused)
              .toList(growable: false);
          final failed = entries
              .where((e) => e.status == DownloadStatus.failed)
              .toList(growable: false);
          final completed = entries
              .where((e) => e.status == DownloadStatus.completed)
              .toList(growable: false);
          final downloadedTracks = [
            for (final entry in completed) entry.track,
          ];

          return ListView(
            physics: const AlwaysScrollableScrollPhysics(
              parent: BouncingScrollPhysics(),
            ),
            padding: EdgeInsets.fromLTRB(
              16,
              8,
              16,
              MediaQuery.paddingOf(context).bottom + 32,
            ),
            children: [
              _SummaryCard(
                manager: manager,
                completed: completed,
                active: active,
                failed: failed,
                onPlayAll: completed.isEmpty
                    ? null
                    : () {
                        playTrack(
                          context,
                          downloadedTracks.first,
                          queue: downloadedTracks,
                          index: 0,
                          contextLabel: 'Offline downloads',
                        );
                      },
                onRetryFailed:
                    failed.isEmpty ? null : () => _retryFailed(failed),
                onClearAll: _confirmClearAll,
              ),
              if (active.isNotEmpty) ...[
                const SizedBox(height: 18),
                _SectionTitle(
                  icon: Icons.downloading_rounded,
                  title: 'In progress',
                  count: active.length,
                ),
                for (final entry in active)
                  _DownloadEntryCard(
                    entry: entry,
                    onPlay: null,
                    onRemove: () => _removeEntry(entry),
                    onPause: entry.status == DownloadStatus.paused
                        ? null
                        : () => manager.pause(entry.key),
                    onResume: entry.status == DownloadStatus.paused
                        ? () => manager.resume(entry.key)
                        : null,
                    onRetry: null,
                  ),
              ],
              if (failed.isNotEmpty) ...[
                const SizedBox(height: 18),
                _SectionTitle(
                  icon: Icons.error_outline_rounded,
                  title: 'Failed',
                  count: failed.length,
                ),
                for (final entry in failed)
                  _DownloadEntryCard(
                    entry: entry,
                    onPlay: null,
                    onRemove: () => _removeEntry(entry),
                    onPause: null,
                    onResume: null,
                    onRetry: () => manager.retry(entry.key),
                  ),
              ],
              if (completed.isNotEmpty) ...[
                const SizedBox(height: 18),
                _SectionTitle(
                  icon: Icons.download_done_rounded,
                  title: 'Available offline',
                  count: completed.length,
                ),
                for (final entry in completed)
                  _DownloadEntryCard(
                    entry: entry,
                    onPlay: () => _playEntry(entry, downloadedTracks),
                    onRemove: () => _removeEntry(entry),
                    onPause: null,
                    onResume: null,
                    onRetry: null,
                  ),
              ],
            ],
          );
        },
      ),
    );
  }
}

class _SummaryCard extends StatelessWidget {
  final DownloadsManager manager;
  final List<DownloadEntry> completed;
  final List<DownloadEntry> active;
  final List<DownloadEntry> failed;
  final VoidCallback? onPlayAll;
  final VoidCallback? onRetryFailed;
  final VoidCallback onClearAll;

  const _SummaryCard({
    required this.manager,
    required this.completed,
    required this.active,
    required this.failed,
    required this.onPlayAll,
    required this.onRetryFailed,
    required this.onClearAll,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final stats = <({String label, String value, Color? color})>[
      (
        label: 'Offline',
        value: '${completed.length}',
        color: scheme.primary,
      ),
      (
        label: 'Active',
        value: '${active.length}',
        color: null,
      ),
      (
        label: 'Failed',
        value: '${failed.length}',
        color: failed.isEmpty ? null : scheme.error,
      ),
      (
        label: 'Storage',
        value: formatBytes(manager.totalBytes),
        color: null,
      ),
    ];

    return Card.filled(
      color: scheme.surfaceContainerHigh,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: scheme.primaryContainer,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Icon(
                    Icons.download_for_offline_rounded,
                    color: scheme.onPrimaryContainer,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Offline library',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        manager.summaryLabel,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                for (var i = 0; i < stats.length; i++) ...[
                  if (i > 0) const SizedBox(width: 8),
                  Expanded(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 9,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerHighest.withValues(
                          alpha: 0.65,
                        ),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Column(
                        children: [
                          Text(
                            stats[i].value,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w800,
                              color: stats[i].color,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            stats[i].label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.tonalIcon(
                  onPressed: onPlayAll,
                  icon: const Icon(Icons.play_arrow_rounded, size: 20),
                  label: const Text('Play offline'),
                ),
                if (onRetryFailed != null)
                  FilledButton.tonalIcon(
                    onPressed: onRetryFailed,
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('Retry failed'),
                  ),
                TextButton.icon(
                  onPressed: onClearAll,
                  icon: const Icon(Icons.delete_sweep_outlined, size: 18),
                  label: const Text('Clear all'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  final IconData icon;
  final String title;
  final int count;

  const _SectionTitle({
    required this.icon,
    required this.title,
    required this.count,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
      child: Row(
        children: [
          Icon(icon, size: 18, color: scheme.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              title,
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          Text(
            '$count',
            style: theme.textTheme.labelMedium?.copyWith(
              color: scheme.onSurfaceVariant,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

class _DownloadEntryCard extends StatelessWidget {
  final DownloadEntry entry;
  final VoidCallback? onPlay;
  final VoidCallback onRemove;
  final VoidCallback? onPause;
  final VoidCallback? onResume;
  final VoidCallback? onRetry;

  const _DownloadEntryCard({
    required this.entry,
    required this.onPlay,
    required this.onRemove,
    required this.onPause,
    required this.onResume,
    required this.onRetry,
  });

  String _subtitle() {
    final track = entry.track;
    final artists = track.artists.isEmpty ? 'Unknown artist' : track.artists;
    switch (entry.status) {
      case DownloadStatus.queued:
        return 'Queued • $artists';
      case DownloadStatus.downloading:
        final total = entry.totalBytes;
        final detail = total != null && total > 0
            ? '${formatBytes(entry.bytes)} / ${formatBytes(total)}'
            : (entry.bytes > 0 ? formatBytes(entry.bytes) : '');
        return detail.isEmpty
            ? 'Downloading… ${entry.percent}%'
            : 'Downloading… ${entry.percent}% • $detail';
      case DownloadStatus.paused:
        return 'Paused${entry.percent > 0 ? ' • ${entry.percent}%' : ''} • $artists';
      case DownloadStatus.failed:
        return entry.error.isEmpty
            ? 'Download failed • $artists'
            : 'Download failed • ${entry.error}';
      case DownloadStatus.completed:
        final meta = <String>[
          entry.isHls
              ? 'HLS'
              : (entry.format.isNotEmpty
                  ? entry.format.toUpperCase()
                  : 'Audio'),
          if (entry.quality.isNotEmpty) entry.quality,
          if (entry.bytes > 0) formatBytes(entry.bytes),
        ];
        return '$artists • ${meta.join(' • ')}';
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final track = entry.track;
    final failed = entry.status == DownloadStatus.failed;
    final showProgress = entry.status == DownloadStatus.downloading ||
        (entry.status == DownloadStatus.paused && entry.progress > 0);

    return Card.filled(
      color: scheme.surfaceContainerLow,
      margin: const EdgeInsets.only(bottom: 8),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onPlay,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
          child: Row(
            children: [
              CoverArt(
                url: track.images,
                size: 54,
                radius: 12,
                fallback: Icons.music_note_rounded,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      track.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _subtitle(),
                      maxLines: failed ? 2 : 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: failed ? scheme.error : scheme.onSurfaceVariant,
                      ),
                    ),
                    if (showProgress) ...[
                      const SizedBox(height: 7),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(999),
                        child: LinearProgressIndicator(
                          value: entry.progress > 0 ? entry.progress : null,
                          minHeight: 5,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (onPlay != null)
                IconButton(
                  tooltip: 'Play offline',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    Icons.play_arrow_rounded,
                    color: scheme.primary,
                  ),
                  onPressed: onPlay,
                ),
              if (onPause != null)
                IconButton(
                  tooltip: 'Pause download',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.pause_rounded),
                  onPressed: onPause,
                ),
              if (onResume != null)
                IconButton(
                  tooltip: 'Resume download',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    Icons.play_arrow_rounded,
                    color: scheme.primary,
                  ),
                  onPressed: onResume,
                ),
              if (onRetry != null)
                IconButton(
                  tooltip: 'Retry download',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.refresh_rounded),
                  onPressed: onRetry,
                ),
              IconButton(
                tooltip: onPlay != null ? 'Remove download' : 'Cancel download',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.delete_outline_rounded),
                onPressed: onRemove,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
