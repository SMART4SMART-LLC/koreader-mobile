import 'dart:io';

import 'package:drift/drift.dart' show Variable;
import 'package:drift/native.dart';
import 'package:epub_reader/data/database.dart';
import 'package:epub_reader/data/own_books_path.dart';
import 'package:epub_reader/reader/last_book.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory root;
  // The books folder of an earlier install (gone) and of this install.
  late String old;
  late String now;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('own_books');
    old = '${root.path}/Containers/Data/Application/1111-AAAA/Documents/books';
    now = '${root.path}/Containers/Data/Application/2222-BBBB/Documents/books';
    await File('$now/a.epub').create(recursive: true);
    OwnBooksPath.dir = now;
  });
  tearDown(() async {
    OwnBooksPath.dir = null;
    await root.delete(recursive: true);
  });

  test('a book in the books folder is saved by its name', () {
    expect(OwnBooksPath.toStored('$now/a.epub'), 'app-books:a.epub');
    expect(OwnBooksPath.toStored('$now/sub/b.fb2'), 'app-books:sub/b.fb2');
    expect(OwnBooksPath.fromStored('app-books:sub/b.fb2'), '$now/sub/b.fb2');
  });

  test('other locations stay as they are', () {
    const picked = '/private/var/mobile/Library/Mobile Documents/com~apple~CloudDocs/Books/c.epub';
    const tree = 'content://com.android.externalstorage.documents/tree/primary%3ABooks/d.epub';
    for (final p in [picked, tree, '${now}x/e.epub']) {
      expect(OwnBooksPath.toStored(p), p);
      expect(OwnBooksPath.fromStored(p), p);
      expect(OwnBooksPath.moved(p), isNull);
    }
  });

  test('a full path of an earlier install moves to the current books folder', () {
    expect(OwnBooksPath.moved('$old/a.epub'), '$now/a.epub');
    expect(OwnBooksPath.moved('$now/a.epub'), isNull, reason: 'this install');
    expect(OwnBooksPath.moved('$old/gone.epub'), isNull, reason: 'no such file now');
  });

  test('a picked books folder of another app stays as it is', () async {
    final other = '${root.path}/Containers/Data/Application/3333-CCCC/Documents/books';
    await File('$other/a.epub').create(recursive: true);
    expect(OwnBooksPath.moved('$other/a.epub'), isNull);
  });

  test('no books folder set: values stay as they are', () {
    OwnBooksPath.dir = null;
    expect(OwnBooksPath.toStored('$now/a.epub'), '$now/a.epub');
    expect(OwnBooksPath.fromStored('app-books:a.epub'), 'app-books:a.epub');
    expect(OwnBooksPath.moved('$old/a.epub'), isNull);
  });

  test('the database saves the short form and gives the full path', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.upsertBook(id: 'b1', path: '$now/a.epub', title: 'A', authors: '', format: 'EPUB', language: 'en');
    Future<String> raw(String id) async =>
        (await db.customSelect('SELECT path FROM books WHERE id = ?', variables: [Variable(id)]).getSingle())
            .read<String>('path');
    expect(await raw('b1'), 'app-books:a.epub');
    expect((await db.bookById('b1'))!.path, '$now/a.epub');
  });

  test('at start, full paths of older versions get the short form', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    OwnBooksPath.dir = null; // Rows as an older version wrote them.
    const picked = '/somewhere/picked/c.epub';
    await db.upsertBook(id: 'b1', path: '$old/a.epub', title: 'A', authors: '', format: 'EPUB', language: 'en');
    await db.upsertBook(id: 'b2', path: '$now/a.epub', title: 'A2', authors: '', format: 'EPUB', language: 'en');
    await db.upsertBook(id: 'b3', path: picked, title: 'C', authors: '', format: 'EPUB', language: 'en');
    await db.upsertBook(id: 'b4', path: '$old/gone.epub', title: 'G', authors: '', format: 'EPUB', language: 'en');
    OwnBooksPath.dir = now;
    await db.shortenOwnBookPaths();
    final raw = {
      for (final r in await db.customSelect('SELECT id, path FROM books').get())
        r.read<String>('id'): r.read<String>('path'),
    };
    expect(raw, {'b1': 'app-books:a.epub', 'b2': 'app-books:a.epub', 'b3': picked, 'b4': '$old/gone.epub'});
    expect((await db.bookById('b1'))!.path, '$now/a.epub');
  });

  test('the last open book in the books folder opens again after an update', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await LastOpenBook(db).opened('$now/a.epub');
    expect(await db.readPref(LastOpenBook.prefKey), 'app-books:a.epub');
    expect(await LastOpenBook(db).take(), '$now/a.epub');
    // Saved by an older version in an earlier install.
    await db.writePref(LastOpenBook.prefKey, '$old/a.epub');
    expect(await LastOpenBook(db).take(), '$now/a.epub');
  });
}
