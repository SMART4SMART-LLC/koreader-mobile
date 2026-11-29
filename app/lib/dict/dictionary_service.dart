// Dictionaries: discovery in folders, order and enable state, and lookups
// in a background isolate (indexes of big dictionaries take time to load).
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart' show md5;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;

import '../data/database.dart';
import '../library/folder_access.dart';
import '../reader/power.dart';
import 'dict_catalog.dart';
import 'dict_download.dart';
import 'stardict.dart';

class DictSettings {
  const DictSettings({this.folders = const [], this.order = const [], this.disabled = const {}});

  final List<LibraryFolder> folders;

  /// Dictionary keys in the user's order. Dictionaries not listed come
  /// after. A key is the .ifo path, or "app:" and the path in the app's
  /// dictionaries folder for a downloaded dictionary (see
  /// [DictionaryService.keyOf]).
  final List<String> order;

  /// Keys of the dictionaries that are switched off.
  final Set<String> disabled;

  DictSettings copyWith({List<LibraryFolder>? folders, List<String>? order, Set<String>? disabled}) =>
      DictSettings(folders: folders ?? this.folders, order: order ?? this.order, disabled: disabled ?? this.disabled);

  String encode() => jsonEncode({
    'folders': [for (final f in folders) f.toJson()],
    'order': order,
    'disabled': disabled.toList(),
  });

  static DictSettings decode(String? text) {
    if (text == null) return const DictSettings();
    try {
      final j = jsonDecode(text) as Map<String, dynamic>;
      return DictSettings(
        folders: LibraryFolder.listFromJson(j['folders']),
        order: (j['order'] as List?)?.whereType<String>().toList() ?? const [],
        disabled: (j['disabled'] as List?)?.whereType<String>().toSet() ?? const {},
      );
    } catch (_) {
      return const DictSettings();
    }
  }
}

class DictResult {
  const DictResult({
    required this.dictionary,
    required this.word,
    required this.text,
    this.html,
    this.css,
    this.resDir,
  });

  final String dictionary;
  final String word;

  /// The article as plain text.
  final String text;

  /// The article as HTML, when the dictionary has HTML articles.
  final String? html;

  /// The style sheet of the dictionary: the .css file with the name of the
  /// .ifo file (the KOReader rule).
  final String? css;

  /// The "res" folder of the dictionary (images), when it exists.
  final String? resDir;
}

/// Articles larger than this are shown as plain text.
const int kMaxHtmlArticleChars = 500 * 1024;

/// The forms of a selected word to look up: without surrounding
/// punctuation, as is, lower case, and capitalized.
List<String> lookupVariants(String selection) {
  final w = selection
      .trim()
      .replaceAll(RegExp(r"^[\p{P}\p{S}\s]+|[\p{P}\p{S}\s]+$", unicode: true), '')
      .replaceAll(RegExp(r'\s+'), ' ');
  if (w.isEmpty) return const [];
  final lower = w.toLowerCase();
  final cap = lower.isEmpty ? lower : lower[0].toUpperCase() + lower.substring(1);
  return {w, lower, cap}.toList();
}

/// Finds .ifo files under [folders] (runs in a background isolate).
List<String> findIfoFiles(List<String> folders) {
  final out = <String>[];
  for (final f in folders) {
    final d = Directory(f);
    if (!d.existsSync()) continue;
    try {
      for (final e in d.listSync(recursive: true, followLinks: false)) {
        if (e is File && e.path.toLowerCase().endsWith('.ifo')) out.add(e.path);
      }
    } on FileSystemException {
      continue;
    }
  }
  return out;
}

/// Finds .ifo files of the downloaded dictionaries: one folder for each
/// dictionary in [dir]. Folders with a name that starts with a dot are
/// work folders of a download and are not read.
List<String> findDownloadedIfoFiles(String dir) {
  final d = Directory(dir);
  if (!d.existsSync()) return const [];
  final folders = <String>[];
  try {
    for (final e in d.listSync(followLinks: false)) {
      if (e is Directory && !e.path.split(RegExp(r'[/\\]')).last.startsWith('.')) folders.add(e.path);
    }
  } on FileSystemException {
    return const [];
  }
  return findIfoFiles(folders);
}

/// File name endings of the StarDict files that a dictionary folder from
/// the Android picker gives (see [DictionaryService.mirrorDir]).
const List<String> kStarDictSuffixes = ['.ifo', '.idx', '.idx.gz', '.syn', '.dict', '.dict.dz', '.css'];

