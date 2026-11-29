// Folders that the owner picks with the system folder picker, and the files
// in them.
//
// Android: a picked folder is a document tree of the Storage Access
// Framework. The app has no path access to it: the native code
// (MainActivity.kt, FolderAccess.kt) lists, copies, writes and deletes the
// files. A file in a tree has the location
//   <tree URI>/<subfolder>/<file name>
// The part after the tree URI is made of display names, so the file name
// and its extension stay at the end, as in a path. The engine reads a copy
// of the file in the app's cache.
//
// iOS: a picked folder is a security-scoped URL. The app keeps a bookmark
// and opens the folder again at each start (AppDelegate.swift). While the
// folder is open the app reads its files by path. A file that is only in
// the cloud (iCloud Drive, Nextcloud and other file providers) is
// downloaded before it is read.
//
// Other platforms (tests): a folder is a path.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

import 'book_formats.dart';

class LibraryFolder {
  const LibraryFolder(this.location, {String? label, this.bookmark}) : label = label ?? location;

  /// Tree URI (Android) or path.
  final String location;

  /// Name for the screen.
  final String label;

  /// iOS bookmark (base64). It opens the folder again after a restart.
  final String? bookmark;

  LibraryFolder copyWith({String? location, String? label, String? bookmark}) =>
      LibraryFolder(location ?? this.location, label: label ?? this.label, bookmark: bookmark ?? this.bookmark);

  Map<String, Object?> toJson() => {'location': location, 'label': label, if (bookmark != null) 'bookmark': bookmark};

  /// Reads a saved folder. Older versions saved a path only.
  static LibraryFolder? fromJson(Object? j) {
    if (j is String) return j.isEmpty ? null : LibraryFolder(j);
    if (j is Map && j['location'] is String) {
      return LibraryFolder(
        j['location'] as String,
        label: j['label'] is String ? j['label'] as String : null,
        bookmark: j['bookmark'] is String ? j['bookmark'] as String : null,
      );
    }
    return null;
  }

  static List<LibraryFolder> listFromJson(Object? j) =>
      j is List ? j.map(fromJson).whereType<LibraryFolder>().toList() : const [];

  @override
  bool operator ==(Object other) => other is LibraryFolder && other.location == location;

  @override
  int get hashCode => location.hashCode;
}

/// A file in an Android document tree.
class TreeFile {
  const TreeFile(this.location, this.size, this.modifiedMs);

  final String location;
  final int size;
  final int modifiedMs;
}

/// True for an Android document tree or a file in one.
bool isTreeLocation(String location) => location.startsWith('content://');

/// The tree URI of [location] (content://authority/tree/id), or null.
String? treeOf(String location) {
  if (!isTreeLocation(location)) return null;
  final p = location.split('/');
  if (p.length < 5 || p[3] != 'tree') return null;
  return p.take(5).join('/');
}

/// True when [location] is [folder] or is inside it.
bool isInFolder(String location, String folder) {
  if (location == folder) return true;
  final f = folder.endsWith('/') ? folder : '$folder/';
  return location.startsWith(f);
}

/// The file name: the part after the last separator.
String fileNameOf(String location) => location.split(RegExp(r'[/\\]')).last;

/// The Android shared storage root.
const String _androidStorageRoot = '/storage/emulated/0';

class FolderAccess {
  FolderAccess({required this.cacheDir, required this.tempDir, MethodChannel? channel, bool? picker})
    : _channel = channel ?? const MethodChannel('epub_reader/storage'),
      usesPicker = picker ?? (Platform.isAndroid || Platform.isIOS);

  /// Folder for the copies that the engine reads (Android).
  final String cacheDir;

  /// Folder for temporary files.
  final String tempDir;

  final MethodChannel _channel;

  /// True on Android and iOS: folders come from the system folder picker.
  /// False (tests): a folder is a path.
  final bool usesPicker;

  /// Copies of tree files that are kept for the engine.
  static const int _keptCopies = 3;

  /// Locations of the picked folders that are open in this run of the app.
  final Set<String> _open = {};

  int _tempSerial = 0;

  /// True when the app can read [folder] now.
  bool isOpen(LibraryFolder folder) =>
      usesPicker ? _open.contains(folder.location) : Directory(folder.location).existsSync();

  /// True when [path] is a file in a picked folder on iOS.
  bool _inPickedPath(String path) =>
      Platform.isIOS && usesPicker && _open.any((f) => !isTreeLocation(f) && isInFolder(path, f));

  /// Shows the system folder picker. [again] is a folder to open at the
  /// start (Android), for example a folder whose access was lost.
  Future<LibraryFolder?> pick({LibraryFolder? again}) async {
    final r = await _channel.invokeMapMethod<String, Object?>('pickFolder', {
      'initial': again == null ? null : _initialUri(again.location),
    });
    if (r == null) return null;
    final f = LibraryFolder(r['location']! as String, label: r['label'] as String?, bookmark: r['bookmark'] as String?);
    _open.add(f.location);
    return f;
  }

