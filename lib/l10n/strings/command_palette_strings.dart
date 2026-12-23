import 'package:flutter/widgets.dart';
import 'package:mangaloader/l10n/app_strings.dart';

/// Strings of the desktop command palette (Ctrl+K).
class CommandPaletteStrings extends AppStrings {
  const CommandPaletteStrings(super.isRu);

  factory CommandPaletteStrings.of(BuildContext context) =>
      CommandPaletteStrings(AppStrings.isRussian(context));

  String get title => isRu ? 'Команды и поиск' : 'Commands and search';
  String get hint =>
      isRu ? 'Введите запрос или выберите действие' : 'Type a query or pick an action';
  String get searchLabel =>
      isRu ? 'Поиск по командам и тайтлам' : 'Search commands and titles';
  String get clearSearch => isRu ? 'Очистить запрос' : 'Clear query';
  String get close => isRu ? 'Закрыть палитру команд' : 'Close command palette';

  String get groupRecentSearches =>
      isRu ? 'Недавние запросы' : 'Recent searches';
  String get groupLibrary => isRu ? 'Библиотека' : 'Library';
  String get groupDownloads => isRu ? 'Загрузки' : 'Downloads';
  String get groupCatalog => isRu ? 'Каталог' : 'Catalog';
  String get groupScreens => isRu ? 'Разделы' : 'Screens';
  String get groupActions => isRu ? 'Действия' : 'Actions';

  String get recentSearchSubtitle =>
      isRu ? 'Повторить поиск в каталоге' : 'Run catalog search again';
  String get openMangaSubtitle =>
      isRu ? 'Открыть страницу тайтла' : 'Open title page';
  String searchCatalogFor(String query) =>
      isRu ? 'Искать «$query» в каталоге' : 'Search "$query" in catalog';
  String get searchCatalogSubtitle => isRu
      ? 'Перейти в каталог и выполнить поиск'
      : 'Open catalog and run the search';

  String get actionCheckUpdates =>
      isRu ? 'Проверить обновления' : 'Check for updates';
  String get actionCheckUpdatesSubtitle => isRu
      ? 'Найти новые главы в библиотеке'
      : 'Look for new chapters in the library';
  String get actionCheckingUpdates =>
      isRu ? 'Проверяем новые главы...' : 'Checking for new chapters...';
  String get actionReaderSettings =>
      isRu ? 'Открыть настройки читалки' : 'Open reader settings';
  String get actionReaderSettingsSubtitle =>
      isRu ? 'Параметры чтения по умолчанию' : 'Default reading preferences';
  String get actionRefresh => isRu ? 'Обновить страницу' : 'Refresh page';
  String get actionRefreshSubtitle => isRu
      ? 'Перечитать данные текущего экрана (F5)'
      : 'Reload current screen data (F5)';
  String get readerSettingsQuery => isRu ? 'Читалка' : 'Reader';

  String get emptyTitle => isRu ? 'Ничего не найдено' : 'Nothing found';
  String get emptySubtitle => isRu
      ? 'Попробуйте другой запрос или выберите раздел'
      : 'Try another query or pick a screen';

  String get footerMove => isRu ? 'Выбрать' : 'Select';
  String get footerOpen => isRu ? 'Открыть' : 'Open';
  String get footerClose => isRu ? 'Закрыть' : 'Close';
}