class DictionaryService {
  DictionaryService({
    required this.db,
    required this.settings,
    this.storage,
    this.downloadsDir,
    this.mirrorDir,
    this.downloader,
    this.catalog,
  });

  static const String _key = 'dict_settings';
  static const String _appKeyPrefix = 'app:';

  final AppDatabase db;
  final ValueNotifier<DictSettings> settings;

  /// Access to the picked folders. Null (tests): a folder is a path.
  final FolderAccess? storage;

  /// The app's folder for copies of the dictionaries in Android document
  /// trees: the app reads those files by path, which a tree does not give.
  /// One subfolder for each tree.
  final String? mirrorDir;

  /// The app's folder for downloaded dictionaries. It is always read, in
  /// addition to the folders of the user. Null: no downloads (tests).
  final String? downloadsDir;
  final DictDownloader? downloader;

  /// The list of dictionaries that can be downloaded.
  final DictCatalogLoader? catalog;
  _DictWorker? _worker;
  Timer? _idle;
  int _busy = 0;

  /// Discovered dictionaries in the user's order.
  final ValueNotifier<List<StarDictInfo>> dictionaries = ValueNotifier(const []);

  /// [downloadsDir] is the app's folder for downloaded dictionaries,
  /// [tempDir] a folder for the archive during a download, [savedCatalog]
  /// the file for the last list read from the network and [loadBundledCatalog]
  /// gives the list in the app.
  static Future<DictionaryService> create(
    AppDatabase db, {
    FolderAccess? storage,
    String? downloadsDir,
    String? mirrorDir,
    String? tempDir,
    File? savedCatalog,
    Future<String> Function()? loadBundledCatalog,
  }) async {
    var s = DictSettings.decode(await db.readPref(_key));
    if (storage != null && s.folders.isNotEmpty) {
      // iOS gives a picked folder a new path when it opens it again.
      try {
        final opened = await storage.open(s.folders);
        var changed = false;
        for (var i = 0; i < opened.length; i++) {
          changed |= opened[i].location != s.folders[i].location || opened[i].bookmark != s.folders[i].bookmark;
        }
        if (changed) {
          s = s.copyWith(folders: opened);
          await db.writePref(_key, s.encode());
        }
      } on PlatformException {
        // The folders stay closed; the dictionary screen offers to pick them again.
      }
    }
    final downloads = downloadsDir != null && tempDir != null;
    final service = DictionaryService(
      db: db,
      settings: ValueNotifier(s),
      storage: storage,
      downloadsDir: downloadsDir,
      mirrorDir: mirrorDir,
      downloader: downloads ? DictDownloader(dictionariesDir: downloadsDir, tempDir: tempDir) : null,
      catalog: downloads && savedCatalog != null && loadBundledCatalog != null
          ? DictCatalogLoader(savedFile: savedCatalog, loadBundled: loadBundledCatalog)
          : null,
    );
    service._start().ignore();
    return service;
  }

  Future<void> _start() async {
    await downloader?.cleanUp();
    await refresh();
  }

  /// The key of a dictionary in [DictSettings.order] and
  /// [DictSettings.disabled]. A downloaded dictionary has a key without the
  /// path of the app's folder, because that path can change (on iOS it
  /// changes with each install or update).
  String keyOf(StarDictInfo info) {
    final rel = _downloadPath(info.ifoPath);
    return rel == null ? info.ifoPath : '$_appKeyPrefix$rel';
  }

  /// The path of [ifoPath] in the downloads folder ("/" as separator), or
  /// null when the file is not there.
  String? _downloadPath(String ifoPath) {
    final dir = downloadsDir;
    if (dir == null) return null;
    final norm = ifoPath.replaceAll('\\', '/');
    final base = '${dir.replaceAll('\\', '/')}/';
    return norm.startsWith(base) ? norm.substring(base.length) : null;
  }

  bool isDownloaded(StarDictInfo info) => _downloadPath(info.ifoPath) != null;

  /// Downloads and extracts [entry], then reads the dictionaries again.
  Future<void> install(
    CatalogEntry entry, {
    void Function(int received, int? total)? onProgress,
    void Function()? onExtract,
    DownloadCancel? cancel,
  }) async {
    final d = downloader;
    if (d == null) throw const DictDownloadException('Downloads are not available.');
    await _stopWorker();
    try {
      await d.install(entry, onProgress: onProgress, onExtract: onExtract, cancel: cancel);
    } finally {
      // A lookup during the download started the process again. It can
      // have the files of the replaced copy open.
      await _stopWorker();
    }
    await refresh();
  }