  /// A start folder for the Android picker. A path in shared storage (as
  /// saved by older versions) becomes the same folder of the picker.
  static String? _initialUri(String location) {
    if (isTreeLocation(location)) return location;
    if (!location.startsWith('$_androidStorageRoot/')) return null;
    final rel = location.substring(_androidStorageRoot.length + 1);
    return 'content://com.android.externalstorage.documents/document/${Uri.encodeComponent('primary:$rel')}';
  }

  /// Opens [folders] for this run of the app and returns them, with a new
  /// path and bookmark where iOS gave them. A folder that cannot be opened
  /// comes back unchanged and [isOpen] is false for it.
  Future<List<LibraryFolder>> open(List<LibraryFolder> folders) async {
    if (!usesPicker || folders.isEmpty) return folders;
    if (Platform.isAndroid) {
      final trees = [for (final f in folders) if (isTreeLocation(f.location)) f.location];
      final ok = trees.isEmpty
          ? const <Object?>[]
          : await _channel.invokeListMethod<Object?>('checkFolders', {'locations': trees}) ?? const [];
      for (var i = 0; i < trees.length && i < ok.length; i++) {
        if (ok[i] == true) _open.add(trees[i]);
      }
      return folders;
    }
    final marked = [for (final f in folders) if (f.bookmark != null) f];
    final r = marked.isEmpty
        ? const <Object?>[]
        : await _channel.invokeListMethod<Object?>('openFolders', {
                'bookmarks': [for (final f in marked) f.bookmark],
              }) ??
              const [];
    final updated = <String, LibraryFolder>{};
    for (var i = 0; i < marked.length && i < r.length; i++) {
      final m = r[i];
      if (m is! Map) continue;
      final f = marked[i].copyWith(location: m['location'] as String?, bookmark: m['bookmark'] as String?);
      updated[marked[i].location] = f;
      _open.add(f.location);
    }
    return [for (final f in folders) updated[f.location] ?? f];
  }

  /// Gives up the access to [folder], unless [stillUsed] holds it.
  Future<void> release(LibraryFolder folder, Iterable<LibraryFolder> stillUsed) async {
    if (!usesPicker || stillUsed.contains(folder)) return;
    _open.remove(folder.location);
    try {
      await _channel.invokeMethod<void>('releaseFolder', {'location': folder.location});
    } on PlatformException {
      // The access is gone already.
    }
  }

  /// Lists the files of the tree [tree] whose names end with one of
  /// [suffixes] (lower case). Hidden files, KOReader sidecar folders and
  /// Android app data are left out.
  Future<List<TreeFile>> listTree(String tree, List<String> suffixes) async {
    final r =
        await _channel.invokeListMethod<Object?>('listTree', {'location': tree, 'suffixes': suffixes}) ?? const [];
    return [
      for (final m in r.whereType<Map>())
        TreeFile(m['location']! as String, (m['size'] as num?)?.toInt() ?? 0, (m['modified'] as num?)?.toInt() ?? 0),
    ];
  }

  /// Size and modification time of a file, or null when it is not there.
  Future<({int size, int modifiedMs})?> stat(String location) async {
    if (isTreeLocation(location)) {
      final m = await _channel.invokeMapMethod<String, Object?>('stat', {'location': location});
      if (m == null) return null;
      return (size: (m['size'] as num?)?.toInt() ?? 0, modifiedMs: (m['modified'] as num?)?.toInt() ?? 0);
    }
    try {
      final s = await File(location).stat();
      if (s.type != FileSystemEntityType.file) return null;
      return (size: s.size, modifiedMs: s.modified.millisecondsSinceEpoch);
    } on FileSystemException {
      return null;
    }
  }

  Future<bool> exists(String location) async {
    if (isTreeLocation(location)) {
      try {
        return await stat(location) != null;
      } on PlatformException {
        return false;
      }
    }
    return File(location).exists();
  }

  /// Deletes a file.
  Future<void> delete(String location) async {
    if (isTreeLocation(location) || _inPickedPath(location)) {
      try {
        await _channel.invokeMethod<void>('delete', {'location': location});
      } on PlatformException catch (e) {
        throw FileSystemException(e.message ?? 'The file was not deleted.', location);
      }
      return;
    }
    final f = File(location);
    if (await f.exists()) await f.delete();
  }

