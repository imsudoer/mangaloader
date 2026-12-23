import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mangaloader/l10n/strings/statistics_strings.dart';
import 'package:mangaloader/providers/statistics_provider.dart';
import 'package:mangaloader/src/rust/api/models.dart';
import 'package:mangaloader/desktop/desktop_layout.dart';
import 'package:mangaloader/desktop/desktop_platform.dart';
import 'package:mangaloader/desktop/desktop_providers.dart';
import 'package:mangaloader/desktop/desktop_widgets.dart';
import 'package:mangaloader/theme/app_theme.dart';
import 'package:mangaloader/theme/app_tokens.dart';
import 'package:mangaloader/utils/plural.dart';

class StatisticsPage extends ConsumerStatefulWidget {
  const StatisticsPage({super.key});

  @override
  ConsumerState<StatisticsPage> createState() => _StatisticsPageState();
}

class _StatisticsPageState extends ConsumerState<StatisticsPage> {
  @override
  Widget build(BuildContext context) {
    final isRu = Localizations.localeOf(context).languageCode == 'ru';
    final s = StatisticsStrings(isRu);
    final statsAsync = ref.watch(statisticsProvider);

    if (isDesktopPlatform) {
      ref.listen<int>(desktopRefreshProvider, (_, __) {
        ref.invalidate(statisticsProvider);
        ref.invalidate(readingSessionStatsProvider);
        ref.invalidate(readingActivityProvider);
      });
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(s.title, style: const TextStyle(fontWeight: FontWeight.bold)),
      ),
      body: statsAsync.when(
        data: (stats) => RefreshIndicator(
          onRefresh: () async {
            ref.invalidate(statisticsProvider);
            ref.invalidate(readingSessionStatsProvider);
            ref.invalidate(readingActivityProvider);
          },
          child: DesktopWidthLimit(
            maxWidth: DesktopLayout.formMaxWidth,
            child: ListView(
                padding: EdgeInsets.all(isDesktopPlatform ? 24 : 16),
                children: [
                  // Summary 2x3 Grid
                  _buildSummarySection(stats, isRu),
                  const SizedBox(height: 20),

                  // Real Reading Time Section
                  _buildReadingTimeSection(ref, isRu),
                  const SizedBox(height: 20),

                  // Activity Calendar Section
                  _buildActivitySection(context, ref, isRu),
                  const SizedBox(height: 20),

                  // Genres Section
                  _buildGenresSection(stats.topGenres, isRu),
                  const SizedBox(height: 20),

                  // Time of Day Section
                  _buildTimeOfDaySection(stats.timeOfDay, isRu),
                  const SizedBox(height: 20),

                  // Streaks Section
                  _buildStreakSection(stats, isRu),
                ],
              ),
            ),
        ),
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text(s.error('$e'))),
      ),
    );
  }

  Widget _buildSummarySection(ReadingStatistics stats, bool isRu) {
    final s = StatisticsStrings(isRu);
    final metrics = <({IconData icon, String value, String label, Color color})>[
      (
        icon: Icons.menu_book_rounded,
        value: '${stats.totalChaptersRead}',
        label: s.chaptersRead,
        color: const Color(0xFF64B5F6),
      ),
      (
        icon: Icons.auto_stories_rounded,
        value: '${stats.totalPagesRead}',
        label: s.pagesRead,
        color: context.tokens.positive,
      ),
      (
        icon: Icons.task_alt_rounded,
        value: '${stats.completedMangaCount}',
        label: s.completedManga,
        color: context.tokens.caution,
      ),
      (
        icon: Icons.bookmark_outline_rounded,
        value: '${stats.inProgressMangaCount}',
        label: s.inProgress,
        color: const Color(0xFFBA68C8),
      ),
      (
        icon: Icons.folder_outlined,
        value: '${stats.totalLibraryCount}',
        label: s.libraryTitles,
        color: context.tokens.accent,
      ),
      (
        icon: Icons.download_done_rounded,
        value: '${stats.totalDownloadedChapters}',
        label: s.downloadedChapters,
        color: const Color(0xFF4FC3F7),
      ),
    ];

    if (isDesktopPlatform) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            s.overview,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.bold,
              color: context.tokens.textStrong,
            ),
          ),
          const SizedBox(height: 10),
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: metrics.length,
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 3,
              mainAxisExtent: 108,
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
            ),
            itemBuilder: (context, index) {
              final metric = metrics[index];
              return _buildMetricCard(
                metric.icon,
                metric.value,
                metric.label,
                metric.color,
              );
            },
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          s.overview,
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: context.tokens.textStrong),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(child: _buildMetricCard(Icons.menu_book_rounded, '${stats.totalChaptersRead}', s.chaptersRead, const Color(0xFF64B5F6))),
            const SizedBox(width: 10),
            Expanded(child: _buildMetricCard(Icons.auto_stories_rounded, '${stats.totalPagesRead}', s.pagesRead, context.tokens.positive)),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(child: _buildMetricCard(Icons.task_alt_rounded, '${stats.completedMangaCount}', s.completedManga, context.tokens.caution)),
            const SizedBox(width: 10),
            Expanded(child: _buildMetricCard(Icons.bookmark_outline_rounded, '${stats.inProgressMangaCount}', s.inProgress, const Color(0xFFBA68C8))),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(child: _buildMetricCard(Icons.folder_outlined, '${stats.totalLibraryCount}', s.libraryTitles, context.tokens.accent)),
            const SizedBox(width: 10),
            Expanded(child: _buildMetricCard(Icons.download_done_rounded, '${stats.totalDownloadedChapters}', s.downloadedChapters, const Color(0xFF4FC3F7))),
          ],
        ),
      ],
    );
  }

  Widget _buildMetricCard(IconData icon, String value, String label, Color accentColor) {
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: context.tokens.border, width: 0.8),
      ),
      color: context.tokens.surfaceBase,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: accentColor.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(icon, size: 18, color: accentColor),
            ),
            const SizedBox(height: 10),
            Text(
              value,
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.bold,
                color: context.tokens.textStrong,
                fontFeatures: AppTheme.tabularFigures,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              label,
              style: TextStyle(fontSize: 11, color: context.tokens.textSecondary),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildGenresSection(List<GenreCount> genres, bool isRu) {
    final s = StatisticsStrings(isRu);
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: context.tokens.border, width: 0.8),
      ),
      color: context.tokens.surfaceBase,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.pie_chart_outline_rounded, size: 20, color: context.tokens.accent),
                const SizedBox(width: 8),
                Text(
                  s.topGenres,
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: context.tokens.textStrong),
                ),
              ],
            ),
            const SizedBox(height: 14),
            if (genres.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Text(
                  s.noGenreData,
                  style: TextStyle(fontSize: 12, color: context.tokens.accent),
                ),
              )
            else
              ...genres.map((g) {
                return Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(g.name, style: TextStyle(fontSize: 13, color: context.tokens.textStrong, fontWeight: FontWeight.w500)),
                          Text('${g.percentage}% (${g.count})', style: TextStyle(fontSize: 11.5, color: context.tokens.accent, fontFeatures: AppTheme.tabularFigures)),
                        ],
                      ),
                      const SizedBox(height: 5),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(3),
                        child: LinearProgressIndicator(
                          value: (g.percentage / 100).clamp(0.0, 1.0),
                          minHeight: 5,
                          backgroundColor: context.tokens.surfaceRaised,
                          valueColor: AlwaysStoppedAnimation<Color>(context.tokens.accent),
                        ),
                      ),
                    ],
                  ),
                );
              }),
          ],
        ),
      ),
    );
  }

  Widget _buildTimeOfDaySection(TimeOfDayDistribution tod, bool isRu) {
    final s = StatisticsStrings(isRu);
    final total = tod.nightCount + tod.morningCount + tod.afternoonCount + tod.eveningCount;
    double calcPct(int count) => total > 0 ? (count / total * 100) : 0.0;

    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: context.tokens.border, width: 0.8),
      ),
      color: context.tokens.surfaceBase,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.access_time_rounded, size: 20, color: context.tokens.accent),
                const SizedBox(width: 8),
                Text(
                  s.activityTime,
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: context.tokens.textStrong),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(child: _buildTimePeriodItem(Icons.nightlight_round, s.night, '00:00 - 06:00', '${calcPct(tod.nightCount.toInt()).toStringAsFixed(0)}%', const Color(0xFF5C6BC0))),
                Expanded(child: _buildTimePeriodItem(Icons.wb_sunny_outlined, s.morning, '06:00 - 12:00', '${calcPct(tod.morningCount.toInt()).toStringAsFixed(0)}%', context.tokens.caution)),
                Expanded(child: _buildTimePeriodItem(Icons.wb_sunny_rounded, s.afternoon, '12:00 - 18:00', '${calcPct(tod.afternoonCount.toInt()).toStringAsFixed(0)}%', const Color(0xFF4FC3F7))),
                Expanded(child: _buildTimePeriodItem(Icons.bedtime_outlined, s.evening, '18:00 - 24:00', '${calcPct(tod.eveningCount.toInt()).toStringAsFixed(0)}%', const Color(0xFFAB47BC))),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTimePeriodItem(IconData icon, String title, String timeRange, String pct, Color color) {
    return Column(
      children: [
        Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: color.withValues(alpha: 0.15),
          ),
          child: Icon(icon, size: 20, color: color),
        ),
        const SizedBox(height: 6),
        Text(title, style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: context.tokens.textStrong)),
        Text(pct, style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: color, fontFeatures: AppTheme.tabularFigures)),
        const SizedBox(height: 2),
        Text(timeRange, style: TextStyle(fontSize: 9, color: context.tokens.accent)),
      ],
    );
  }

  Widget _buildStreakSection(ReadingStatistics stats, bool isRu) {
    final s = StatisticsStrings(isRu);
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: context.tokens.border, width: 0.8),
      ),
      color: context.tokens.surfaceBase,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.whatshot_rounded, size: 20, color: Color(0xFFFF5722)),
                const SizedBox(width: 8),
                Text(
                  s.streakHighlights,
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: context.tokens.textStrong),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: [
                Column(
                  children: [
                    Text('${stats.currentStreakDays}', style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: context.tokens.textStrong, fontFeatures: AppTheme.tabularFigures)),
                    Text(s.currentStreak, style: TextStyle(fontSize: 11, color: context.tokens.textSecondary)),
                  ],
                ),
                Container(width: 1, height: 30, color: context.tokens.border),
                Column(
                  children: [
                    Text('${stats.maxStreakDays}', style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: context.tokens.caution, fontFeatures: AppTheme.tabularFigures)),
                    Text(s.bestRecord, style: TextStyle(fontSize: 11, color: context.tokens.textSecondary)),
                  ],
                ),
                Container(width: 1, height: 30, color: context.tokens.border),
                Column(
                  children: [
                    Text('${stats.totalActiveDays}', style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: context.tokens.positive, fontFeatures: AppTheme.tabularFigures)),
                    Text(s.activeDays, style: TextStyle(fontSize: 11, color: context.tokens.textSecondary)),
                  ],
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildReadingTimeSection(WidgetRef ref, bool isRu) {
    final s = StatisticsStrings(isRu);
    final sessionAsync = ref.watch(readingSessionStatsProvider);

    return sessionAsync.when(
      data: (sessions) {
        String formatSecs(int secs) {
          if (secs <= 0) return s.zeroMinutes;
          final h = secs ~/ 3600;
          final m = (secs % 3600) ~/ 60;
          if (h > 0) {
            return s.durationHoursMinutes('$h', '$m');
          }
          return s.durationMinutes('$m');
        }

        return Card(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(color: context.tokens.border, width: 0.8),
          ),
          color: context.tokens.surfaceBase,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.timer_outlined, size: 20, color: Color(0xFF64B5F6)),
                    const SizedBox(width: 8),
                    Text(
                      s.readingTimeTracker,
                      style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: context.tokens.textStrong),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceAround,
                  children: [
                    Column(
                      children: [
                        Text(formatSecs(sessions.todayReadingSeconds), style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: context.tokens.textStrong, fontFeatures: AppTheme.tabularFigures)),
                        Text(s.today, style: TextStyle(fontSize: 11, color: context.tokens.textSecondary)),
                      ],
                    ),
                    Container(width: 1, height: 28, color: context.tokens.border),
                    Column(
                      children: [
                        Text(formatSecs(sessions.weekReadingSeconds), style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: context.tokens.positive, fontFeatures: AppTheme.tabularFigures)),
                        Text(s.lastSevenDays, style: TextStyle(fontSize: 11, color: context.tokens.textSecondary)),
                      ],
                    ),
                    Container(width: 1, height: 28, color: context.tokens.border),
                    Column(
                      children: [
                        Text(formatSecs(sessions.totalReadingSeconds), style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: context.tokens.caution, fontFeatures: AppTheme.tabularFigures)),
                        Text(s.allTime, style: TextStyle(fontSize: 11, color: context.tokens.textSecondary)),
                      ],
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
      loading: () => const SizedBox.shrink(),
      error: (_, __) => const SizedBox.shrink(),
    );
  }

  Widget _buildActivitySection(BuildContext context, WidgetRef ref, bool isRu) {
    final s = StatisticsStrings(isRu);
    final scheme = Theme.of(context).colorScheme;
    final activityAsync = ref.watch(readingActivityProvider);

    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: scheme.onSurface.withValues(alpha: 0.1),
          width: 0.8,
        ),
      ),
      color: scheme.surface,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.calendar_month_rounded, size: 20, color: context.tokens.accent),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    s.activityCalendar,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                      color: scheme.onSurface,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            activityAsync.when(
              data: (activity) => _buildActivityBody(context, activity, s, isRu),
              loading: () => const Center(
                child: Padding(
                  padding: EdgeInsets.symmetric(vertical: 16),
                  child: SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              ),
              error: (_, __) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  s.activityLoadError,
                  style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildActivityBody(
    BuildContext context,
    ReadingActivity activity,
    StatisticsStrings s,
    bool isRu,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final thisWeek = activity.thisWeekChapters.toInt();
    final lastWeek = activity.lastWeekChapters.toInt();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: _buildWeekStat(
                context,
                s.thisWeek,
                thisWeek,
                Plural.chaptersUnit(thisWeek, isRu ? 'ru' : 'en'),
                emphasize: true,
              ),
            ),
            Container(
              width: 1,
              height: 34,
              margin: const EdgeInsets.symmetric(horizontal: 12),
              color: scheme.onSurface.withValues(alpha: 0.12),
            ),
            Expanded(
              child: _buildWeekStat(
                context,
                s.lastWeek,
                lastWeek,
                Plural.chaptersUnit(lastWeek, isRu ? 'ru' : 'en'),
                emphasize: false,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        _buildWeekTrend(context, s, thisWeek, lastWeek, isRu),
        const SizedBox(height: 16),
        _buildActivityCalendar(context, activity, s, isRu),
      ],
    );
  }

  Widget _buildWeekStat(
    BuildContext context,
    String label,
    int chapters,
    String unit, {
    required bool emphasize,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 3),
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Text(
              '$chapters',
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.bold,
                color: emphasize ? scheme.onSurface : scheme.onSurfaceVariant,
                fontFeatures: AppTheme.tabularFigures,
              ),
            ),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                unit,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildWeekTrend(
    BuildContext context,
    StatisticsStrings s,
    int current,
    int previous,
    bool isRu,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final positive = context.tokens.positive;
    final negative = isDark ? const Color(0xFFEF9A9A) : scheme.error;

    late final String text;
    late final IconData icon;
    late final Color color;

    if (current == previous) {
      text = s.noChange;
      icon = Icons.remove_rounded;
      color = scheme.onSurfaceVariant;
    } else if (previous == 0) {
      text = '+${Plural.chapters(current, isRu ? 'ru' : 'en')}';
      icon = Icons.trending_up_rounded;
      color = positive;
    } else {
      final percent = ((current - previous) * 100 / previous).round();
      if (percent == 0) {
        text = s.noChange;
        icon = Icons.remove_rounded;
        color = scheme.onSurfaceVariant;
      } else if (percent > 0) {
        text = s.percentDelta(percent);
        icon = Icons.trending_up_rounded;
        color = positive;
      } else {
        text = s.percentDelta(percent);
        icon = Icons.trending_down_rounded;
        color = negative;
      }
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 4),
          Text(
            text,
            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: color),
          ),
        ],
      ),
    );
  }

  Widget _buildActivityCalendar(
    BuildContext context,
    ReadingActivity activity,
    StatisticsStrings s,
    bool isRu,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final dayCounts = <String, int>{
      for (final day in activity.days) day.date: day.chapters.toInt(),
    };
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    // Day arithmetic goes through DateTime's calendar constructor so a DST
    // transition never shifts a cell onto the previous evening.
    final gridStart = DateTime(today.year, today.month, today.day - (today.weekday - 1) - 11 * 7);
    final weekdayLabels = s.weekdayShort;
    final monthLabels = s.monthShort;

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.3,
      child: LayoutBuilder(
        builder: (context, constraints) {
          const labelWidth = 26.0;
          const gap = 3.0;
          const maxCell = 24.0;
          final available = constraints.maxWidth - labelWidth;
          final cellSize = ((available - gap * 11) / 12).clamp(14.0, maxCell);
          final gridWidth = labelWidth + cellSize * 12 + gap * 11;

          final monthWidgets = <Widget>[];
          for (int column = 0; column < 12; column++) {
            final columnDate =
                DateTime(gridStart.year, gridStart.month, gridStart.day + column * 7);
            if (column > 0) {
              final previousDate =
                  DateTime(gridStart.year, gridStart.month, gridStart.day + (column - 1) * 7);
              if (previousDate.month == columnDate.month) continue;
            }
            monthWidgets.add(
              Positioned(
                left: labelWidth + column * (cellSize + gap),
                top: 0,
                child: Text(
                  monthLabels[columnDate.month - 1],
                  maxLines: 1,
                  softWrap: false,
                  style: TextStyle(fontSize: 9, color: scheme.onSurfaceVariant),
                ),
              ),
            );
          }

          var hasActivity = false;
          final rows = <Widget>[];
          for (int row = 0; row < 7; row++) {
            final cells = <Widget>[];
            for (int column = 0; column < 12; column++) {
              final date =
                  DateTime(gridStart.year, gridStart.month, gridStart.day + column * 7 + row);
              Widget cell;
              if (date.isAfter(today)) {
                cell = SizedBox(width: cellSize, height: cellSize);
              } else {
                final chapters = dayCounts[_dateKey(date)] ?? 0;
                if (chapters > 0) hasActivity = true;
                final tooltip = s.dayActivityTooltip(
                  s.fullDate(date.day, date.month, date.year),
                  Plural.chapters(chapters, isRu ? 'ru' : 'en'),
                );
                final isToday = date == today;
                cell = Semantics(
                  label: tooltip,
                  container: true,
                  child: Tooltip(
                    message: tooltip,
                    excludeFromSemantics: true,
                    waitDuration: const Duration(milliseconds: 250),
                    child: Container(
                      width: cellSize,
                      height: cellSize,
                      decoration: BoxDecoration(
                        color: _activityCellColor(_activityLevel(chapters), scheme),
                        borderRadius: BorderRadius.circular(3),
                        border: isToday
                            ? Border.all(
                                color: scheme.onSurface.withValues(alpha: 0.5),
                                width: 1,
                              )
                            : null,
                      ),
                    ),
                  ),
                );
              }
              cells.add(
                column == 0
                    ? cell
                    : Padding(padding: const EdgeInsets.only(left: gap), child: cell),
              );
            }
            rows.add(
              Padding(
                padding: EdgeInsets.only(top: row == 0 ? 0 : gap),
                child: Row(
                  children: [
                    SizedBox(
                      width: labelWidth,
                      child: Text(
                        weekdayLabels[row],
                        style: TextStyle(fontSize: 9, color: scheme.onSurfaceVariant),
                      ),
                    ),
                    ...cells,
                  ],
                ),
              ),
            );
          }

          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: SizedBox(
                  width: gridWidth,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: gridWidth,
                        height: 15,
                        child: Stack(
                          clipBehavior: Clip.none,
                          children: monthWidgets,
                        ),
                      ),
                      ...rows,
                    ],
                  ),
                ),
              ),
              if (!hasActivity)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    s.noActivityInPeriod,
                    style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
                  ),
                ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      s.less,
                      style: TextStyle(fontSize: 10, color: scheme.onSurfaceVariant),
                    ),
                    const SizedBox(width: 5),
                    for (int level = 0; level < 5; level++)
                      Padding(
                        padding: EdgeInsets.only(left: level == 0 ? 0 : 3),
                        child: Container(
                          width: 10,
                          height: 10,
                          decoration: BoxDecoration(
                            color: _activityCellColor(level, scheme),
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                    const SizedBox(width: 5),
                    Text(
                      s.more,
                      style: TextStyle(fontSize: 10, color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  int _activityLevel(int chapters) {
    if (chapters <= 0) return 0;
    if (chapters <= 2) return 1;
    if (chapters <= 5) return 2;
    if (chapters <= 9) return 3;
    return 4;
  }

  Color _activityCellColor(int level, ColorScheme scheme) {
    switch (level) {
      case 0:
        return scheme.surfaceContainerHighest;
      case 1:
        return context.tokens.accent.withValues(alpha: 0.35);
      case 2:
        return context.tokens.accent.withValues(alpha: 0.55);
      case 3:
        return context.tokens.accent.withValues(alpha: 0.78);
      default:
        return context.tokens.accent;
    }
  }

  String _dateKey(DateTime date) {
    final month = date.month.toString().padLeft(2, '0');
    final day = date.day.toString().padLeft(2, '0');
    return '${date.year}-$month-$day';
  }
}