  /// Removes a downloaded dictionary (its whole folder) from the device.
  Future<void> deleteDownloaded(StarDictInfo info) async {
    final rel = _downloadPath(info.ifoPath);
    final d = downloader;
    if (rel == null || d == null) return;
    await _stopWorker();
    final folder = '$downloadsDir/${rel.split('/').first}';
    // All dictionaries of the folder go; forget their order and state.
    final gone = {
      for (final other in dictionaries.value)
        if (_downloadPath(other.ifoPath)?.split('/').first == rel.split('/').first) keyOf(other),
    };
    await d.delete(folder);
    final s = settings.value;
    await updateSettings(
      s.copyWith(
        order: [
          for (final k in s.order)
            if (!gone.contains(k)) k,
        ],
        disabled: s.disabled.difference(gone),
      ),
    );
    await refresh();
  }

  /// Stops the background lookup process. The next lookup starts it again.
  Future<void> dispose() => _stopWorker();

  /// Completes when the lookup process has closed the dictionary files.
  Future<void> _stopWorker() async {
    _idle?.cancel();
    final w = _worker;
    _worker = null;
    await w?.dispose();
  }

  Future<void> updateSettings(DictSettings s) async {
    settings.value = s;
    await db.writePref(_key, s.encode());
  }

  /// True when the app can read [folder] now.
  bool isOpen(LibraryFolder folder) => storage?.isOpen(folder) ?? Directory(folder.location).existsSync();

  /// Finds the dictionaries in the folders again. A folder in an Android
  /// document tree is copied into [mirrorDir] first.
  Future<void> refresh() async {
    final folders = <String>[];
    final trees = <String, String>{};
    for (final f in settings.value.folders) {
      if (!isOpen(f)) continue;
      if (isTreeLocation(f.location)) {
        final dir = mirrorDir;
        if (dir == null) continue;
        trees[f.location] = '$dir/${_mirrorName(f.location)}';
      } else {
        folders.add(f.location);
      }
    }
    await _mirror(trees);
    folders.addAll(trees.values);
    final downloads = downloadsDir;
    final files = await Isolate.run(
      () => {...findIfoFiles(folders), if (downloads != null) ...findDownloadedIfoFiles(downloads)}.toList(),
    );
    final infos = [for (final f in files) StarDictInfo.read(f)].whereType<StarDictInfo>().toList();
    dictionaries.value = ordered(infos, settings.value.order, keyOf: keyOf);
  }

  static String _mirrorName(String tree) => md5.convert(utf8.encode(tree)).toString().substring(0, 16);

  /// Brings the copies of [trees] (tree -> copy folder) up to date and
  /// deletes the copies of trees that are not in the settings any more.
  Future<void> _mirror(Map<String, String> trees) async {
    final dir = mirrorDir;
    final access = storage;
    if (dir == null) return;
    final root = Directory(dir);
    final keep = trees.values.toSet();
    if (root.existsSync()) {
      for (final e in root.listSync(followLinks: false)) {
        if (e is Directory && !keep.contains(e.path)) {
          await _stopWorker();
          await e.delete(recursive: true).catchError((_) => e);
        }
      }
    }
    if (access == null || trees.isEmpty) return;
    // The lookup process can have the old files open.
    await _stopWorker();
    for (final MapEntry(key: tree, value: copy) in trees.entries) {
      try {
        await Directory(copy).create(recursive: true);
        await access.mirror(tree, copy, kStarDictSuffixes, const ['res']);
      } on PlatformException {
        // The copy from the last refresh stays in use.
      }
    }
  }

