import 'package:flutter/widgets.dart';
import 'package:mangaloader/l10n/app_strings.dart';

class LibraryStrings extends AppStrings {
  const LibraryStrings(super.isRu);

  factory LibraryStrings.of(BuildContext context) =>
      LibraryStrings(AppStrings.isRussian(context));

  String get title => isRu ? 'Моя библиотека' : 'My Library';
  String get exitSelection => isRu ? 'Выйти из выбора' : 'Exit selection';
  String selectedCount(String count) =>
      isRu ? 'Выбрано: $count' : 'Selected: $count';
  String get searchHint =>
      isRu ? 'Поиск в библиотеке...' : 'Search library...';
  String get syncWithMangalib =>
      isRu ? 'Синхронизировать с MangaLib' : 'Sync with MangaLib';
  String get search => isRu ? 'Поиск' : 'Search';
  String get viewList => isRu ? 'Список' : 'List';
  String get viewGrid => isRu ? 'Сетка' : 'Grid';
  String get customizeView =>
      isRu ? 'Настроить вид' : 'Customize view';
  String get viewSettingsTitle =>
      isRu ? 'Вид библиотеки' : 'Library view';
  String get viewMode => isRu ? 'Режим отображения' : 'Layout';
  String get viewGrid3 => isRu ? 'Сетка 3' : '3-column';
  String get viewGrid2 => isRu ? 'Сетка 2' : '2-column';
  String get viewGrid4 => isRu ? 'Сетка 4' : '4-column';
  String get compactDensity =>
      isRu ? 'Компактная плотность' : 'Compact density';
  String get showProgress =>
      isRu ? 'Прогресс чтения' : 'Reading progress';
  String get showUnread =>
      isRu ? 'Непрочитанные главы' : 'Unread chapters';
  String get showTags => isRu ? 'Теги' : 'Tags';
  String get showListType =>
      isRu ? 'Категория в списке' : 'Category in list';
  String get resetView => isRu ? 'Сбросить' : 'Reset';
  String get sort => isRu ? 'Сортировка' : 'Sort';
  String get sortDateAdded =>
      isRu ? 'По дате добавления' : 'Date added';
  String get sortTitle => isRu ? 'По названию (А-Я)' : 'Title (A-Z)';
  String get sortRating => isRu ? 'По рейтингу' : 'Rating';
  String get sortProgress =>
      isRu ? 'По прогрессу чтения' : 'Reading progress';
  String get sortChapters =>
      isRu ? 'По количеству глав' : 'Total chapters';
  String get readingStatistics =>
      isRu ? 'Статистика чтения' : 'Reading Statistics';
  String get actions => isRu ? 'Действия' : 'Actions';
  String get newList => isRu ? 'Новый список' : 'New Custom List';
  String get exportBackup =>
      isRu ? 'Экспорт базы (JSON)' : 'Export Backup (JSON)';
  String get importBackup =>
      isRu ? 'Импорт базы (JSON)' : 'Import Backup (JSON)';
  String get exportMal =>
      isRu ? 'Экспорт в MyAnimeList' : 'Export to MyAnimeList';
  String get importMal =>
      isRu ? 'Импорт из MyAnimeList' : 'Import from MyAnimeList';
  String get openLocalFile =>
      isRu ? 'Локальный файл CBZ / ZIP' : 'Local CBZ / ZIP';

  String get all => isRu ? 'Все' : 'All';
  String get tabReading => isRu ? 'Читаю' : 'Reading';
  String get tabPlanToRead => isRu ? 'В планах' : 'Plan to Read';
  String get tabCompleted => isRu ? 'Прочитано' : 'Completed';
  String get tabFavorites => isRu ? 'Любимое' : 'Favorites';
  String get tabOnHold => isRu ? 'Отложено' : 'On Hold';
  String get tabDropped => isRu ? 'Брошено' : 'Dropped';

  String get listTypeReading => isRu ? 'Читаю' : 'Reading';
  String get listTypePlanToRead => isRu ? 'В планах' : 'Plan to read';
  String get listTypeCompleted => isRu ? 'Прочитано' : 'Completed';
  String get listTypeFavorites => isRu ? 'Любимое' : 'Favorites';
  String get listTypeOnHold => isRu ? 'Отложено' : 'On hold';
  String get listTypeDropped => isRu ? 'Брошено' : 'Dropped';

