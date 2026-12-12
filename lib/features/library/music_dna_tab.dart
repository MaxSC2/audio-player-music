import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../providers/player_provider.dart';
import '../../ui/theme.dart';
import '../../core/debug_log.dart';

/// Активность по дням недели (Пн..Вс): 7 мини-баров в одну строку.
class _WeekBars extends StatelessWidget {
  final List<int> days;

  const _WeekBars({required this.days});

  static const _labels = ['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Вс'];

  @override
  Widget build(BuildContext context) {
    final max = days.fold<int>(1, (a, b) => a > b ? a : b);
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceAround,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: List.generate(7, (i) {
        final frac = days[i] / max;
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '${days[i]}',
              style: TextStyle(
                color: AppTheme.textPrimary,
                fontSize: 11,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 4),
            Container(
              width: 26,
              height: 56,
              alignment: Alignment.bottomCenter,
              decoration: BoxDecoration(
                color: AppTheme.surfaceLight,
                borderRadius: BorderRadius.circular(7),
              ),
              child: FractionallySizedBox(
                heightFactor: frac.clamp(0.04, 1.0),
                child: Container(
                  decoration: BoxDecoration(
                    gradient: AppTheme.primaryGradient,
                    borderRadius: BorderRadius.circular(7),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              _labels[i],
              style: TextStyle(color: AppTheme.textMuted, fontSize: 10),
            ),
          ],
        );
      }),
    );
  }
}

/// Активность по 24 часам суток (00..23): 24 столбца с подсветкой пикового часа.
class _HourBars extends StatelessWidget {
  final List<int> hours;

  const _HourBars({required this.hours});

  @override
  Widget build(BuildContext context) {
    final safe = hours.length == 24 ? hours : List<int>.filled(24, 0);
    var maxVal = 0;
    var peakHour = -1;
    for (var i = 0; i < 24; i++) {
      if (safe[i] > maxVal) {
        maxVal = safe[i];
        peakHour = i;
      }
    }
    final denom = maxVal > 0 ? maxVal : 1;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          height: 54,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: List.generate(24, (h) {
              final count = safe[h];
              final isPeak = h == peakHour && maxVal > 0;
              final frac = count / denom;
              return Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 1),
                  child: Tooltip(
                    message:
                        '${h.toString().padLeft(2, '0')}:00 — $count прослуш.',
                    child: Container(
                      height: 50,
                      alignment: Alignment.bottomCenter,
                      decoration: BoxDecoration(
                        color: AppTheme.surfaceLight,
                        borderRadius: BorderRadius.circular(3),
                      ),
                      child: FractionallySizedBox(
                        heightFactor: frac.clamp(0.05, 1.0),
                        child: Container(
                          decoration: BoxDecoration(
                            color: isPeak
                                ? AppTheme.accentPink
                                : (count > 0
                                    ? AppTheme.accentCyan
                                    : AppTheme.cardBorder),
                            borderRadius: BorderRadius.circular(3),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
            }),
          ),
        ),
        const SizedBox(height: 4),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            for (final label in const ['00', '06', '12', '18', '23'])
              Text(
                label,
                style: TextStyle(color: AppTheme.textMuted, fontSize: 10),
              ),
          ],
        ),
        if (peakHour >= 0 && maxVal > 0) ...[
          const SizedBox(height: 6),
          Text(
            'Пик активности: '
            '${peakHour.toString().padLeft(2, '0')}:00–'
            '${peakHour.toString().padLeft(2, '0')}:59 ($maxVal)',
            style: TextStyle(
              color: AppTheme.accentCyan,
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ],
    );
  }
}

/// Полоса жанра: название + доля от топа + число прослушиваний.
/// Tap — запустить все треки жанра.
class _GenreBar extends StatelessWidget {
  final String genre;
  final int plays;
  final int max;
  final VoidCallback onTap;

