// Finds book files in the library folders and keeps the database in step.
//
// 1. A background isolate walks the folders. It computes the partial MD5
//    only for files that are new or changed since the last scan.
// 2. The engine reads metadata and the cover of each new book, one at a
//    time, so that a book open for reading waits for at most one file.
// 3. Books whose file is gone are marked missing (their data is kept).
//
// Android document trees (folders from the system folder picker) are listed
// by the native code instead of the walk. A new or changed file there is
// copied to the app's temporary folder to read it.
//
// Book formats are always taken. Text and office documents are taken in the
// app's own folder (files that the owner opened or downloaded), and in the
// library folders only when the owner turned that on.
import 'dart:io';
import 'dart:isolate';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;

import '../data/database.dart';
import '../engine/cre_engine.dart';
import '../sync/partial_md5.dart';
import 'book_formats.dart';
import 'folder_access.dart';

class ScanProgress {
  const ScanProgress({this.running = false, this.done = 0, this.total = 0, this.added = 0});

  final bool running;
  final int done;
  final int total;
  final int added;
}

/// A file found by the folder walk.
class FoundFile {
  const FoundFile(this.path, this.size, this.modifiedMs, this.md5);

  final String path;
  final int size;
  final int modifiedMs;

  /// Null when the file is unchanged since the last scan.
  final String? md5;
}

final RegExp _separators = RegExp(r'[/\\]');

/// True when [size] and [modifiedMs] match [known] ([size, modifiedMs] from
/// the last scan). The database keeps whole seconds, so the times are
/// compared in seconds.
bool sameFileStat(List<int>? known, int size, int modifiedMs) =>
    known != null && known[0] == size && known[1] ~/ 1000 == modifiedMs ~/ 1000;

/// Walks [roots] and returns the book files. [known] maps a path to
/// [size, modifiedMs] from the last scan; matching files are not hashed.
/// Text and office documents are taken under [ownFolder], and everywhere
/// when [documents] is set. Runs in a background isolate.
List<FoundFile> walkLibrary(
  List<String> roots,
  Map<String, List<int>> known, {
  bool documents = false,
  String? ownFolder,
}) {
  final found = <FoundFile>[];
  final seen = <String>{};
  final stack = <(Directory, bool)>[
    for (final r in roots)
      if (Directory(r).existsSync()) (Directory(r), documents || r == ownFolder),
  ];
  while (stack.isNotEmpty) {
    final (dir, withDocuments) = stack.removeLast();
    List<FileSystemEntity> entries;
    try {
      entries = dir.listSync(followLinks: false);
    } on FileSystemException {
      continue;
    }
    for (final e in entries) {
      final name = e.path.split(_separators).last;
      if (name.startsWith('.')) continue;
      if (e is Directory) {
        // KOReader sidecar folders and Android app data hold no books.
        final parent = dir.path.split(_separators).last;
        if (name.endsWith('.sdr') || (parent == 'Android' && (name == 'data' || name == 'obb'))) continue;
        stack.add((e, withDocuments));
      } else if (e is File && isBookFile(e.path, documents: withDocuments) && seen.add(e.path)) {
        try {
          final stat = e.statSync();
          final mtime = stat.modified.millisecondsSinceEpoch;
          final unchanged = sameFileStat(known[e.path], stat.size, mtime);
          found.add(FoundFile(e.path, stat.size, mtime, unchanged ? null : partialMd5OfFileSync(e.path)));
        } on FileSystemException {
          continue;
        }
      }
    }
  }
  return found;
}

class LibraryScanner {
  LibraryScanner({
    required this.db,
    required this.engine,
    required this.storage,
    required this.coversDir,
    required this.internalBooksDir,
  });

  final AppDatabase db;
  final CreEngine engine;
  final FolderAccess storage;

  /// Folder of the cover images. A cover file has the name of its book id.
  final String coversDir;

  /// Folder where the app keeps books opened with the file picker.
  final String internalBooksDir;

  final ValueNotifier<ScanProgress> progress = ValueNotifier(const ScanProgress());
  Future<void>? _running;

  /// The cover image file of [book], or null when the book has none.
  ///
  /// The path is made from [coversDir] each time and not read from the
  /// database: iOS can move the app's data folder when the app is updated,
  /// so a full path saved before the update no longer points to the file.
  String? coverFileOf(Book book) => book.coverPath == null ? null : '$coversDir/${book.id}';

  /// End of the last completed scan (null: none in this run of the app).
  DateTime? lastScan;

  /// Scans [folders] (locations of the open library folders, and the app's
  /// own book folder). [documents] also takes text and office documents in
  /// [folders]. A second call while a scan runs returns the running scan.
  Future<void> scan(List<String> folders, {bool documents = false}) =>
      _running ??= _scan(folders, documents).whenComplete(() {
        _running = null;
        lastScan = DateTime.now();
      });

  /// Runs [walkLibrary] in a background isolate. A separate function, so
  /// that the closure sent to the isolate holds only these arguments.
  static Future<List<FoundFile>> _walk(List<String> roots, Map<String, List<int>> known, bool documents, String own) =>
      Isolate.run(() => walkLibrary(roots, known, documents: documents, ownFolder: own));

  /// True when the scan takes the file at [path].
  bool _takes(String path, bool documents) =>
      isBookFile(path, documents: documents || path.startsWith('$internalBooksDir/'));

