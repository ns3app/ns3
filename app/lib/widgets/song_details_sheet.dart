import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models.dart';
import '../services/artwork_cache.dart';
import '../services/downloads_manager.dart';
import '../services/library_store.dart';
import '../services/local_library_service.dart';
import '../services/lyrics_service.dart';
import '../services/metadata_service.dart';
import '../services/player_controller.dart';
import '../services/provider_guard.dart';
import '../services/song_cache.dart';
import '../screens/library_tools_screens.dart';
import 'cover_art.dart';
import 'download_actions.dart';
import 'frosted_popup.dart';

/// Opens a rich metadata & diagnostics sheet for [track].
Future<void> showSongDetailsSheet(BuildContext context, Track track) {
  return showFrostedPopup<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => _SongDetailsSheet(track: track),
  );
}

class _SongDetailsSheet extends StatefulWidget {
  final Track track;
  const _SongDetailsSheet({required this.track});

  @override
  State<_SongDetailsSheet> createState() => _SongDetailsSheetState();
}

class _SongDetailsSheetState extends State<_SongDetailsSheet> {
  TrackCacheInfo _cacheInfo = const TrackCacheInfo();
  late Track _track;
  bool _enriching = false;

  @override
  void initState() {
    super.initState();
    _track = widget.track;
    final cached = MetadataService.instance.cachedTrackFor(_track);
    if (cached != null) {
      _track = _track.mergeMissing(cached);
    }
    _loadCacheInfo();
    SongCacheManager.instance.progress.addListener(_onProgress);
    DownloadsManager.instance.addListener(_onDownloadsChanged);
  }

