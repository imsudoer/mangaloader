import 'package:flutter_test/flutter_test.dart';
import 'package:mangaloader/src/rust/api/models.dart';
import 'package:mangaloader/utils/chapter_order.dart';

Chapter chapter({
  int id = 1,
  int index = 0,
  String volume = '1',
  String number = '1',
  int? branchId,
}) {
  return Chapter(
    id: id,
    index: index,
    volume: volume,
    number: number,
    name: null,
    branchId: branchId,
    branchesCount: 1,
    isPaid: false,
  );
}

void main() {
  test('api index keeps reading order when volume/number are non-monotonic', () {
    final ordered = sortedChapters([
      chapter(id: 3, index: 3, volume: '1', number: '34'),
      chapter(id: 1, index: 1, volume: '4', number: '33'),
      chapter(id: 2, index: 2, volume: '2', number: '33.5'),
    ]);
    expect(ordered.map((c) => c.id).toList(), [1, 2, 3]);
  });

  test('adjacent chapter finds next despite formatting differences', () {
    final chapters = sortedChapters([
      chapter(id: 1, index: 1, volume: '1', number: '1'),
      chapter(id: 2, index: 2, volume: '1', number: '2.0'),
      chapter(id: 3, index: 3, volume: '2', number: '3'),
    ]);
    final next = chapterAdjacentTo(
      chapters,
      volume: '01',
      number: '1',
      step: 1,
    );
    expect(next?.id, 2);
    final next2 = chapterAdjacentTo(
      chapters,
      volume: '1',
      number: '2',
      step: 1,
    );
    expect(next2?.id, 3);
    expect(
      chapterAdjacentTo(chapters, volume: '2', number: '3', step: 1),
      isNull,
    );
  });

  test('chapterMatches tolerates numeric formatting', () {
    final value = chapter(volume: '2', number: '33.5');
    expect(chapterMatches(value, volume: '2.0', number: '33,50'), isTrue);
    expect(chapterMatches(value, volume: '3', number: '33.5'), isFalse);
    expect(chapterMatches(value, id: 1), isTrue);
  });

  test('chapterAfter follows the ordered list, not numeric fields', () {
    final chapters = sortedChapters([
      chapter(id: 10, index: 1, volume: '9', number: '5'),
      chapter(id: 20, index: 2, volume: '1', number: '1'),
      chapter(id: 30, index: 3, volume: '1', number: '2'),
    ]);
    expect(chapterAfter(chapters, chapters[0])?.id, 20);
    expect(chapterAfter(chapters, chapters[2]), isNull);
  });
}
