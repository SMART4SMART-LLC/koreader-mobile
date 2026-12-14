import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:epub_reader/data/database.dart';
import 'package:epub_reader/dict/dictionary_service.dart';
import 'package:epub_reader/engine/cre_engine.dart';
import 'package:epub_reader/library/folder_access.dart';
import 'package:epub_reader/library/library_scanner.dart';
import 'package:epub_reader/library/library_settings.dart';
import 'package:epub_reader/sync/partial_md5.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const String _tree = 'content://com.android.externalstorage.documents/tree/primary%3ABooks';

/// A document tree in a local folder: the native side of the storage
/// channel, as MainActivity.kt answers it.
class _FakeTree {
  _FakeTree(this.root);

  final Directory root;
  final List<MethodCall> calls = [];
  bool failList = false;

  String _rel(String location) => location.substring(_tree.length + 1);

  File _file(String location) => File('${root.path}/${_rel(location)}');

  Future<Object?> handle(MethodCall call) async {
    calls.add(call);
    final a = (call.arguments as Map?)?.cast<String, Object?>() ?? const {};
    switch (call.method) {
      case 'pickFolder':
        return {'location': _tree, 'label': 'Internal storage/Books'};
      case 'checkFolders':
        return [for (final _ in a['locations']! as List) true];
      case 'releaseFolder':
        return null;
      case 'listTree':
        if (failList) throw PlatformException(code: 'io', message: 'offline');
        final suffixes = (a['suffixes']! as List).cast<String>();
        return [
          for (final f in root.listSync(recursive: true).whereType<File>())
            if (suffixes.any((s) => f.path.toLowerCase().endsWith(s)))
              {
                'location': '$_tree/${f.path.substring(root.path.length + 1).replaceAll(r'\', '/')}',
                'size': f.lengthSync(),
                'modified': f.lastModifiedSync().millisecondsSinceEpoch,
              },
        ];
      case 'stat':
        final f = _file(a['location']! as String);
        if (!f.existsSync()) return null;
        return {'size': f.lengthSync(), 'modified': f.lastModifiedSync().millisecondsSinceEpoch};
      case 'copyToFile':
        final dest = File(a['path']! as String);
        await dest.parent.create(recursive: true);
        await _file(a['location']! as String).copy(dest.path);
        return null;
      case 'saveFile':
        final name = a['name']! as String;
        await File(a['source']! as String).copy('${root.path}/$name');
        return '${a['folder']}/$name';
      case 'delete':
        await _file(a['location']! as String).delete();
        return true;
    }
    throw MissingPluginException(call.method);
  }

  int count(String method) => calls.where((c) => c.method == method).length;
}

/// Engine stand-in: book information from the file name.
class _FakeEngine implements CreEngine {
  final List<String> read = [];

  /// The books have a cover image.
  bool covers = false;