  String get emptyTitle => isRu ? 'Библиотека пуста' : 'Your library is empty';
  String get emptySubtitle => isRu
      ? 'Добавляйте тайтлы из каталога или поиска'
      : 'Add manga from catalog or search';
  String get browseCatalog => isRu ? 'Перейти в каталог' : 'Browse Catalog';
  String get emptyCategory =>
      isRu ? 'В этой категории пока ничего нет' : 'No items in this category';
  String get emptyCategorySubtitle => isRu
      ? 'Добавьте тайтлы из каталога или выберите другую категорию'
      : 'Add titles from the catalog or pick another category';
  String get resetFilters => isRu ? 'Сбросить фильтры' : 'Reset filters';
  String get emptyTagFilter => isRu
      ? 'Нет тайтлов с выбранными тегами'
      : 'No titles with selected tags';
  String get emptyNewChapters => isRu
      ? 'Нет тайтлов с новыми главами'
      : 'No titles with new chapters';
  String get newChaptersFilter => isRu ? 'Есть новые' : 'Has new chapters';
  String newChaptersShort(String count) =>
      isRu ? '+$count гл.' : '+$count ch.';
  String newChaptersLabel(String count) =>
      isRu ? 'Новых глав: $count' : 'New chapters: $count';
  String get checkUpdates =>
      isRu ? 'Проверить обновления' : 'Check for updates';
  String get compactView =>
      isRu ? 'Компактный вид' : 'Compact view';
  String get comfortableView =>
      isRu ? 'Обычный вид' : 'Comfortable view';
  String get updatesCheckInProgress =>
      isRu ? 'Проверка обновлений уже идёт' : 'Update check is already running';
  String get noNewChapters => isRu ? 'Новых глав нет' : 'No new chapters';
  String updatesFound(String count) =>
      isRu ? 'Найдено обновлений: $count' : 'Updates found: $count';
  String checkUpdatesFailed(String error) => isRu
      ? 'Не удалось проверить обновления: $error'
      : 'Could not check for updates: $error';
  String unread(String chapters) =>
      isRu ? '$chapters не прочитано' : '$chapters unread';

  String get moveToList => isRu ? 'Переместить в список' : 'Move to list';
  String get deleteDownloads => isRu ? 'Удалить загрузки' : 'Delete downloads';
  String get removeFromLibrary =>
      isRu ? 'Убрать из библиотеки' : 'Remove from library';
  String get cancel => isRu ? 'Отмена' : 'Cancel';
  String get create => isRu ? 'Создать' : 'Create';
  String get listNameHint => isRu ? 'Название списка' : 'List name';

  String titlesMoved(String count) =>
      isRu ? 'Перемещено тайтлов: $count' : 'Titles moved: $count';
  String movedWithFailures(String moved, String failed) => isRu
      ? 'Перемещено: $moved, ошибок: $failed'
      : 'Moved: $moved, failed: $failed';

  String get deleteDownloadsTitle =>
      isRu ? 'Удалить загрузки?' : 'Delete downloads?';
  String deleteDownloadsMessage(String count) => isRu
      ? 'Скачанные главы выбранных тайтлов ($count) будут удалены с устройства.'
      : 'Downloaded chapters of the selected titles ($count) will be deleted from this device.';
  String get delete => isRu ? 'Удалить' : 'Delete';
  String downloadsDeletedFor(String count) => isRu
      ? 'Загрузки удалены у тайтлов: $count'
      : 'Downloads deleted for titles: $count';
  String deletedWithFailures(String deleted, String failed) => isRu
      ? 'Удалено: $deleted, ошибок: $failed'
      : 'Deleted: $deleted, failed: $failed';

  String get removeFromLibraryTitle =>
      isRu ? 'Убрать из библиотеки?' : 'Remove from library?';
  String removeFromLibraryMessage(String count) => isRu
      ? 'Выбранные тайтлы ($count) будут убраны из библиотеки. Скачанные главы останутся на устройстве.'
      : 'The selected titles ($count) will be removed from your library. Downloaded chapters stay on this device.';
  String get remove => isRu ? 'Убрать' : 'Remove';
  String removedFromLibrary(String count) =>
      isRu ? 'Убрано из библиотеки: $count' : 'Removed from library: $count';
  String removedWithFailures(String removed, String failed) => isRu
      ? 'Убрано: $removed, ошибок: $failed'
      : 'Removed: $removed, failed: $failed';

