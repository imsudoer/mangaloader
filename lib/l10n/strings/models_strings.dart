class ModelsStrings {
  final bool isRu;
  const ModelsStrings(this.isRu);

  String get sectionTitle => isRu ? 'Модели' : 'Models';
  String get sectionSubtitle => isRu
      ? 'Скачиваются внутри приложения и работают без интернета'
      : 'Downloaded inside the app and work offline';

  String get depthPurpose => isRu ? 'Карта глубины' : 'Depth map';
  String get depthDescription => isRu
      ? 'Улучшает 2.5D-параллакс: передний и задний план разделяются точнее'
      : 'Improves 2.5D parallax by separating foreground and background';

  String get download => isRu ? 'Скачать' : 'Download';
  String get cancel => isRu ? 'Отмена' : 'Cancel';
  String get delete => isRu ? 'Удалить' : 'Delete';
  String get installed => isRu ? 'Установлено' : 'Installed';
  String get notInstalled => isRu ? 'Не установлено' : 'Not installed';
  String get downloading => isRu ? 'Загрузка...' : 'Downloading...';
  String percent(int value) => '$value%';
  String get downloadFailed => isRu
      ? 'Не удалось скачать. Проверьте соединение и повторите.'
      : 'Download failed. Check your connection and try again.';
  String get deleteTitle => isRu ? 'Удалить модель?' : 'Delete model?';
  String deleteConfirm(String purpose) => isRu
      ? '«$purpose» будет удалена с устройства. Связанные эффекты перестанут её использовать.'
      : '“$purpose” will be removed from the device. Related effects will stop using it.';
  String get keepAction => isRu ? 'Оставить' : 'Keep';

  String size(int bytes) {
    final mb = bytes / (1024 * 1024);
    final text = mb >= 100 ? mb.toStringAsFixed(0) : mb.toStringAsFixed(1);
    return isRu ? 'Размер: $text МБ' : 'Size: $text MB';
  }

  String license(String value) =>
      isRu ? 'Лицензия: $value' : 'License: $value';
}