  /// A path that the engine can open for [location]. A tree file is copied
  /// into the app's cache (the copy is kept while it matches the file). A
  /// file of a picked iOS folder that is only in the cloud is downloaded.
  Future<String> readablePath(String location) async {
    if (isTreeLocation(location)) return _cachedCopy(location);
    if (_inPickedPath(location)) {
      try {
        await _channel.invokeMethod<void>('materialize', {'location': location});
      } on PlatformException {
        // The engine reports a file that it cannot read.
      }
    }
    return location;
  }

  Future<String> _cachedCopy(String location) async {
    final key = md5.convert(utf8.encode(location)).toString().substring(0, 16);
    final dir = Directory('$cacheDir/$key');
    final copy = File('${dir.path}/${fileNameOf(location)}');
    final source = await stat(location);
    if (source == null) throw FileSystemException('File not found', location);
    final have = await copy.exists() ? await copy.stat() : null;
    if (have == null || have.size != source.size || have.modified.millisecondsSinceEpoch != source.modifiedMs) {
      await dir.create(recursive: true);
      await _channel.invokeMethod<void>('copyToFile', {'location': location, 'path': copy.path});
      await copy.setLastModified(DateTime.fromMillisecondsSinceEpoch(source.modifiedMs));
    }
    // The marker's time orders the copies by last use.
    await File('${dir.path}/.used').writeAsString('');
    await _trimCopies();
    return copy.path;
  }

  Future<void> _trimCopies() async {
    final root = Directory(cacheDir);
    final dirs = <(Directory, DateTime)>[];
    await for (final e in root.list(followLinks: false)) {
      if (e is! Directory) continue;
      final used = File('${e.path}/.used');
      dirs.add((e, await used.exists() ? await used.lastModified() : DateTime(0)));
    }
    if (dirs.length <= _keptCopies) return;
    dirs.sort((a, b) => b.$2.compareTo(a.$2));
    for (final (d, _) in dirs.skip(_keptCopies)) {
      await d.delete(recursive: true).catchError((_) => d);
    }
  }

  /// Runs [read] on a temporary copy of the tree file [location], then
  /// deletes the copy.
  Future<T> withCopy<T>(String location, Future<T> Function(String path) read) async {
    final dir = Directory('$tempDir/folder-copy-${_tempSerial++}');
    await dir.create(recursive: true);
    try {
      final path = '${dir.path}/${fileNameOf(location)}';
      await _channel.invokeMethod<void>('copyToFile', {'location': location, 'path': path});
      return await read(path);
    } finally {
      await dir.delete(recursive: true).catchError((_) => dir);
    }
  }

  /// True when files for [folder] are written through the native code:
  /// an Android tree, or a picked iOS folder.
  bool writesNatively(String folder) => isTreeLocation(folder) || _inPickedPath(folder);

  /// Saves the file [source] as [name] in [folder] (a name that is taken
  /// gets a number). Returns the location of the new file.
  Future<String> save(String folder, String name, String source) async {
    try {
      final r = await _channel.invokeMethod<String>('saveFile', {
        'folder': folder,
        'name': name,
        'extension': formatOfPath(name)?.extension,
        'source': source,
      });
      if (r == null) throw FileSystemException('The file was not saved', folder);
      return r;
    } on PlatformException catch (e) {
      throw FileSystemException(e.message ?? 'The file was not saved', folder);
    }
  }

  /// Downloads the cloud-only files of the picked iOS folders among
  /// [folders] whose names end with one of [suffixes], so that the library
  /// scan can read them. Other platforms: nothing to do.
  Future<void> prepare(List<String> folders, List<String> suffixes) async {
    if (!Platform.isIOS || !usesPicker) return;
    final picked = [for (final f in folders) if (_open.contains(f)) f];
    if (picked.isEmpty) return;
    try {
      await _channel.invokeMethod<void>('prepareFolders', {'locations': picked, 'suffixes': suffixes});
    } on PlatformException {
      // The scan reads what is there.
    }
  }

  /// Copies the files of the tree [tree] that end with one of [suffixes],
  /// and all files in subfolders named in [dirs], into the folder [path].
  /// Files that did not change are not copied again; files that are gone
  /// from the tree are deleted from [path].
  Future<void> mirror(String tree, String path, List<String> suffixes, List<String> dirs) => _channel
      .invokeMethod<void>('mirrorTree', {'location': tree, 'path': path, 'suffixes': suffixes, 'dirs': dirs});

  /// A short text that says where [location] is, for the screen. A tree
  /// file shows as the label of its folder and the path in it.
  static String describe(String location, Iterable<LibraryFolder> folders) {
    if (!isTreeLocation(location)) return location;
    for (final f in folders) {
      if (isInFolder(location, f.location)) {
        final rel = location.substring(f.location.length);
        return '${f.label}$rel';
      }
    }
    final tree = treeOf(location);
    return tree == null ? location : location.substring(tree.length + 1);
  }
}
