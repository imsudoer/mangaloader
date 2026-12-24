import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mangaloader/providers/library_provider.dart';
import 'package:mangaloader/src/rust/api/models.dart';

LibraryEntry entry(int id) => LibraryEntry(
      mangaId: id,
      slugUrl: 'slug-$id',
      name: 'Name $id',
      rusName: 'Название $id',
      coverUrl: 'https://example.com/$id.jpg',
      listType: ListType.reading,
      addedAt: '2026-01-01',
      unreadCount: 0,
      ratingAverage: '7.0',
      totalChapters: 10,
      readChapters: 5,
    );

void main() {
  test('refresh keeps previous data while a request is in flight', () async {
    final completers = <Completer<List<LibraryEntry>>>[];
    final notifier = LibraryNotifier(loader: () {
      final completer = Completer<List<LibraryEntry>>();
      completers.add(completer);
      return completer.future;
    });

    final first = notifier.loadAll();
    expect(notifier.state, isA<AsyncLoading<List<LibraryEntry>>>());
    completers[0].complete([entry(1)]);
    await first;
    expect(notifier.state.value?.single.mangaId, 1);

    final second = notifier.loadAll();
    expect(notifier.state, isA<AsyncData<List<LibraryEntry>>>());
    expect(notifier.state.value?.single.mangaId, 1);
    completers[1].complete([entry(2)]);
    await second;
    expect(notifier.state.value?.single.mangaId, 2);
  });

  test('stale request does not overwrite a newer response', () async {
    final completers = <Completer<List<LibraryEntry>>>[];
    final notifier = LibraryNotifier(loader: () {
      final completer = Completer<List<LibraryEntry>>();
      completers.add(completer);
      return completer.future;
    });

    final older = notifier.loadAll();
    final newer = notifier.loadAll();
    completers[1].complete([entry(2)]);
    await newer;
    completers[0].complete([entry(1)]);
    await older;
    expect(notifier.state.value?.single.mangaId, 2);
  });

  test('failed refresh keeps previous data, failed initial load reports error',
      () async {
    var shouldFail = true;
    final notifier = LibraryNotifier(loader: () async {
      if (shouldFail) throw StateError('storage unavailable');
      return [entry(1)];
    });

    await notifier.loadAll();
    expect(notifier.state, isA<AsyncError<List<LibraryEntry>>>());

    shouldFail = false;
    await notifier.loadAll();
    expect(notifier.state.value?.single.mangaId, 1);

    shouldFail = true;
    await notifier.loadAll();
    expect(notifier.state, isA<AsyncData<List<LibraryEntry>>>());
    expect(notifier.state.value?.single.mangaId, 1);
  });
}