  Future<void> _scan(List<String> folders, bool documents) async {
    progress.value = const ScanProgress(running: true);
    var added = 0;
    try {
      final books = await db.allBooks();
      final byPath = {for (final b in books) b.path: b};
      final known = <String, List<int>>{
        for (final b in books)
          if (b.fileSize != null && b.fileModified != null)
            b.path: [b.fileSize!, b.fileModified!.millisecondsSinceEpoch],
      };
      final trees = [for (final f in folders) if (isTreeLocation(f)) f];
      final roots = [for (final f in folders) if (!isTreeLocation(f)) f, internalBooksDir];
      final own = internalBooksDir;
      final suffixes = bookSuffixes(documents: documents);
      await storage.prepare(roots, suffixes);
      final found = await _walk(roots, known, documents, own);
      await Directory(coversDir).create(recursive: true);

      // Tree files: a file that is new or changed is hashed from a copy.
      final copies = <TreeFile>[];
      final unlisted = <String>{};
      final seenPaths = {for (final f in found) f.path};
      for (final t in trees) {
        List<TreeFile> files;
        try {
          files = await storage.listTree(t, suffixes);
        } on PlatformException {
          unlisted.add(t);
          continue;
        }
        for (final f in files) {
          if (!isBookFile(f.location, documents: documents) || !seenPaths.add(f.location)) continue;
          if (sameFileStat(known[f.location], f.size, f.modifiedMs)) {
            found.add(FoundFile(f.location, f.size, f.modifiedMs, null));
          } else {
            copies.add(f);
          }
        }
      }

      final seenIds = <String>{};
      final changed = <FoundFile>[];
      for (final f in found) {
        if (f.md5 == null) {
          seenIds.add(byPath[f.path]!.id);
        } else {
          seenIds.add(f.md5!);
          changed.add(f);
        }
      }
      var done = 0;
      final total = changed.length + copies.length;
      progress.value = ScanProgress(running: true, total: total);
      void step(bool isNew) {
        if (isNew) added++;
        done++;
        progress.value = ScanProgress(running: true, done: done, total: total, added: added);
      }

      for (final f in changed) {
        step(await _indexFile(f));
      }
      for (final f in copies) {
        var isNew = false;
        try {
          isNew = await storage.withCopy(f.location, (path) async {
            final md5 = await partialMd5OfFile(path);
            seenIds.add(md5);
            return _indexFile(FoundFile(f.location, f.size, f.modifiedMs, md5), readPath: path);
          });
        } on Exception {
          // The provider did not give the file (for example offline). The
          // next scan tries again.
        }
        step(isNew);
      }

      // Books not found in this scan: missing, unless the file is still
      // there (for example a book opened from outside the library folders).
      // A tree that could not be listed keeps its books as they are. A
      // document in a folder that the scan does not take (any more) is
      // hidden too, unless the owner has read it.
      bool present(Book b) {
        if (!isTreeLocation(b.path)) return File(b.path).existsSync();
        return unlisted.any((t) => isInFolder(b.path, t));
      }

      final gone = [
        for (final b in books)
          if (!seenIds.contains(b.id) &&
              !b.missing &&
              (!present(b) || (b.lastXPointer == null && !_takes(b.path, documents))))
            b.id,
      ];
      if (gone.isNotEmpty) await db.setMissing(gone, true);
      final back = [
        for (final b in books)
          if (seenIds.contains(b.id) && b.missing) b.id,
      ];
      if (back.isNotEmpty) await db.setMissing(back, false);
    } finally {
      progress.value = ScanProgress(added: added);
    }
  }

  /// Adds or updates one file. [readPath] is a copy of the file to read
  /// (a tree file). Returns true for a new book.
  Future<bool> _indexFile(FoundFile f, {String? readPath}) async {
    final id = f.md5!;
    final existing = await db.bookById(id);
    final stats = BooksCompanion(
      path: Value(f.path),
      fileSize: Value(f.size),
      fileModified: Value(DateTime.fromMillisecondsSinceEpoch(f.modifiedMs)),
      missing: const Value(false),
    );
    // A known book that moved or was touched: keep its metadata.
    if (existing != null && existing.fileSize != null) {
      await db.saveScannedBook(stats.copyWith(id: Value(id)));
      return false;
    }
    final coverPath = '$coversDir/$id';
    BookFileInfo? info;
    try {
      info = await engine.bookInfo(readPath ?? f.path, coverPath);
    } on EngineException {
      info = null;
    }
    if (info == null) return false;
    final fileName = fileNameOf(f.path);
    await db.saveScannedBook(
      stats.copyWith(
        id: Value(id),
        title: Value(info.title.isEmpty ? fileName : info.title),
        authors: Value(info.authors),
        format: Value(info.format),
        language: Value(info.language),
        series: Value(info.series),
        seriesNumber: Value(info.seriesNumber),
        description: Value(info.description),
        // Only the file name: see [coverFileOf].
        coverPath: Value(info.hasCover ? id : null),
      ),
    );
    return existing == null;
  }

  /// Indexes one file now (for example after a download). Returns false
  /// when the engine cannot read the file: it is then not in the library.
  Future<bool> addFile(String location) async {
    await Directory(coversDir).create(recursive: true);
    if (isTreeLocation(location)) {
      final st = await storage.stat(location);
      if (st == null) return false;
      final md5 = await storage.withCopy(location, (path) async {
        final md5 = await partialMd5OfFile(path);
        await _indexFile(FoundFile(location, st.size, st.modifiedMs, md5), readPath: path);
        return md5;
      });
      return await db.bookById(md5) != null;
    }
    final stat = await File(location).stat();
    final md5 = await partialMd5OfFile(location);
    await _indexFile(FoundFile(location, stat.size, stat.modified.millisecondsSinceEpoch, md5));
    return await db.bookById(md5) != null;
  }
}
