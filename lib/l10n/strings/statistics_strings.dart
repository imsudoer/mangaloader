import 'package:flutter/widgets.dart';
import 'package:mangaloader/l10n/app_strings.dart';

class StatisticsStrings extends AppStrings {
  const StatisticsStrings(super.isRu);

  factory StatisticsStrings.of(BuildContext context) =>
      StatisticsStrings(AppStrings.isRussian(context));

  String get title => isRu ? 'Статистика чтения' : 'Reading Statistics';
  String error(String error) => isRu ? 'Ошибка: $error' : 'Error: $error';

  String get overview => isRu ? 'Общие показатели' : 'Overview';
  String get chaptersRead => isRu ? 'Прочитано глав' : 'Chapters Read';
  String get pagesRead => isRu ? 'Страниц прочитано' : 'Pages Read';
  String get completedManga => isRu ? 'Завершено тайтлов' : 'Completed Manga';
  String get inProgress => isRu ? 'В процессе чтения' : 'In Progress';
  String get libraryTitles => isRu ? 'Всего в библиотеке' : 'Library Titles';
  String get downloadedChapters => isRu ? 'Скачано глав (CBZ)' : 'Downloaded (CBZ)';

  String get topGenres => isRu ? 'Любимые жанры' : 'Top Genres';
  String get noGenreData =>
      isRu ? 'Пока нет данных. Читайте больше глав!' : 'No data yet. Read more chapters!';

  String get activityTime =>
      isRu ? 'Время активности' : 'Reading Activity Time';
  String get night => isRu ? 'Ночь' : 'Night';
  String get morning => isRu ? 'Утро' : 'Morning';
  String get afternoon => isRu ? 'День' : 'Afternoon';
  String get evening => isRu ? 'Вечер' : 'Evening';

  String get streakHighlights => isRu ? 'Рекорды стрика' : 'Streak Highlights';
  String get currentStreak => isRu ? 'Текущий стрик' : 'Current Streak';
  String get bestRecord => isRu ? 'Лучший рекорд' : 'Best Record';
  String get activeDays => isRu ? 'Дней в приложении' : 'Active Days';

  String get readingTimeTracker =>
      isRu ? 'Время за чтением' : 'Reading Time Tracker';
  String get today => isRu ? 'Сегодня' : 'Today';
  String get lastSevenDays => isRu ? 'За 7 дней' : 'Last 7 Days';
  String get allTime => isRu ? 'Всего' : 'All Time';
  String get zeroMinutes => isRu ? '0м' : '0m';
  String durationHoursMinutes(String hours, String minutes) =>
      isRu ? '$hours ч $minutes м' : '${hours}h ${minutes}m';
  String durationMinutes(String minutes) =>
      isRu ? '$minutes м' : '${minutes}m';

  String get activityCalendar =>
      isRu ? 'Календарь активности' : 'Activity Calendar';
  String get thisWeek => isRu ? 'Эта неделя' : 'This week';
  String get lastWeek => isRu ? 'Прошлая неделя' : 'Last week';
  String get chaptersUnit => isRu ? 'глав' : 'chapters';
  String get less => isRu ? 'Меньше' : 'Less';
  String get more => isRu ? 'Больше' : 'More';
  String get noChange => isRu ? 'Без изменений' : 'No change';
  String get activityLoadError =>
      isRu ? 'Не удалось загрузить активность' : 'Could not load activity';
  String get noActivityInPeriod => isRu
      ? 'За последние 12 недель нет прочитанных глав'
      : 'No chapters read in the last 12 weeks';
  String percentDelta(int percent) => percent > 0 ? '+$percent%' : '$percent%';
  List<String> get weekdayShort => isRu
      ? const ['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Вс']
      : const ['Mo', 'Tu', 'We', 'Th', 'Fr', 'Sa', 'Su'];
  List<String> get monthShort => isRu
      ? const [
          'янв',
          'фев',
          'мар',
          'апр',
          'май',
          'июн',
          'июл',
          'авг',
          'сен',
          'окт',
          'ноя',
          'дек',
        ]
      : const [
          'Jan',
          'Feb',
          'Mar',
          'Apr',
          'May',
          'Jun',
          'Jul',
          'Aug',
          'Sep',
          'Oct',
          'Nov',
          'Dec',
        ];
  String fullDate(int day, int month, int year) =>
      isRu ? '$day ${monthShort[month - 1]} $year' : '${monthShort[month - 1]} $day, $year';
  String dayActivityTooltip(String date, String chapters) => '$date: $chapters';
}