  @override
  Future<BookFileInfo?> bookInfo(String path, String coverOut) async {
    read.add(path);
    return BookFileInfo(
      title: path.split('/').last,
      authors: 'A',
      language: 'en',
      series: '',
      seriesNumber: 0,
      description: '',
      format: 'EPUB',
      hasCover: covers,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('epub_reader/storage-test');
  late Directory temp;
  late _FakeTree tree;
  late FolderAccess access;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('folder_access_test');
    final root = Directory('${temp.path}/tree')..createSync();
    tree = _FakeTree(root);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, tree.handle);
    access = FolderAccess(cacheDir: '${temp.path}/cache', tempDir: '${temp.path}/tmp', channel: channel, picker: true);
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    await temp.delete(recursive: true);
  });

  Future<File> put(String rel, String text) async {
    final f = File('${tree.root.path}/$rel');
    await f.parent.create(recursive: true);
    return f.writeAsString(text);
  }

  group('locations', () {
    test('tree locations end with the file name', () {
      const loc = '$_tree/Sci-Fi/Dune (2).fb2.zip';
      expect(isTreeLocation(loc), isTrue);
      expect(isTreeLocation('/storage/emulated/0/Books/a.epub'), isFalse);
      expect(treeOf(loc), _tree);
      expect(treeOf('/a/b'), isNull);
      expect(fileNameOf(loc), 'Dune (2).fb2.zip');
      expect(isInFolder(loc, _tree), isTrue);
      expect(isInFolder('${_tree}2/a.epub', _tree), isFalse);
      expect(FolderAccess.describe(loc, const [LibraryFolder(_tree, label: 'Internal storage/Books')]),
          'Internal storage/Books/Sci-Fi/Dune (2).fb2.zip');
      expect(FolderAccess.describe('/x/a.epub', const []), '/x/a.epub');
    });

    test('file times compare in whole seconds (as the database keeps them)', () {
      expect(sameFileStat(const [10, 5000], 10, 5999), isTrue);
      expect(sameFileStat(const [10, 5000], 10, 6000), isFalse);
      expect(sameFileStat(const [10, 5000], 11, 5000), isFalse);
      expect(sameFileStat(null, 10, 5000), isFalse);
    });

    test('saved folders: older versions saved paths only', () {
      final s = LibrarySettings.decode(
        '{"folders":["/storage/emulated/0/Books",""],"downloadFolder":"/storage/emulated/0/Books"}',
      );
      expect(s.folders.map((f) => f.location), ['/storage/emulated/0/Books']);
      expect(s.folders.single.label, '/storage/emulated/0/Books');
      expect(s.effectiveDownloadFolder, '/storage/emulated/0/Books');
      const f = LibraryFolder('/a', label: 'Books', bookmark: 'Ym0=');
      final back = LibrarySettings.decode(LibrarySettings(folders: const [f]).encode()).folders.single;
      expect([back.location, back.label, back.bookmark], ['/a', 'Books', 'Ym0=']);
      expect(DictSettings.decode('{"folders":["/d"]}').folders.single.location, '/d');
      expect(DictSettings.decode(const DictSettings(folders: [f]).encode()).folders.single.bookmark, 'Ym0=');
    });
  });

  group('folder access', () {
    test('a picked folder is open until it is released', () async {
      final f = (await access.pick())!;
      expect(f.label, 'Internal storage/Books');
      expect(access.isOpen(f), isTrue);
      await access.release(f, [f]);
      expect(access.isOpen(f), isTrue, reason: 'still used by another list');
      await access.release(f, const []);
      expect(access.isOpen(f), isFalse);
      expect(tree.count('releaseFolder'), 1);
    });

    test('the engine reads a cached copy that follows the file', () async {
      final f = await put('a.epub', 'one');
      final p1 = await access.readablePath('$_tree/a.epub');
      expect(p1, endsWith('/a.epub'));
      expect(await File(p1).readAsString(), 'one');
      await access.readablePath('$_tree/a.epub');
      expect(tree.count('copyToFile'), 1, reason: 'unchanged file: the copy is used again');
      await f.writeAsString('two!');
      final p2 = await access.readablePath('$_tree/a.epub');
      expect(await File(p2).readAsString(), 'two!');
      expect(tree.count('copyToFile'), 2);
      for (final n in ['b', 'c', 'd']) {
        await put('$n.epub', n);
        await access.readablePath('$_tree/$n.epub');
      }
      final kept = Directory('${temp.path}/cache').listSync().whereType<Directory>().length;
      expect(kept, 3);
    });

    test('a temporary copy is gone after the read', () async {
      await put('x.fb2', 'text');
      String? seen;
      final r = await access.withCopy('$_tree/x.fb2', (path) async {
        seen = path;
        return File(path).readAsString();
      });
      expect(r, 'text');
      expect(seen, endsWith('/x.fb2'));
      expect(File(seen!).existsSync(), isFalse);
    });

    test('a save into a tree goes through the native side with the book format', () async {
      final src = File('${temp.path}/dl.fb2.zip')..writeAsStringSync('z');
      final loc = await access.save(_tree, 'Dl.fb2.zip', src.path);
      expect(loc, '$_tree/Dl.fb2.zip');
      final call = tree.calls.lastWhere((c) => c.method == 'saveFile');
      expect((call.arguments as Map)['extension'], '.fb2.zip');
      expect(await access.exists(loc), isTrue);
      await access.delete(loc);
      expect(await access.exists(loc), isFalse);
    });
  });

  group('scan of a document tree', () {
    late AppDatabase db;
    late _FakeEngine engine;
    late LibraryScanner scanner;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      engine = _FakeEngine();
      final own = Directory('${temp.path}/own')..createSync();
      scanner = LibraryScanner(
        db: db,
        engine: engine,
        storage: access,
        coversDir: '${temp.path}/covers',
        internalBooksDir: own.path,
      );
    });

    tearDown(() => db.close());

    test('new books come in from a copy; a moved book keeps its data', () async {
      await put('Sci-Fi/Dune.epub', 'dune');
      await put('notes.pdf', 'not a book');
      await scanner.scan([_tree]);
      final books = await db.allBooks();
      expect(books.map((b) => b.path), ['$_tree/Sci-Fi/Dune.epub']);
      expect(engine.read.single, endsWith('/Dune.epub'));
      expect(File(engine.read.single).existsSync(), isFalse, reason: 'the copy is deleted');
      final id = books.single.id;
      await db.savePosition(id, '/body/p[3]', 0.4);

      // Moved inside the tree: same content, new location.
      await File('${tree.root.path}/Sci-Fi/Dune.epub').rename('${tree.root.path}/Dune.epub');
      await scanner.scan([_tree]);
      final moved = (await db.bookById(id))!;
      expect(moved.path, '$_tree/Dune.epub');
      expect(moved.lastXPointer, '/body/p[3]');
      expect(engine.read, hasLength(1), reason: 'a known book is not read again');

      // Unchanged: no copy at all.
      final copies = tree.count('copyToFile');
      await scanner.scan([_tree]);
      expect(tree.count('copyToFile'), copies);
    });

    test('a tree that cannot be listed keeps its books; a deleted file is missing', () async {
      await put('a.epub', 'a');
      await put('b.epub', 'b');
      await scanner.scan([_tree]);
      expect((await db.allBooks()).where((b) => !b.missing), hasLength(2));

      tree.failList = true;
      await scanner.scan([_tree]);
      expect((await db.allBooks()).where((b) => !b.missing), hasLength(2));

      tree.failList = false;
      await File('${tree.root.path}/b.epub').delete();
      await scanner.scan([_tree]);
      final b = (await db.allBooks()).firstWhere((b) => b.path.endsWith('/b.epub'));
      expect(b.missing, isTrue);

      // A folder that is not scanned any more: its books are missing.
      await scanner.scan(const []);
      expect((await db.allBooks()).every((b) => b.missing), isTrue);
    });

    test('a download into a tree is indexed through a copy', () async {
      final f = await put('new.epub', 'fresh');
      expect(await scanner.addFile('$_tree/new.epub'), isTrue);
      final b = (await db.allBooks()).single;
      expect(b.id, await partialMd5OfFile(f.path));
      expect(b.path, '$_tree/new.epub');
      expect(b.fileSize, 5);
    });

    test('a cover is found in the covers folder of this install', () async {
      engine.covers = true;
      await put('new.epub', 'fresh');
      expect(await scanner.addFile('$_tree/new.epub'), isTrue);
      var b = (await db.allBooks()).single;
      expect(b.coverPath, b.id, reason: 'only the file name is saved');
      expect(scanner.coverFileOf(b), '${temp.path}/covers/${b.id}');
      // A row from an older version holds the full path of an earlier
      // install (iOS moves the app's data folder on an update).
      await db.saveScannedBook(BooksCompanion(id: Value(b.id), coverPath: Value('/old/install/covers/${b.id}')));
      b = (await db.allBooks()).single;
      expect(scanner.coverFileOf(b), '${temp.path}/covers/${b.id}');
      await db.saveScannedBook(BooksCompanion(id: Value(b.id), coverPath: const Value(null)));
      expect(scanner.coverFileOf((await db.allBooks()).single), isNull);
    });
  });
}