  static List<StarDictInfo> ordered(
    List<StarDictInfo> infos,
    List<String> order, {
    String Function(StarDictInfo)? keyOf,
  }) {
    int rank(StarDictInfo i) {
      final r = order.indexOf(keyOf == null ? i.ifoPath : keyOf(i));
      return r < 0 ? order.length : r;
    }

    return [...infos]..sort((a, b) {
      final r = rank(a).compareTo(rank(b));
      return r != 0 ? r : a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
  }

  /// Looks [selection] up in the enabled dictionaries, in order.
  Future<List<DictResult>> lookup(String selection) async {
    final variants = lookupVariants(selection);
    if (variants.isEmpty) return const [];
    final enabled = [
      for (final d in dictionaries.value)
        if (!settings.value.disabled.contains(keyOf(d))) d.ifoPath,
    ];
    if (enabled.isEmpty) return const [];
    _idle?.cancel();
    _busy++;
    try {
      _worker ??= await _DictWorker.start();
      return await _worker!.lookup(enabled, variants);
    } finally {
      _busy--;
      // The dictionary process holds the indexes in memory. Stop it when
      // it has been idle for a while; the next lookup starts it again.
      _idle = Timer(kDictionaryIdle, () {
        if (_busy > 0) return;
        _stopWorker().ignore();
      });
    }
  }
}

class _DictWorker {
  _DictWorker(this._send, this._isolate, this._receive);

  final SendPort _send;
  final Isolate _isolate;
  final ReceivePort _receive;

  final Completer<void> _closed = Completer<void>();

  /// Asks the process to close its dictionary files and stops it. Lookups
  /// that are not answered yet get no results.
  Future<void> dispose() async {
    _send.send(null);
    await _closed.future.timeout(const Duration(seconds: 2), onTimeout: () {});
    _receive.close();
    _isolate.kill(priority: Isolate.immediate);
    for (final c in _pending.values) {
      if (!c.isCompleted) c.complete(const []);
    }
    _pending.clear();
  }

  final Map<int, Completer<List<DictResult>>> _pending = {};
  int _next = 1;

  static Future<_DictWorker> start() async {
    final receive = ReceivePort();
    final isolate = await Isolate.spawn(_main, receive.sendPort, debugName: 'dictionaries');
    final ready = Completer<SendPort>();
    late final _DictWorker w;
    receive.listen((m) {
      if (m is SendPort) {
        ready.complete(m);
        return;
      }
      if (m == null) {
        // The process closed its files.
        if (!w._closed.isCompleted) w._closed.complete();
        return;
      }
      final list = m as List;
      final c = w._pending.remove(list[0] as int);
      c?.complete([
        for (final r in (list[1] as List).cast<List>())
          DictResult(
            dictionary: r[0] as String,
            word: r[1] as String,
            text: r[2] as String,
            html: r[3] as String?,
            css: r[4] as String?,
            resDir: r[5] as String?,
          ),
      ]);
    });
    w = _DictWorker(await ready.future, isolate, receive);
    return w;
  }

  Future<List<DictResult>> lookup(List<String> ifoPaths, List<String> variants) {
    final id = _next++;
    final c = Completer<List<DictResult>>();
    _pending[id] = c;
    _send.send([id, ifoPaths, variants]);
    return c.future;
  }

  static void _main(SendPort out) {
    final inbox = ReceivePort();
    out.send(inbox.sendPort);
    final open = <String, StarDict?>{};
    // Style sheet and image folder of each dictionary, read one time.
    final extras = <String, (String?, String?)>{};
    inbox.listen((m) {
      if (m == null) {
        // Close the files, so that the dictionaries can be replaced or
        // deleted, and tell the app.
        for (final d in open.values) {
          d?.close();
        }
        open.clear();
        inbox.close();
        out.send(null);
        return;
      }
      final msg = m as List;
      final results = <List<String?>>[];
      for (final path in (msg[1] as List).cast<String>()) {
        final dict = open.putIfAbsent(path, () {
          final info = StarDictInfo.read(path);
          if (info == null) return null;
          try {
            return StarDict.open(info);
          } catch (_) {
            return null; // A broken dictionary gives no results.
          }
        });
        if (dict == null) continue;
        final seen = <String>{};
        for (final v in (msg[2] as List).cast<String>()) {
          for (final e in dict.lookup(v)) {
            final text = e.plainText;
            if (!seen.add('${e.word}\n$text')) continue;
            final html = e.html;
            final (css, resDir) = html == null
                ? (null, null)
                : extras.putIfAbsent(path, () => readDictionaryExtras(dict.info));
            results.add([dict.info.name, e.word, text, html, css, resDir]);
          }
        }
      }
      out.send([msg[0], results]);
    });
  }
}

/// The style sheet text and the image folder of a dictionary with HTML
/// articles. Each is null when the dictionary does not have it.
(String?, String?) readDictionaryExtras(StarDictInfo info) {
  String? css;
  try {
    final f = File('${info.basePath}.css');
    // A style sheet is small. A large file is not one.
    if (f.existsSync() && f.lengthSync() <= 512 * 1024) {
      css = utf8.decode(f.readAsBytesSync(), allowMalformed: true);
    }
  } on FileSystemException {
    css = null;
  }
  final res = Directory('${File(info.ifoPath).parent.path}/res');
  return (css, res.existsSync() ? res.path : null);
}
