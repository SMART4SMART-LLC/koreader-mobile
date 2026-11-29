import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:drift/native.dart';
import 'package:epub_reader/data/database.dart';
import 'package:epub_reader/dict/dict_catalog.dart';
import 'package:epub_reader/dict/dict_download.dart';
import 'package:epub_reader/dict/dictionary_service.dart';
import 'package:epub_reader/library/folder_access.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List _fixture(String name) => File('test/fixtures/dict/$name').readAsBytesSync();

/// The files of the test dictionary "Test A" under [prefix].
Archive _dictArchive(String prefix, {Map<String, List<int>> more = const {}}) {
  final a = Archive();
  for (final ext in ['ifo', 'idx', 'dict.dz', 'syn']) {
    a.addFile(ArchiveFile.bytes('${prefix}dict_a.$ext', _fixture('dict_a.$ext')));
  }
  more.forEach((name, bytes) => a.addFile(ArchiveFile.bytes(name, Uint8List.fromList(bytes))));
  return a;
}

Uint8List _tar(Archive a) => TarEncoder().encodeBytes(a);

void main() {
  late HttpServer server;
  late Directory tmp;
  late Map<String, Uint8List> files;
  late DictDownloader downloader;
  // Server behavior for one test.
  var sendLength = true;
  Duration? stallAfterFirstPart;

  String url(String name) => 'http://127.0.0.1:${server.port}/files/$name';
  CatalogEntry entry(String name, {String title = 'Test A'}) =>
      CatalogEntry(name: title, langIn: 'eng', langOut: 'eng', url: url(name));

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('dict_download_test');
    files = {};
    sendLength = true;
    stallAfterFirstPart = null;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final res = req.response;
      try {
        final name = req.uri.pathSegments.last;
        if (req.uri.pathSegments.first == 'redirect') {
          await res.redirect(Uri.parse(url(name)), status: HttpStatus.found);
          return;
        }
        final bytes = files[name];
        if (bytes == null) {
          res.statusCode = 404;
          await res.close();
          return;
        }
        if (sendLength) res.contentLength = bytes.length;
        if (req.method == 'HEAD') {
          await res.close();
          return;
        }
        final stall = stallAfterFirstPart;
        if (stall != null) {
          res.add(Uint8List.sublistView(bytes, 0, bytes.length ~/ 2));
          await res.flush();
          await Future<void>.delayed(stall);
          res.add(Uint8List.sublistView(bytes, bytes.length ~/ 2));
        } else {
          res.add(bytes);
        }
        await res.close();
      } catch (_) {
        // The client closed the connection (cancel test).
      }
    });
    downloader = DictDownloader(
      dictionariesDir: '${tmp.path}/dictionaries',
      tempDir: '${tmp.path}/temp',
      idleTimeout: const Duration(seconds: 5),
    );
  });

  tearDown(() async {
    await server.close(force: true);
    // On Windows a file stays locked for a moment after the lookup process
    // that had it open is stopped.
    for (var i = 0; ; i++) {
      try {
        tmp.deleteSync(recursive: true);
        break;
      } on FileSystemException {
        if (i == 20) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  });

  List<String> listed(String dir) {
    final d = Directory(dir);
    if (!d.existsSync()) return [];
    return [
      for (final e in d.listSync(recursive: true, followLinks: false))
        if (e is File) e.path.substring(d.path.length + 1).replaceAll('\\', '/'),
    ]..sort();
  }

  /// Nothing of an interrupted download is left.
  void expectClean() {
    expect(listed('${tmp.path}/temp'), isEmpty);
    final top = Directory('${tmp.path}/dictionaries');
    if (top.existsSync()) {
      expect(top.listSync().where((e) => e.uri.pathSegments.where((s) => s.isNotEmpty).last.startsWith('.')), isEmpty);
    }
  }

  group('archive types and layouts', () {
    final packers = <String, Uint8List Function(Archive)>{
      'a.tar.gz': (a) => GZipEncoder().encodeBytes(_tar(a)),
      'a.tar.zst': (a) => ZstdEncoder().encodeBytes(_tar(a)),
      'a.tar.bz2': (a) => BZip2Encoder().encodeBytes(_tar(a)),
      'a.zip': (a) => ZipEncoder().encodeBytes(a),
    };
    for (final name in packers.keys) {
      test('$name with a root folder', () async {
        files[name] = packers[name]!(
          _dictArchive(
            'Some Root/',
            more: {
              'Some Root/res/pic.png': [1, 2, 3],
            },
          ),
        );
        final e = entry(name);
        expect(downloader.isInstalled(e), isFalse);
        final folder = await downloader.install(e);
        expect(folder, '${tmp.path}/dictionaries/Test A (eng-eng)');
        expect(listed(folder), ['dict_a.dict.dz', 'dict_a.idx', 'dict_a.ifo', 'dict_a.syn', 'res/pic.png']);
        expect(File('$folder/dict_a.ifo').readAsBytesSync(), _fixture('dict_a.ifo'));
        expect(downloader.isInstalled(e), isTrue);
        expectClean();
      });

      test('$name without a root folder', () async {
        files[name] = packers[name]!(_dictArchive(''));
        final folder = await downloader.install(entry(name));
        expect(listed(folder), ['dict_a.dict.dz', 'dict_a.idx', 'dict_a.ifo', 'dict_a.syn']);
        expectClean();
      });
    }

    test('the type comes from the content when the address has no known ending', () async {
      files['download'] = ZstdEncoder().encodeBytes(_tar(_dictArchive('')));
      final folder = await downloader.install(entry('download'));
      expect(listed(folder), contains('dict_a.ifo'));
    });
  });

  test('size request: with a size, without a size, after a redirect, for a missing file', () async {
    files['a.zip'] = ZipEncoder().encodeBytes(_dictArchive(''));
    expect(await downloader.fetchSize(entry('a.zip')), files['a.zip']!.length);
    final redirected = CatalogEntry(
      name: 'R',
      langIn: 'eng',
      langOut: 'eng',
      url: 'http://127.0.0.1:${server.port}/redirect/a.zip',
    );
    expect(await downloader.fetchSize(redirected), files['a.zip']!.length);
    sendLength = false;
    expect(await downloader.fetchSize(entry('a.zip')), isNull);
    expect(await downloader.fetchSize(entry('missing.zip')), isNull);
  });

  test('no server: a message for the user', () async {
    final port = server.port;
    await server.close(force: true);
    final gone = CatalogEntry(name: 'G', langIn: 'eng', langOut: 'eng', url: 'http://127.0.0.1:$port/files/a.zip');
    await expectLater(downloader.fetchSize(gone), throwsA(isA<DictDownloadException>()));
    await expectLater(downloader.install(gone), throwsA(isA<DictDownloadException>()));
    expectClean();
  });

  test('download after a redirect, with progress', () async {
    files['a.zip'] = ZipEncoder().encodeBytes(_dictArchive('root/'));
    final progress = <(int, int?)>[];
    var extract = 0;
    final e = CatalogEntry(
      name: 'R',
      langIn: 'eng',
      langOut: 'deu',
      url: 'http://127.0.0.1:${server.port}/redirect/a.zip',
    );
    final folder = await downloader.install(e, onProgress: (r, t) => progress.add((r, t)), onExtract: () => extract++);
    expect(folder, endsWith('/R (eng-deu)'));
    expect(progress.last, (files['a.zip']!.length, files['a.zip']!.length));
    expect(extract, 1);
  });

  test('a new download replaces the old copy', () async {
    files['a.zip'] = ZipEncoder().encodeBytes(_dictArchive('', more: {'old.txt': utf8.encode('old')}));
    final folder = await downloader.install(entry('a.zip'));
    expect(listed(folder), contains('old.txt'));
    files['a.zip'] = ZipEncoder().encodeBytes(_dictArchive('', more: {'new.txt': utf8.encode('new')}));
    await downloader.install(entry('a.zip'));
    expect(listed(folder), ['dict_a.dict.dz', 'dict_a.idx', 'dict_a.ifo', 'dict_a.syn', 'new.txt']);
    expectClean();
  });

  group('failures keep the old copy and leave no files', () {
    setUp(() async {
      files['good.zip'] = ZipEncoder().encodeBytes(_dictArchive('', more: {'old.txt': utf8.encode('old')}));
      await downloader.install(entry('good.zip'));
    });

    Future<void> expectFails(String name, {String? message}) async {
      DictDownloadException? error;
      try {
        await downloader.install(entry(name));
      } on DictDownloadException catch (e) {
        error = e;
      }
      expect(error, isNotNull, reason: name);
      if (message != null) expect(error!.message, contains(message));
      expect(listed('${tmp.path}/dictionaries/Test A (eng-eng)'), contains('old.txt'));
      expectClean();
    }

    test('missing file', () => expectFails('missing.zip', message: 'HTTP 404'));

    test('not an archive', () async {
      files['bad.zip'] = Uint8List.fromList(utf8.encode('<html>Not found</html>' * 50));
      await expectFails('bad.zip', message: 'damaged');
    });

    test('archive cut short', () async {
      final whole = GZipEncoder().encodeBytes(_tar(_dictArchive('')));
      files['cut.tar.gz'] = Uint8List.sublistView(whole, 0, whole.length ~/ 2);
      await expectFails('cut.tar.gz', message: 'damaged');
    });

    test('archive without a dictionary', () async {
      final a = Archive()..addFile(ArchiveFile.bytes('readme.txt', utf8.encode('hello')));
      files['empty.zip'] = ZipEncoder().encodeBytes(a);
      await expectFails('empty.zip', message: 'damaged');
    });
  });

  test('entries that point outside the folder are not written', () async {
    for (final name in ['evil.tar.gz', 'evil.zip']) {
      final a = _dictArchive('', more: {'../outside.ifo': utf8.encode('x'), '../../far.txt': utf8.encode('y')});
      files[name] = name.endsWith('.zip') ? ZipEncoder().encodeBytes(a) : GZipEncoder().encodeBytes(_tar(a));
      final folder = await downloader.install(entry(name));
      expect(listed(folder), ['dict_a.dict.dz', 'dict_a.idx', 'dict_a.ifo', 'dict_a.syn'], reason: name);
      expect(listed(tmp.path).where((p) => p.contains('outside') || p.contains('far')), isEmpty, reason: name);
      expect(File('${tmp.parent.path}/far.txt').existsSync(), isFalse);
    }
  });

  test('cancel stops the download and leaves no files', () async {
    files['a.zip'] = ZipEncoder().encodeBytes(_dictArchive(''));
    stallAfterFirstPart = const Duration(seconds: 3);
    final cancel = DownloadCancel();
    final started = Completer<void>();
    final future = downloader.install(
      entry('a.zip'),
      cancel: cancel,
      onProgress: (r, t) {
        if (!started.isCompleted) started.complete();
      },
    );
    await started.future;
    final sw = Stopwatch()..start();
    cancel.cancel();
    await expectLater(future, throwsA(isA<DictDownloadCancelled>()));
    expect(sw.elapsed, lessThan(const Duration(seconds: 2)));
    expect(downloader.isInstalled(entry('a.zip')), isFalse);
    expectClean();
  });

  test('a server that stops sending is a failure', () async {
    files['a.zip'] = ZipEncoder().encodeBytes(_dictArchive(''));
    final short = DictDownloader(
      dictionariesDir: '${tmp.path}/dictionaries',
      tempDir: '${tmp.path}/temp',
      idleTimeout: const Duration(milliseconds: 300),
    );
    stallAfterFirstPart = const Duration(seconds: 2);
    await expectLater(
      short.install(entry('a.zip')),
      throwsA(isA<DictDownloadException>().having((e) => e.message, 'message', contains('in time'))),
    );
    expectClean();
  });

  test('clean up removes what an interrupted download left', () async {
    Directory('${tmp.path}/dictionaries/.tmp-1/x').createSync(recursive: true);
    Directory('${tmp.path}/dictionaries/.tmp-1.old').createSync(recursive: true);
    Directory('${tmp.path}/dictionaries/Keep').createSync(recursive: true);
    Directory('${tmp.path}/temp').createSync(recursive: true);
    File('${tmp.path}/temp/dict-download-1.zip').writeAsStringSync('x');
    File('${tmp.path}/temp/other.txt').writeAsStringSync('x');
    await downloader.cleanUp();
    expect(
      Directory('${tmp.path}/dictionaries').listSync().map((e) => e.uri.pathSegments.lastWhere((s) => s.isNotEmpty)),
      ['Keep'],
    );
    expect(listed('${tmp.path}/temp'), ['other.txt']);
  });

  group('dictionary service', () {
    late AppDatabase db;
    late DictionaryService service;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      service = DictionaryService(
        db: db,
        settings: ValueNotifier(const DictSettings()),
        downloadsDir: '${tmp.path}/dictionaries',
        downloader: downloader,
      );
      files['a.zip'] = ZipEncoder().encodeBytes(
        _dictArchive(
          'root/',
          more: {
            'root/dict_a.css': utf8.encode('b { color: red }'),
            'root/res/p.png': [1],
          },
        ),
      );
    });

    tearDown(() async {
      await service.dispose();
      await db.close();
    });

    test('a downloaded dictionary is found, has a key without the app path, and gives results', () async {
      await service.install(entry('a.zip'));
      final info = service.dictionaries.value.single;
      expect(info.name, 'Test A');
      expect(service.isDownloaded(info), isTrue);
      expect(service.keyOf(info), 'app:Test A (eng-eng)/dict_a.ifo');
      final results = await service.lookup('apple');
      expect(results.single.text, 'A round fruit of a tree of the rose family.');
      expect(results.single.html, isNull);
    });

    test('order and state use the key, so they stay when the app folder moves', () async {
      await service.install(entry('a.zip'));
      final key = service.keyOf(service.dictionaries.value.single);
      await service.updateSettings(DictSettings(order: [key], disabled: {key}));
      expect(await service.lookup('apple'), isEmpty);

      // The same files in another place, as after an update on iOS.
      Directory('${tmp.path}/dictionaries').renameSync('${tmp.path}/moved');
      final moved = DictionaryService(
        db: db,
        settings: ValueNotifier(DictSettings.decode(await db.readPref('dict_settings'))),
        downloadsDir: '${tmp.path}/moved',
      );
      await moved.refresh();
      expect(moved.keyOf(moved.dictionaries.value.single), key);
      expect(await moved.lookup('apple'), isEmpty);
    });

    test('a dictionary in a folder of the user keeps its path as the key and cannot be deleted', () async {
      final user = DictionaryService(
        db: db,
        settings: ValueNotifier(const DictSettings(folders: [LibraryFolder('test/fixtures/dict')])),
        downloadsDir: '${tmp.path}/dictionaries',
        downloader: downloader,
      );
      await user.refresh();
      final a = user.dictionaries.value.firstWhere((d) => d.name == 'Test A');
      expect(user.isDownloaded(a), isFalse);
      expect(user.keyOf(a), a.ifoPath);
      await user.deleteDownloaded(a);
      expect(File(a.ifoPath).existsSync(), isTrue);
    });

    test('delete removes the folder and the stored order and state', () async {
      await service.install(entry('a.zip'));
      final info = service.dictionaries.value.single;
      final key = service.keyOf(info);
      await service.updateSettings(DictSettings(order: [key, '/other/b.ifo'], disabled: {key, '/other/c.ifo'}));
      await service.lookup('apple');
      await service.deleteDownloaded(info);
      expect(service.dictionaries.value, isEmpty);
      expect(Directory('${tmp.path}/dictionaries/Test A (eng-eng)').existsSync(), isFalse);
      expect(service.settings.value.order, ['/other/b.ifo']);
      expect(service.settings.value.disabled, {'/other/c.ifo'});
      expect(DictSettings.decode(await db.readPref('dict_settings')).order, ['/other/b.ifo']);
    });

    test('work folders of a download are not read as dictionaries', () async {
      await service.install(entry('a.zip'));
      final work = Directory('${tmp.path}/dictionaries/.tmp-9')..createSync();
      File('${work.path}/x.ifo').writeAsBytesSync(_fixture('dict_b.ifo'));
      await service.refresh();
      expect(service.dictionaries.value.map((d) => d.name), ['Test A']);
    });
  });
}
