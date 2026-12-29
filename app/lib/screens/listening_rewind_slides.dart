part of 'listening_rewind_screen.dart';

class _RewindSlide extends StatelessWidget {
  final _Slide slide;
  final ListeningRewind rewind;
  final ListeningRewindPeriod period;

  const _RewindSlide({
    required this.slide,
    required this.rewind,
    required this.period,
  });

  @override
  Widget build(BuildContext context) => SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(28, 64, 28, 88),
              child: LayoutBuilder(
                builder: (context, constraints) => SingleChildScrollView(
                  primary: false,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minHeight: constraints.maxHeight),
                    child: DefaultTextStyle.merge(
                      style: const TextStyle(color: Colors.white),
                      child: IconTheme.merge(
                        data: const IconThemeData(color: Colors.white),
                        child: _content(context),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

  Widget _content(BuildContext context) {
    final minutes = rewind.minutes;
    final tracks = rewind.summary.tracks;
    final artwork = rewind.summary.artistArtwork;
    final yearDetails = rewind.year;
    final yearLabel = '${rewind.range.start.year}';

    switch (slide) {
      case _Slide.intro:
        if (yearDetails != null) {
          return _Column(
            center: true,
            children: [
              const _Eyebrow('YEAR IN REVIEW'),
              _Headline('Your $yearLabel Rewind', size: _Size.huge),
              const _Body('A look back at the songs that stayed with you.'),
            ],
          );
        }
        return _Column(
          center: true,
          children: [
            _Eyebrow(listeningRewindPeriodLabel(period)),
            const _Headline('Your Rewind', size: _Size.huge),
            _Body(
              '${_shortDate(rewind.range.start)} – ${_shortDate(rewind.range.lastDay)}',
            ),
          ],
        );

      case _Slide.yearNumbers:
        return _Column(
          children: [
            const _Headline('Your year in numbers'),
            _StatGrid(
              stats: [
                (tracks.length, 'Songs'),
                (rewind.topArtists.length, 'Artists'),
                (rewind.topAlbums.length, 'Albums'),
                (rewind.activeDays, 'Days listened'),
              ],
            ),
            if (rewind.activeDayShare >= 1)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: _Pill('Active ${rewind.activeDayShare}% of the year'),
              ),
          ],
        );

      case _Slide.months:
        final biggest = rewind.biggestMonth!;
        return _Column(
          children: [
            const _Headline('Your year by month'),
            _MonthChart(
              milliseconds: rewind.monthlyMilliseconds,
              highlight: biggest,
            ),
            _Body('${_monthFull(biggest)} was your biggest month.'),
          ],
        );

      case _Slide.monthlyArtists:
        final months = yearDetails!.monthlyTopArtists.keys.toList()..sort();
        return _Column(
          children: [
            const _Headline('Top artist each month'),
            _MonthArtists(
              months: [
                for (final month in months)
                  (_monthShort(month), yearDetails.monthlyTopArtists[month]!),
              ],
              artwork: artwork,
            ),
          ],
        );

      case _Slide.loyal:
        final name = yearDetails!.loyalArtist!;
        return _Column(
          center: true,
          children: [
            const _Eyebrow('Most loyal artist'),
            _Artwork(uri: artwork[name], size: 200, artist: true),
            _Headline(name, size: _Size.large),
            _Pill('Heard on ${yearDetails.loyalArtistDays} different days'),
          ],
        );

      case _Slide.firstSong:
        final first = yearDetails!.firstPlay!;
        return _Column(
          center: true,
          children: [
            const _Eyebrow('Where it began'),
            _Artwork(uri: first.track.artwork, size: 220),
            _Headline(first.track.title, size: _Size.large),
            _Body(first.track.artist),
            _Pill('First played ${_shortDate(first.day)}'),
          ],
        );

      case _Slide.minutes:
        final change = rewind.changePercent;
        final plays = rewind.summary.plays;
        return _Column(
          center: true,
          children: [
            const _Eyebrow('Time listened'),
            _CountUp(value: minutes),
            _Headline(_minutesUnit(minutes)),
            if (minutes >= 60)
              _Body('About ${(minutes / 60).round()} hours of music'),
            if (change != null)
              _Pill(
                change.abs() < 5
                    ? 'About the same as before'
                    : change > 0
                        ? '$change% more than before'
                        : '${change.abs()}% less than before',
              ),
            _Body(
              '${_fmtNumber(plays)} ${plays == 1 ? 'play' : 'plays'} · '
              '${_fmtNumber(tracks.length)} ${tracks.length == 1 ? 'song' : 'songs'} · '
              '${rewind.activeDays} ${rewind.activeDays == 1 ? 'day' : 'days'}',
            ),
          ],
        );

      case _Slide.topArtist:
        final top = rewind.topArtists.first;
        return _Column(
          center: true,
          children: [
            const _Eyebrow('Your #1 artist'),
            _Artwork(uri: artwork[top.key], size: 220, artist: true),
            _Headline(top.key, size: _Size.large),
            _Body(
              '${_minutesLabel(top.value)} · ${rewind.topArtistShare}% of your listening',
            ),
          ],
        );

      case _Slide.artists:
        return _Column(
          children: [
            const _Headline('Your top artists'),
            for (var i = 0; i < math.min(5, rewind.topArtists.length); i++)
              _RankedRow(
                rank: i + 1,
                artwork: _Artwork(
                  uri: artwork[rewind.topArtists[i].key],
                  size: 56,
                  artist: true,
                ),
                title: rewind.topArtists[i].key,
                subtitle: _minutesLabel(rewind.topArtists[i].value),
              ),
          ],
        );

      case _Slide.topTrack:
        final top = tracks.first;
        return _Column(
          center: true,
          children: [
            const _Eyebrow('Your #1 song'),
            _Artwork(uri: top.track.artwork, size: 240),
            _Headline(top.track.title, size: _Size.large),
            _Body(top.track.artist),
            _Pill(
              '${_fmtNumber(top.plays)} ${top.plays == 1 ? 'play' : 'plays'} · '
              '${_minutesLabel(top.milliseconds)}',
            ),
          ],
        );

      case _Slide.tracks:
        return _Column(
          children: [
            const _Headline('Your top songs'),
            for (var i = 0; i < math.min(5, tracks.length); i++)
              _RankedRow(
                rank: i + 1,
                artwork: _Artwork(uri: tracks[i].track.artwork, size: 56),
                title: tracks[i].track.title,
                subtitle: tracks[i].track.artist,
              ),
          ],
        );

      case _Slide.album:
        final album = rewind.topAlbums.first;
        return _Column(
          center: true,
          children: [
            const _Eyebrow('Your #1 album'),
            _Artwork(uri: album.artwork, size: 240),
            _Headline(album.album, size: _Size.large),
            _Body('${album.artist} · ${_minutesLabel(album.milliseconds)}'),
          ],
        );

      case _Slide.discoveries:
        final count = rewind.newArtists.length;
        return _Column(
          center: true,
          children: [
            const _Eyebrow('New discoveries'),
            _CountUp(value: count),
            _Body(
              count == 1
                  ? '1 new artist entered your rotation'
                  : '$count new artists entered your rotation',
            ),
            for (final name in rewind.newArtists.take(3))
              _RankedRow(
                artwork: _Artwork(uri: artwork[name], size: 48, artist: true),
                title: name,
                subtitle: _minutesLabel(rewind.summary.artists[name] ?? 0),
              ),
          ],
        );

      case _Slide.rhythm:
        final weekday = rewind.favoriteWeekday;
        return _Column(
          children: [
            const _Headline('Your listening rhythm'),
            _Fact(
              label: 'Peak day',
              value: _shortDate(rewind.peakDay!),
              detail: _minutesLabel(rewind.peakDayMilliseconds),
            ),
            if (weekday != null)
              _Fact(
                label: 'Favorite day',
                value: _weekdayFull(weekday),
              ),
            _Fact(
              label: 'Longest streak',
              value:
                  '${rewind.longestStreak} ${rewind.longestStreak == 1 ? 'day' : 'days'}',
            ),
          ],
        );

      case _Slide.replay:
        final replay = rewind.replay!;
        return _Column(
          center: true,
          children: [
            const _Eyebrow('On repeat'),
            _Artwork(uri: replay.track.artwork, size: 220),
            _Headline(replay.track.title, size: _Size.large),
            _Body(replay.track.artist),
            _Pill(
              'Played ${replay.plays} times on ${_shortDate(replay.day)}',
            ),
          ],
        );

      case _Slide.outro:
        final biggestMonth = rewind.biggestMonth;
        return _Column(
          children: [
            _Headline(
              yearDetails != null
                  ? 'That was your $yearLabel'
                  : 'That was your Rewind',
              size: _Size.large,
            ),
            _Body(
              yearDetails != null
                  ? 'Here is to another year of great music.'
                  : 'Share your highlights or keep listening.',
            ),
            _Fact(
              label: 'Time listened',
              value: '${_fmtNumber(minutes)} ${_minutesUnit(minutes)}',
            ),
            if (rewind.topArtists.isNotEmpty)
              _Fact(
                label: 'Top artist',
                value: rewind.topArtists.first.key,
              ),
            if (tracks.isNotEmpty)
              _Fact(
                label: 'Top song',
                value: tracks.first.track.title,
              ),
            if (yearDetails != null && biggestMonth != null)
              _Fact(
                label: 'Biggest month',
                value: _monthFull(biggestMonth),
              ),
            if (rewind.longestStreak > 1)
              _Fact(
                label: 'Longest streak',
                value: '${rewind.longestStreak} days',
              ),
          ],
        );
    }
  }
}