  String get viewDetails =>
      isRu ? 'Открыть страницу тайтла' : 'View manga details';
  String get changeCategory =>
      isRu ? 'Сменить категорию / статус' : 'Move to another category';
  String get deleteFromLibrary =>
      isRu ? 'Удалить из библиотеки' : 'Remove from library';
  String get titleRemoved =>
      isRu ? 'Тайтл удалён из библиотеки' : 'Removed from library';
  String get selectCategory => isRu ? 'Выберите категорию' : 'Select Category';
  String get openTitle => isRu ? 'Открыть страницу тайтла' : 'Open title page';
  String get addToLibrary => isRu ? 'Добавить в библиотеку' : 'Add to library';
  String get addedToLibrary => isRu ? 'Добавлено в библиотеку' : 'Added to library';
  String get addToLibraryFailed =>
      isRu ? 'Не удалось добавить тайтл' : 'Could not add title';
  String get selectTitle => isRu ? 'Выбрать' : 'Select';
  String get removeFromContinue => isRu
      ? 'Убрать из «Продолжить чтение»'
      : 'Remove from Continue Reading';
  String get removedFromContinue => isRu
      ? 'Тайтл убран из «Продолжить чтение»'
      : 'Removed from Continue Reading';
  String get removeFromContinueFailed => isRu
      ? 'Не удалось убрать из «Продолжить чтение»'
      : 'Could not remove from Continue Reading';

  String titlesSynced(String count) => isRu
      ? 'Синхронизировано $count тайтлов из MangaLib'
      : 'Synced $count titles from MangaLib';
  String get signInToSync => isRu
      ? 'Войдите в аккаунт MangaLib для синхронизации'
      : 'Sign in to MangaLib to sync';
  String get signIn => isRu ? 'Войти' : 'Sign In';
  String syncStage(String current, String total, String label) => isRu
      ? 'Синхронизация: $label ($current/$total)'
      : 'Syncing: $label ($current/$total)';
  String get syncFailed => isRu
      ? 'Не удалось синхронизировать с MangaLib'
      : 'Could not sync with MangaLib';
  String get syncCancelled => isRu
      ? 'Синхронизация отменена'
      : 'Sync cancelled';
  String get retry => isRu ? 'Повторить' : 'Retry';
  String get exportFailed => isRu
      ? 'Не удалось экспортировать резервную копию'
      : 'Could not export backup';
  String get restoreFailed => isRu
      ? 'Не удалось восстановить резервную копию'
      : 'Could not restore backup';
  String get malExportFailed => isRu
      ? 'Не удалось экспортировать в MyAnimeList'
      : 'Could not export to MyAnimeList';
  String get malImportFailed => isRu
      ? 'Не удалось импортировать из MyAnimeList'
      : 'Could not import from MyAnimeList';
  String get loadErrorTitle => isRu
      ? 'Не удалось загрузить библиотеку'
      : 'Could not load library';
  String get loadErrorMessage => isRu
      ? 'Проверьте доступ к хранилищу и попробуйте ещё раз.'
      : 'Check storage access and try again.';
  String get copyError => isRu ? 'Скопировать текст ошибки' : 'Copy error';
  String get errorCopied => isRu ? 'Текст ошибки скопирован' : 'Error copied';
  String chapterProgress(String volume, String chapter) => isRu
      ? 'Т.$volume Гл.$chapter'
      : 'Vol. $volume Ch. $chapter';
  String lastReadProgress(String volume, String chapter) => isRu
      ? 'Посл. чтение: Том $volume Гл $chapter'
      : 'Last read: Vol. $volume Ch. $chapter';
  String get backupShareText => isRu
      ? 'Резервная копия библиотеки MangaLoader'
      : 'MangaLoader Backup';
  String get backupRestored => isRu
      ? 'Резервная копия успешно восстановлена!'
      : 'Backup restored successfully!';
  String get malExportShareText =>
      isRu ? 'Экспорт библиотеки MyAnimeList (MAL)' : 'MyAnimeList Export (XML)';
  String malImportDone(String imported, String updated) => isRu
      ? 'Импорт MAL завершен: добавлено $imported, обновлено $updated'
      : 'MAL Import done: $imported added, $updated updated';
}