  Future<void> _enrichMetadata() async {
    if (_enriching) return;
    setState(() => _enriching = true);
    try {
      final enriched = await MetadataService.instance.enrich(
        _track,
        forceRefresh: true,
      );
      if (!mounted) return;
      final merged = _track.mergeMissing(enriched);
      setState(() => _track = merged);
      await LibraryStore.instance.updateTrack(merged);
      LyricsService.instance.invalidateMiss(merged);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Metadata refreshed')),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Metadata refresh failed: $error')),
      );
    } finally {
      if (mounted) setState(() => _enriching = false);
    }
  }

  @override
  void dispose() {
    SongCacheManager.instance.progress.removeListener(_onProgress);
    DownloadsManager.instance.removeListener(_onDownloadsChanged);
    super.dispose();
  }

  void _onDownloadsChanged() {
    if (mounted) setState(() {});
  }

  void _onProgress() {
    _loadCacheInfo();
  }

  int _cacheInfoSeq = 0;

  Future<void> _loadCacheInfo() async {
    final seq = ++_cacheInfoSeq;
    final info = await SongCacheManager.instance.trackInfo(
      _track.id,
      source: _track.source,
    );
    if (!mounted || seq != _cacheInfoSeq) return;
    setState(() => _cacheInfo = info);
  }

  String _trackDiscLabel(Track track, {required bool disc}) {
    if (disc) {
      if (track.discNumber <= 0) return '';
      return track.totalDiscs > 0
          ? '${track.discNumber} / ${track.totalDiscs}'
          : '${track.discNumber}';
    }
    if (track.trackNumber <= 0) return '';
    return track.totalTracks > 0
        ? '${track.trackNumber} / ${track.totalTracks}'
        : '${track.trackNumber}';
  }

  String _metadataSourceLabel(String key) {
    switch (key) {
      case 'artists':
        return 'Artist';
      case 'album_name':
        return 'Album';
      case 'album_artist':
        return 'Album artist';
      case 'track_number':
        return 'Track number';
      case 'disc_number':
        return 'Disc number';
      case 'total_tracks':
        return 'Total tracks';
      case 'total_discs':
        return 'Total discs';
      case 'release_date':
        return 'Release date';
      case 'apple_music_id':
        return 'Apple Music ID';
      case 'hi_res_cover':
        return 'Hi-res cover';
      case 'preview_url':
        return 'Preview URL';
      default:
        final text = key.replaceAll('_', ' ').trim();
        return text.isEmpty ? key : text[0].toUpperCase() + text.substring(1);
    }
  }

  String _tagStatus(DownloadEntry entry, Track track) {
    if (entry.tagged) {
      final parts = <String>[];
      if (entry.embeddedCover) parts.add('cover');
      if (entry.embeddedLyrics) parts.add('lyrics');
      return parts.isEmpty
          ? 'Embedded metadata written'
          : 'Embedded (${parts.join(', ')})';
    }
    if (entry.isHls) {
      return 'Not supported for HLS (metadata + sidecar preserved)';
    }
    if (entry.tagError.isNotEmpty) return 'Could not embed tags';
    return 'Not written';
  }

  String _provenanceSummary(Track track) {
    if (track.metadataSources.isEmpty) return 'None (basic provider data)';
    final entries = track.metadataSources.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    return entries
        .map((entry) => '${_metadataSourceLabel(entry.key)}: ${entry.value}')
        .join(', ');
  }

  String _formatDateTime(int ms) {
    if (ms <= 0) return 'Never';
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    String two(int n) => n.toString().padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
  }

  String _expiryLabel(int expiresAtMs) {
    if (expiresAtMs <= 0) return 'Unknown';
    final rem = DateTime.fromMillisecondsSinceEpoch(
      expiresAtMs,
    ).difference(DateTime.now());
    if (rem.isNegative) return 'Expired';
    if (rem.inHours >= 1) {
      return 'In ${rem.inHours}h ${rem.inMinutes % 60}m';
    }
    return 'In ${rem.inMinutes}m';
  }

  @override
  Widget build(BuildContext context) {
    final track = _track;
    final player = PlayerController.instance;
    final store = LibraryStore.instance;
    final isCurrent = player.current?.id == track.id &&
        player.current?.source == track.source;
    final streamInfo = (isCurrent ? player.lastStreamInfo : null) ??
        player.cachedStreamInfoFor(track.id, source: track.source);
    final stat = store.statOf(track.id);
    final playlists = store.playlistsContaining(track.id);
    final liked = store.isLiked(track.id);
    final onlineOnly = isOnlineOnlySource(track.source);
    final downloadEntry = track.id.startsWith('local:') || onlineOnly
        ? null
        : DownloadsManager.instance.entryForTrack(track);
    final offlineStatus = track.id.startsWith('local:')
        ? 'Device file (always offline)'
        : onlineOnly
            ? 'Online streaming only — no offline download'
            : downloadStatusLabel(downloadEntry, source: track.source);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    final String cacheStatus;
    if (onlineOnly) {
      cacheStatus = 'Not cached (online streaming only)';
    } else if (_cacheInfo.cached) {
      cacheStatus = 'Fully cached (${formatBytes(_cacheInfo.bytes)}'
          '${_cacheInfo.isHls ? ', ${_cacheInfo.segments} segs' : ''})';
    } else if (_cacheInfo.caching) {
      cacheStatus = 'Caching… ${(_cacheInfo.progress * 100).round()}%';
    } else {
      cacheStatus = 'Streaming (not cached yet)';
    }

    final trackNumber = _trackDiscLabel(track, disc: false);
    final discNumber = _trackDiscLabel(track, disc: true);
    final metadataSummary = [
      'Title: ${track.name}',
      if (track.artists.isNotEmpty) 'Artist: ${track.artists}',
      if (track.albumName.isNotEmpty) 'Album: ${track.albumName}',
      if (track.albumArtist.isNotEmpty) 'Album artist: ${track.albumArtist}',
      if (trackNumber.isNotEmpty) 'Track: $trackNumber',
      if (discNumber.isNotEmpty) 'Disc: $discNumber',
      if (track.releaseDate.isNotEmpty) 'Release date: ${track.releaseDate}',
      if (track.genre.isNotEmpty) 'Genre: ${track.genre}',
      if (track.label.isNotEmpty) 'Label: ${track.label}',
      if (track.composer.isNotEmpty) 'Composer: ${track.composer}',
      if (track.copyright.isNotEmpty) 'Copyright: ${track.copyright}',
      if (track.isrc.isNotEmpty) 'ISRC: ${track.isrc}',
      if (track.upc.isNotEmpty) 'UPC: ${track.upc}',
      if (track.appleMusicId.isNotEmpty)
        'Apple Music ID: ${track.appleMusicId}',
      if (track.explicit) 'Explicit: Yes',
      'Track ID: ${track.id}',
      if (track.durationMs > 0) 'Duration: ${track.durationLabel}',
      if (streamInfo != null) ...[
        'Format: ${streamInfo.mimeType.isNotEmpty ? streamInfo.mimeType : streamInfo.format.toUpperCase()}',
        if (streamInfo.bitrateKbps > 0)
          'Bitrate: ${streamInfo.bitrateKbps} kbps',
        if (streamInfo.itag > 0) 'Itag: ${streamInfo.itag}',
        if (streamInfo.client.isNotEmpty) 'Client: ${streamInfo.client}',
        if (streamInfo.host.isNotEmpty) 'Host: ${streamInfo.host}',
        if (streamInfo.viewCount.isNotEmpty)
          'Views: ${formatCount(streamInfo.viewCount)}',
      ],
      'Metadata sources: ${_provenanceSummary(track)}',
      'Cache: $cacheStatus',
      'Offline: $offlineStatus',
      if (downloadEntry != null) ...[
        'Embedded tags: ${_tagStatus(downloadEntry, track)}',
        if (downloadEntry.coverFile.isNotEmpty)
          'Cover file: ${downloadEntry.coverFile}',
        if (downloadEntry.lyricsFile.isNotEmpty)
          'Lyrics sidecar: ${downloadEntry.lyricsFile}',
      ],
      'Plays: ${stat.playCount}',
    ].join('\n');

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.72,
      minChildSize: 0.45,
      maxChildSize: 0.92,
      builder: (context, scrollController) => ListView(
        controller: scrollController,
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 28),
        children: [
          Row(
            children: [
              CoverArt(
                url: track.images,
                size: 68,
                radius: 16,
                elevated: true,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      track.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      track.artists.isEmpty ? 'Unknown artist' : track.artists,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          if (_cacheInfo.caching) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(
                value: _cacheInfo.progress.clamp(0.02, 1.0),
                minHeight: 6,
              ),
            ),
            const SizedBox(height: 14),
          ],
          _SectionCard(
            title: 'Song metadata',
            rows: [
              _DetailRow('Title', track.name),
              _DetailRow(
                'Artist',
                track.artists.isEmpty ? 'Unknown' : track.artists,
              ),
              if (track.albumName.isNotEmpty)
                _DetailRow('Album', track.albumName),
              if (track.albumArtist.isNotEmpty)
                _DetailRow('Album artist', track.albumArtist),
              if (trackNumber.isNotEmpty) _DetailRow('Track', trackNumber),
              if (discNumber.isNotEmpty) _DetailRow('Disc', discNumber),
              if (track.releaseDate.isNotEmpty)
                _DetailRow('Release date', track.releaseDate),
              if (track.genre.isNotEmpty) _DetailRow('Genre', track.genre),
              if (track.label.isNotEmpty) _DetailRow('Label', track.label),
              if (track.composer.isNotEmpty)
                _DetailRow('Composer', track.composer),
              if (track.copyright.isNotEmpty)
                _DetailRow('Copyright', track.copyright),
              if (track.isrc.isNotEmpty) _DetailRow('ISRC', track.isrc),
              if (track.upc.isNotEmpty) _DetailRow('UPC', track.upc),
              if (track.appleMusicId.isNotEmpty)
                _DetailRow('Apple Music ID', track.appleMusicId),
              if (track.explicit) const _DetailRow('Explicit', 'Yes'),
              _DetailRow(
                'Duration',
                track.durationMs > 0
                    ? '${track.durationLabel} (${track.durationMs} ms)'
                    : 'Unknown',
              ),
              _DetailRow(
                'Track ID',
                track.id,
                onCopy: () => _copy(context, track.id, 'Track ID copied'),
              ),
              if (streamInfo != null && streamInfo.viewCount.isNotEmpty)
                _DetailRow(
                  'Plays (YouTube)',
                  '${formatCount(streamInfo.viewCount)} (${streamInfo.viewCount})',
                ),
              if (streamInfo != null && streamInfo.channelId.isNotEmpty)
                _DetailRow(
                  'Channel ID',
                  streamInfo.channelId,
                  onCopy: () => _copy(
                    context,
                    streamInfo.channelId,
                    'Channel ID copied',
                  ),
                ),
              if (track.images.isNotEmpty)
                _DetailRow(
                  'Artwork URL',
                  originalArtworkUrl(track.images),
                  maxLines: 2,
                  onCopy: () => _copy(
                    context,
                    originalArtworkUrl(track.images),
                    'Artwork URL copied',
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
          _SectionCard(
            title: 'Metadata enrichment',
            rows: [
              _DetailRow(
                'Status',
                track.metadataSources.isNotEmpty
                    ? 'Enriched from ${track.metadataSources.values.toSet().join(', ')}'
                    : (track.hasRichMetadata
                        ? 'Rich metadata present'
                        : 'Basic metadata only'),
              ),
              if (track.metadataSources.isNotEmpty)
                for (final entry
                    in (track.metadataSources.entries.toList()
                      ..sort((a, b) => a.key.compareTo(b.key))))
                  _DetailRow(
                    'Source · ${_metadataSourceLabel(entry.key)}',
                    entry.value,
                  ),
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: OutlinedButton.icon(
                  onPressed: _enriching ? null : _enrichMetadata,
                  icon: _enriching
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.auto_awesome_rounded, size: 18),
                  label: Text(
                    _enriching ? 'Enriching…' : 'Refresh metadata',
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _SectionCard(
            title: 'Audio & streaming',
            rows: [
              _DetailRow(
                'Playback source',
                isCurrent
                    ? (player.playingOffline
                        ? 'Offline download'
                        : (player.playingFromCache
                            ? 'Local device cache'
                            : (onlineOnly && player.usingNativeDrm
                                ? 'Online DRM stream'
                                : 'Remote HTTPS stream')))
                    : onlineOnly
                        ? 'Online streaming only'
                        : (downloadEntry?.isCompleted == true
                            ? 'Downloaded offline'
                            : (_cacheInfo.cached
                                ? 'Cached on device'
                                : 'Not loaded')),
              ),
              _DetailRow('Cache status', cacheStatus),
              if (streamInfo != null) ...[
                _DetailRow(
                  'Format',
                  streamInfo.mimeType.isNotEmpty
                      ? streamInfo.mimeType
                      : streamInfo.format.toUpperCase(),
                ),
                _DetailRow(
                  'Requested quality',
                  streamInfo.quality.isEmpty
                      ? store.audioQuality
                      : streamInfo.quality,
                ),
                _DetailRow(
                  'Bitrate',
                  streamInfo.bitrateKbps > 0
                      ? '~${streamInfo.bitrateKbps} kbps'
                      : 'Adaptive / variable',
                ),
                if (streamInfo.itag > 0)
                  _DetailRow('Itag', '${streamInfo.itag}'),
                if (streamInfo.client.isNotEmpty)
                  _DetailRow('Source client', streamInfo.client),
                if (streamInfo.host.isNotEmpty)
                  _DetailRow('CDN host', streamInfo.host),
                if (streamInfo.expiresAtMs > 0)
                  _DetailRow(
                      'URL expires', _expiryLabel(streamInfo.expiresAtMs)),
              ] else
                _DetailRow(
                    'Stream details', 'Play track to inspect stream info'),
            ],
          ),
          const SizedBox(height: 12),
          _SectionCard(
            title: onlineOnly ? 'Online streaming' : 'Offline download',
            rows: [
              if (onlineOnly) ...[
                _DetailRow('Mode', 'Online streaming only'),
                _DetailRow(
                  'Offline downloads',
                  'Not available for Apple Music tracks',
                ),
                _DetailRow(
                  'Disk cache',
                  'Disabled — audio is streamed on demand only',
                ),
              ] else
                _DetailRow('Status', offlineStatus),
              if (downloadEntry != null) ...[
                _DetailRow(
                  'Quality',
                  downloadEntry.quality.isEmpty
                      ? store.audioQuality
                      : downloadEntry.quality,
                ),
                if (downloadEntry.format.isNotEmpty || downloadEntry.isHls)
                  _DetailRow(
                    'Container',
                    downloadEntry.isHls
                        ? 'HLS (localised playlist)'
                        : (downloadEntry.format.isNotEmpty
                            ? downloadEntry.format.toUpperCase()
                            : 'Audio'),
                  ),
                if (downloadEntry.bytes > 0)
                  _DetailRow(
                    'Size',
                    formatBytes(downloadEntry.bytes),
                  ),
                _DetailRow(
                  'Embedded tags',
                  _tagStatus(downloadEntry, track),
                ),
                if (downloadEntry.coverFile.isNotEmpty)
                  _DetailRow('Cover file', downloadEntry.coverFile),
                if (downloadEntry.lyricsFile.isNotEmpty)
                  _DetailRow('Lyrics sidecar', downloadEntry.lyricsFile),
                if (downloadEntry.tagError.isNotEmpty)
                  _DetailRow(
                    'Tag notes',
                    downloadEntry.tagError,
                    maxLines: 4,
                  ),
                if (downloadEntry.status == DownloadStatus.downloading ||
                    (downloadEntry.status == DownloadStatus.paused &&
                        downloadEntry.progress > 0))
                  Padding(
                    padding: const EdgeInsets.only(top: 4, bottom: 8),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(999),
                      child: LinearProgressIndicator(
                        value: downloadEntry.progress > 0
                            ? downloadEntry.progress
                            : null,
                        minHeight: 6,
                      ),
                    ),
                  ),
              ],
            ],
          ),
          const SizedBox(height: 12),
          _SectionCard(
            title: 'Your library stats',
            rows: [
              _DetailRow('Times played', '${stat.playCount}'),
              _DetailRow('Last played', _formatDateTime(stat.lastPlayedMs)),
              _DetailRow('Liked', liked ? 'Yes' : 'No'),
              _DetailRow(
                'Playlists',
                playlists.isEmpty ? 'None' : playlists.join(', '),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              FilledButton.tonalIcon(
                onPressed: () =>
                    _copy(context, metadataSummary, 'All details copied'),
                icon: const Icon(Icons.copy_rounded, size: 18),
                label: const Text('Copy details'),
              ),
              FilledButton.tonalIcon(
                onPressed: _enriching ? null : _enrichMetadata,
                icon: const Icon(Icons.auto_awesome_rounded, size: 18),
                label: Text(_enriching ? 'Enriching…' : 'Enrich metadata'),
              ),
              if (!track.id.startsWith('local:') && !onlineOnly)
                FilledButton.tonalIcon(
                  onPressed: () => handleTrackDownloadAction(context, track),
                  icon: Icon(downloadActionIcon(downloadEntry), size: 18),
                  label: Text(downloadActionLabel(downloadEntry)),
                ),
              if (track.id.startsWith('local:'))
                FilledButton.tonalIcon(
                  onPressed: () async {
                    final service = LocalLibraryService.instance;
                    await service.init();
                    LocalAudioFile? file;
                    for (final entry in service.files) {
                      if (entry.track.id == track.id) {
                        file = entry;
                        break;
                      }
                    }
                    file ??= LocalAudioFile(
                      track: track,
                      filePath: track.filePath,
                    );
                    if (!context.mounted) return;
                    final updated = await showLocalRetagScreen(context, file);
                    if (updated != null && mounted) {
                      setState(() => _track = updated.track);
                    }
                  },
                  icon: const Icon(Icons.edit_note_rounded, size: 18),
                  label: const Text('Edit tags'),
                ),
              if (isCurrent)
                FilledButton.tonalIcon(
                  onPressed: () async {
                    Navigator.of(context).pop();
                    await player.refreshCurrentStream();
                  },
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('Refresh stream'),
                ),
              if (_cacheInfo.cached)
                FilledButton.tonalIcon(
                  onPressed: () async {
                    await SongCacheManager.instance.remove(
                      track.id,
                      source: track.source,
                    );
                    await _loadCacheInfo();
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Track cache removed')),
                    );
                  },
                  icon: const Icon(Icons.delete_outline_rounded, size: 18),
                  label: const Text('Clear cache'),
                ),
            ],
          ),
        ],
      ),
    );
  }

  void _copy(BuildContext context, String value, String toast) {
    Clipboard.setData(ClipboardData(text: value));
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(toast)));
  }
}

class _SectionCard extends StatelessWidget {
  final String title;
  final List<Widget> rows;
  const _SectionCard({required this.title, required this.rows});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card.filled(
      color: scheme.surfaceContainerHigh,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: theme.textTheme.labelLarge?.copyWith(
                color: scheme.primary,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 8),
            ...rows,
          ],
        ),
      ),
    );
  }
}

class _DetailRow extends StatelessWidget {
  final String label;
  final String value;
  final int maxLines;
  final VoidCallback? onCopy;

  const _DetailRow(
    this.label,
    this.value, {
    this.maxLines = 3,
    this.onCopy,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return InkWell(
      onTap: onCopy,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 112,
              child: Text(
                label,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Expanded(
              child: Text(
                value,
                maxLines: maxLines,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurface,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            if (onCopy != null)
              Padding(
                padding: const EdgeInsets.only(left: 6),
                child: Icon(
                  Icons.copy_rounded,
                  size: 14,
                  color: scheme.onSurfaceVariant,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
