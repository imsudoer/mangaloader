import 'package:mangaloader/src/rust/api/models.dart';

double? _parseNumber(String value) =>
    double.tryParse(value.trim().replaceAll(',', '.'));

bool chapterMatches(
  Chapter chapter, {
  String? volume,
  String? number,
  int? id,
}) {
  if (id != null && id > 0 && chapter.id == id) return true;
  if (volume == null || number == null) return false;
  final volumeText = volume.trim();
  final numberText = number.trim();
  final chapterVolume = chapter.volume.trim();
  final chapterNumber = chapter.number.trim();
  final parsedVolume = _parseNumber(volumeText);
  final parsedChapterVolume = _parseNumber(chapterVolume);
  final parsedNumber = _parseNumber(numberText);
  final parsedChapterNumber = _parseNumber(chapterNumber);
  final sameVolume = chapterVolume == volumeText ||
      (parsedVolume != null &&
          parsedChapterVolume != null &&
          parsedVolume == parsedChapterVolume);
  final sameNumber = chapterNumber == numberText ||
      (parsedNumber != null &&
          parsedChapterNumber != null &&
          parsedNumber == parsedChapterNumber);
  return sameVolume && sameNumber;
}

/// Orders chapters the way the API returns them (`index`), falling back to
/// numeric volume/number only for locally created rows without an index.
int compareChapters(Chapter a, Chapter b) {
  if (a.index > 0 && b.index > 0 && a.index != b.index) {
    return a.index.compareTo(b.index);
  }
  final volumeA = _parseNumber(a.volume) ?? 0.0;
  final volumeB = _parseNumber(b.volume) ?? 0.0;
  if (volumeA != volumeB) return volumeA.compareTo(volumeB);
  final numberA = _parseNumber(a.number) ?? 0.0;
  final numberB = _parseNumber(b.number) ?? 0.0;
  if (numberA != numberB) return numberA.compareTo(numberB);
  if (a.index != b.index) return a.index.compareTo(b.index);
  final idCompare = a.id.compareTo(b.id);
  if (idCompare != 0) return idCompare;
  return a.number.compareTo(b.number);
}

List<Chapter> sortedChapters(Iterable<Chapter> chapters) {
  final list = List<Chapter>.from(chapters);
  list.sort(compareChapters);
  return list;
}

int findChapterIndex(
  List<Chapter> chapters, {
  required String volume,
  required String number,
}) {
  return chapters.indexWhere(
    (chapter) => chapterMatches(chapter, volume: volume, number: number),
  );
}

int findChapterIdentityIndex(List<Chapter> chapters, Chapter target) {
  if (target.id > 0) {
    final byId = chapters.indexWhere((chapter) => chapter.id == target.id);
    if (byId != -1) return byId;
  }
  return findChapterIndex(
    chapters,
    volume: target.volume,
    number: target.number,
  );
}

Chapter? chapterAdjacentTo(
  List<Chapter> chapters, {
  required String volume,
  required String number,
  required int step,
  int? branchId,
}) {
  if (chapters.isEmpty || step == 0) return null;
  final index = findChapterIndex(chapters, volume: volume, number: number);
  if (index != -1) {
    final target = index + step;
    if (target < 0 || target >= chapters.length) return null;
    return chapters[target];
  }

  final currentVolume = _parseNumber(volume) ?? 0.0;
  final currentNumber = _parseNumber(number) ?? 0.0;
  final candidates = chapters.where((chapter) {
    final candidateVolume = _parseNumber(chapter.volume) ?? 0.0;
    final candidateNumber = _parseNumber(chapter.number) ?? 0.0;
    if (step > 0) {
      return candidateVolume > currentVolume ||
          (candidateVolume == currentVolume &&
              candidateNumber > currentNumber);
    }
    return candidateVolume < currentVolume ||
        (candidateVolume == currentVolume && candidateNumber < currentNumber);
  }).toList();
  if (candidates.isEmpty) return null;
  return step > 0 ? candidates.first : candidates.last;
}

Chapter? chapterAfter(List<Chapter> chapters, Chapter chapter) {
  final index = findChapterIdentityIndex(chapters, chapter);
  if (index == -1 || index + 1 >= chapters.length) return null;
  return chapters[index + 1];
}