  const _GenreBar({
    required this.genre,
    required this.plays,
    required this.max,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final frac = (plays / (max <= 0 ? 1 : max)).clamp(0.04, 1.0);
    return GestureDetector(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          children: [
            SizedBox(
              width: 110,
              child: Text(
                genre,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Container(
                height: 10,
                decoration: BoxDecoration(
                  color: AppTheme.surfaceLight,
                  borderRadius: BorderRadius.circular(5),
                ),
                child: FractionallySizedBox(
                  alignment: Alignment.centerLeft,
                  widthFactor: frac,
                  child: Container(
                    decoration: BoxDecoration(
                      gradient: AppTheme.primaryGradient,
                      borderRadius: BorderRadius.circular(5),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            SizedBox(
              width: 30,
              child: Text(
                '$plays',
                textAlign: TextAlign.right,
                style: TextStyle(
                  color: AppTheme.textMuted,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class MusicDnaTab extends StatelessWidget {
  Color get _cardColor =>
      neon ? const Color(0x0FFFFFFF) : AppTheme.card;
  Color get _borderColor =>
      neon ? const Color(0x24FFFFFF) : AppTheme.cardBorder;

  /// Neon-скин карточек (единая палитра со сценой плеера).
  final bool neon;
  final double bottomInset;

  const MusicDnaTab({super.key, this.neon = false, this.bottomInset = 0});

  @override
  Widget build(BuildContext context) {
    DebugLog.rebuild('MusicDnaTab');
    // Изоляция от шторма: перестраиваемся ТОЛЬКО при изменении данных
    // (история/плейлисты/избранное/библиотека), а не от позиции/плеера.
    context.select<PlayerProvider, int>((p) => p.dataEpoch);
    final player = context.read<PlayerProvider>();

    if (player.totalPlays == 0) {
      return _buildEmptyState();
    }

    final topArtists = player.topArtists(limit: 5);
    final topTracks = player.topTracks(limit: 5);
    final profile = player.listeningTimeProfile;
    final totalMs = player.totalListeningTime.inMilliseconds;
    final hours = (totalMs / 3600000).floor();
    final minutes = ((totalMs % 3600000) / 60000).floor();

    final profileMax = [
      profile.morning,
      profile.day,
      profile.evening,
    ].fold<int>(1, (a, b) => a > b ? a : b);

    Widget timeBar(String label, int value, Color color) {
      return Column(
        children: [
          Text(
            '$value',
            style: TextStyle(
              color: AppTheme.textPrimary,
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          Container(
            width: 34,
            height: 60,
            alignment: Alignment.bottomCenter,
            decoration: BoxDecoration(
              color: AppTheme.surfaceLight,
              borderRadius: BorderRadius.circular(8),
            ),
            child: FractionallySizedBox(
              heightFactor: value / profileMax,
              child: Container(
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            label,
            style: TextStyle(color: AppTheme.textMuted, fontSize: 10),
          ),
        ],
      );
    }

    return ListView(
      padding: EdgeInsets.only(bottom: 24 + bottomInset),
      children: [
        // DNA header card
        Container(
          margin: const EdgeInsets.fromLTRB(14, 12, 14, 4),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                AppTheme.accent.withValues(alpha: AppTheme.accent.a * (0.2)),
                AppTheme.accentPink.withValues(
                  alpha: AppTheme.accentPink.a * (0.15),
                ),
              ],
            ),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: AppTheme.accent.withValues(
                alpha: AppTheme.accent.a * (0.3),
              ),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.fingerprint_rounded,
                    color: AppTheme.accentLight,
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    'Твоя музыкальная ДНК',
                    style: TextStyle(
                      color: AppTheme.textPrimary,
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  _stat(
                    'Прослушано',
                    '$hours ч $minutes м',
                    Icons.timer_outlined,
                    AppTheme.accentCyan,
                  ),
                  const SizedBox(width: 8),
                  _stat(
                    'Треков',
                    '${player.totalPlays}',
                    Icons.play_arrow_rounded,
                    AppTheme.accentGreen,
                  ),
                  const SizedBox(width: 8),
                  _stat(
                    'Уникальных',
                    '${player.uniqueTracksListened}',
                    Icons.music_note_rounded,
                    AppTheme.accentPink,
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Text(
                'Когда ты слушаешь',
                style: TextStyle(
                  color: AppTheme.textSecondary,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceAround,
                children: [
                  timeBar('Утро', profile.morning, AppTheme.accentAmber),
                  timeBar('День', profile.day, AppTheme.accentCyan),
                  timeBar('Вечер', profile.evening, AppTheme.accentPink),
                ],
              ),
              const SizedBox(height: 14),
              Text(
                'Активность по дням',
                style: TextStyle(
                  color: AppTheme.textSecondary,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              _WeekBars(days: player.playsByWeekday),
              const SizedBox(height: 14),
              Text(
                'Активность по часам (24 ч)',
                style: TextStyle(
                  color: AppTheme.textSecondary,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              _HourBars(hours: player.playsByHour),
              const SizedBox(height: 14),
              Text(
                'Жанры в прослушиваниях',
                style: TextStyle(
                  color: AppTheme.textSecondary,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              ...player.topGenres(limit: 5).map(
                    (g) => _GenreBar(
                      genre: g.genre,
                      plays: g.plays,
                      max: player.topGenres(limit: 5).fold<int>(
                        1,
                        (a, b) => a > b.plays ? a : b.plays,
                      ),
                      onTap: () {
                        final tracks = player.visibleTracks
                            .where(
                              (t) => player.primaryGenre(t) == g.genre,
                            )
                            .toList();
                        if (tracks.isNotEmpty) {
                          player.playFromPlaylist(tracks, 0);
                        }
                      },
                    ),
                  ),
            ],
          ),
        ),

        // Time Machine
        Container(
          margin: const EdgeInsets.fromLTRB(14, 8, 14, 4),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: _cardColor,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: _borderColor),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.history_toggle_off_rounded,
                    color: AppTheme.accentLight,
                    size: 18,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    'Машина времени',
                    style: TextStyle(
                      color: AppTheme.textPrimary,
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                'Вернись в любой день и послушай его снова',
                style: TextStyle(color: AppTheme.textMuted, fontSize: 12),
              ),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: () => _pickDay(context, player),
                  icon: const Icon(Icons.calendar_month_rounded, size: 18),
                  label: const Text('Выбрать день'),
                  style: FilledButton.styleFrom(
                    backgroundColor: AppTheme.accent,
                    foregroundColor: Colors.black,
                  ),
                ),
              ),
            ],
          ),
        ),

        if (topArtists.isNotEmpty) ...[
          _sectionHeader('Топ исполнители'),
          ...topArtists.asMap().entries.map((e) {
            final rank = e.key + 1;
            final item = e.value;
            return ListTile(
              dense: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 16),
              leading: Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  gradient: AppTheme.primaryGradient,
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Center(
                  child: Text(
                    '$rank',
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w800,
                      fontSize: 13,
                    ),
                  ),
                ),
              ),
              title: Text(
                item.artist,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(
                '${item.plays} ${_plural(item.plays)}',
                style: TextStyle(color: AppTheme.textMuted, fontSize: 12),
              ),
              trailing: Icon(
                Icons.play_circle_outline_rounded,
                color: AppTheme.accentLight,
                size: 22,
              ),
              onTap: () {
                final tracks = player.visibleTracks
                    .where((t) => t.artist == item.artist)
                    .toList();
                if (tracks.isNotEmpty) {
                  player.playFromPlaylist(tracks, 0);
                }
              },
            );
          }),
        ],

        if (topTracks.isNotEmpty) ...[
          _sectionHeader('Топ треки'),
          ...topTracks.asMap().entries.map((e) {
            final rank = e.key + 1;
            final item = e.value;
            return ListTile(
              dense: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 16),
              leading: Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: AppTheme.surfaceLight,
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Center(
                  child: Text(
                    '$rank',
                    style: TextStyle(
                      color: AppTheme.accentLight,
                      fontWeight: FontWeight.w800,
                      fontSize: 13,
                    ),
                  ),
                ),
              ),
              title: Text(
                item.track.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(
                '${item.track.artist} • ${item.plays} ${_plural(item.plays)}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: AppTheme.textMuted, fontSize: 12),
              ),
              trailing: Icon(
                Icons.play_circle_outline_rounded,
                color: AppTheme.accentLight,
                size: 22,
              ),
              onTap: () => player.playTrack(item.track),
            );
          }),
        ],
      ],
    );
  }

  String _plural(int n) {
    final m10 = n % 10;
    final m100 = n % 100;
    if (m100 >= 11 && m100 <= 19) return 'прослушиваний';
    if (m10 == 1) return 'прослушивание';
    if (m10 >= 2 && m10 <= 4) return 'прослушивания';
    return 'прослушиваний';
  }

  Widget _sectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 6),
      child: Text(
        title,
        style: TextStyle(
          color: AppTheme.accentLight,
          fontSize: 13,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.3,
        ),
      ),
    );
  }

  Widget _stat(String label, String value, IconData icon, Color color) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: Colors.white.a * (0.06)),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(
          children: [
            Icon(icon, color: color, size: 18),
            const SizedBox(height: 4),
            Text(
              value,
              style: TextStyle(
                color: AppTheme.textPrimary,
                fontSize: 14,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              label,
              style: TextStyle(color: AppTheme.textMuted, fontSize: 10),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.fingerprint_rounded,
              color: AppTheme.textMuted,
              size: 48,
            ),
            const SizedBox(height: 12),
            Text(
              'Здесь появится твоя музыкальная ДНК',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppTheme.textSecondary, fontSize: 14),
            ),
            const SizedBox(height: 6),
            Text(
              'Слушай музыку, и приложение изучит твой вкус',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppTheme.textMuted, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _pickDay(BuildContext context, PlayerProvider player) async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: now,
      firstDate: now.subtract(const Duration(days: 365)),
      lastDate: now,
      helpText: 'День для путешествия',
      cancelText: 'Отмена',
      confirmText: 'Открыть',
    );
    if (picked == null) return;

    final dayTracks = player.tracksForDay(picked);
    if (!context.mounted) return;

    if (dayTracks.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('В этот день ты ничего не слушал'),
          duration: Duration(seconds: 2),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }

    final dateLabel =
        '${picked.day.toString().padLeft(2, '0')}.'
        '${picked.month.toString().padLeft(2, '0')}.${picked.year}';

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppTheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 40,
              height: 4,
              margin: const EdgeInsets.only(top: 12, bottom: 12),
              decoration: BoxDecoration(
                color: _borderColor,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Text(
              'Твой день — $dateLabel',
              style: TextStyle(
                color: AppTheme.textPrimary,
                fontSize: 16,
                fontWeight: FontWeight.w700,
              ),
            ),
            Text(
              '${dayTracks.length} ${_plural(dayTracks.length)}',
              style: TextStyle(color: AppTheme.textMuted, fontSize: 12),
            ),
            const SizedBox(height: 8),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                itemCount: dayTracks.length,
                itemBuilder: (ctx, index) {
                  final entry = dayTracks[index];
                  final t = entry.track;
                  final h = entry.time.hour.toString().padLeft(2, '0');
                  final m = entry.time.minute.toString().padLeft(2, '0');
                  return ListTile(
                    dense: true,
                    leading: Text(
                      '$h:$m',
                      style: TextStyle(
                        color: AppTheme.textMuted,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    title: Text(
                      t.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: AppTheme.textPrimary,
                        fontSize: 14,
                      ),
                    ),
                    subtitle: Text(
                      t.artist,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: AppTheme.textMuted, fontSize: 12),
                    ),
                    onTap: () => player.playTrack(t),
                  );
                },
              ),
            ),
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: () {
                    final list = dayTracks.map((e) => e.track).toList();
                    player.playFromPlaylist(list, 0);
                    Navigator.of(ctx).pop();
                  },
                  icon: const Icon(Icons.play_arrow_rounded, size: 20),
                  label: const Text(
                    'Прожить этот день снова',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                  style: FilledButton.styleFrom(
                    backgroundColor: AppTheme.accent,
                    foregroundColor: Colors.black,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }
}
