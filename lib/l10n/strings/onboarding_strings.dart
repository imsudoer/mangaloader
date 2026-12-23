import 'package:flutter/widgets.dart';
import 'package:mangaloader/l10n/app_strings.dart';

class OnboardingStrings extends AppStrings {
  const OnboardingStrings(super.isRu);

  factory OnboardingStrings.of(BuildContext context) =>
      OnboardingStrings(AppStrings.isRussian(context));

  String stepLabel(int step, int total) =>
      isRu ? 'Шаг $step из $total' : 'Step $step of $total';
  String get skip => isRu ? 'Пропустить' : 'Skip';
  String get back => isRu ? 'Назад' : 'Back';
  String get next => isRu ? 'Далее' : 'Next';
  String get finish => isRu ? 'Начать' : 'Get started';

  // Language and theme
  String get welcomeTitle =>
      isRu ? 'Добро пожаловать в MangaLoader' : 'Welcome to MangaLoader';
  String get welcomeSubtitle => isRu
      ? 'Выберите язык и тему. Всё это можно поменять позже в настройках.'
      : 'Pick a language and theme. Both can be changed later in settings.';
  String get languageTitle => isRu ? 'Язык интерфейса' : 'Interface language';
  String get languageAuto => isRu ? 'Авто' : 'Auto';
  String get themeTitle => isRu ? 'Тема' : 'Theme';
  String get themeSystem => isRu ? 'Система' : 'System';
  String get themeDark => isRu ? 'Тёмная' : 'Dark';
  String get themeLight => isRu ? 'Светлая' : 'Light';

  // Reader preset
  String get readerTitle => isRu ? 'Как вы читаете?' : 'How do you read?';
  String get readerSubtitle => isRu
      ? 'Это стартовый режим читалки. Его можно переключить в любой главе.'
      : 'This is the starting reader mode. You can switch it inside any chapter.';
  String get webtoonTitle => isRu ? 'Вебтун' : 'Webtoon';
  String get webtoonDescription => isRu
      ? 'Вертикальная прокрутка, страницы идут одна за другой'
      : 'Vertical scroll, pages stacked one after another';
  String get mangaTitle => isRu ? 'Манга' : 'Manga';
  String get mangaDescription => isRu
      ? 'Справа налево, по одной странице'
      : 'Right to left, one page at a time';
  String get comicTitle => isRu ? 'Комикс' : 'Comic';
  String get comicDescription => isRu
      ? 'Слева направо, по одной странице'
      : 'Left to right, one page at a time';

  // Account
  String get accountTitle => isRu ? 'Аккаунт MangaLib' : 'MangaLib Account';
  String get accountSubtitle => isRu
      ? 'Необязательно. Вход открывает синхронизацию закладок с сайтом, а каталог, загрузки и читалка работают и без аккаунта.'
      : 'Optional. Signing in syncs bookmarks with the site; the catalog, downloads and reader work without an account.';
  String get signIn => isRu ? 'Войти в аккаунт' : 'Sign in';
  String accountSignedIn(String username) => isRu
      ? 'Вы вошли как $username'
      : 'Signed in as $username';
  String get later => isRu ? 'Позже' : 'Later';

  // Backup
  String get backupTitle =>
      isRu ? 'Восстановить из резервной копии?' : 'Restore from a backup?';
  String get backupSubtitle => isRu
      ? 'Если вы раньше экспортировали базу в JSON, можно сразу вернуть библиотеку, историю и закладки.'
      : 'If you exported the database as JSON before, you can bring back the library, history and bookmarks right away.';
  String get restoreBackup =>
      isRu ? 'Выбрать файл резервной копии' : 'Choose backup file';
  String get backupRestored =>
      isRu ? 'Библиотека восстановлена' : 'Library restored';
  String get backupFailed => isRu
      ? 'Не удалось восстановить копию. Попробуйте другой файл или продолжите без неё.'
      : 'Could not restore the backup. Try another file or continue without it.';
}
