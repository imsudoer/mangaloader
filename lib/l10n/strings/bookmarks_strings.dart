import 'package:flutter/widgets.dart';
import 'package:mangaloader/l10n/app_strings.dart';

class BookmarksStrings extends AppStrings {
  const BookmarksStrings(super.isRu);

  factory BookmarksStrings.of(BuildContext context) =>
      BookmarksStrings(AppStrings.isRussian(context));

  String get title => isRu ? 'Все закладки' : 'All Bookmarks';
  String get emptyTitle => isRu ? 'Закладок пока нет' : 'No bookmarks yet';
  String get emptySubtitle => isRu
      ? 'Откройте главу и нажмите «Добавить закладку» на нужной странице — она появится здесь'
      : 'Open a chapter and bookmark the page you want — it will appear here';
  String get goToLibrary => isRu ? 'Открыть библиотеку' : 'Open library';
  String get retry => isRu ? 'Повторить' : 'Retry';
  String errorLoading(String error) => isRu
      ? 'Не удалось загрузить закладки: $error'
      : 'Could not load bookmarks: $error';

  String get deleteBookmark => isRu ? 'Удалить закладку' : 'Delete bookmark';
  String get bookmarkRemoved => isRu ? 'Закладка удалена' : 'Bookmark removed';
  String get undo => isRu ? 'Вернуть' : 'Undo';
  String get openPage => isRu ? 'Открыть страницу' : 'Open page';
  String get openTitle =>
      isRu ? 'Открыть страницу тайтла' : 'Open title page';
  String get unknownTitle => isRu ? 'Без названия' : 'Untitled';

  String get columnTitle => isRu ? 'Название' : 'Title';
  String get columnChapter => isRu ? 'Глава' : 'Chapter';
  String get columnPage => isRu ? 'Страница' : 'Page';
  String get columnAdded => isRu ? 'Добавлено' : 'Added';

  String chapterLabel(String volume, String number) =>
      isRu ? 'Том $volume · Глава $number' : 'Vol. $volume · Ch. $number';
  String pageLabel(String page) =>
      isRu ? 'Страница $page' : 'Page $page';

  String todayAt(String time) => isRu ? 'Сегодня, $time' : 'Today, $time';
  String yesterdayAt(String time) => isRu ? 'Вчера, $time' : 'Yesterday, $time';
  String daysAgo(String days) =>
      isRu ? '$days дн. назад' : '$days days ago';
}
