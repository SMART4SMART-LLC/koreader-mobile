// Paths of books in the app's own books folder, as they are saved.
//
// iOS can move the app's data folder when the app is updated (a new folder
// name in the path). A full path saved before the update then points to
// nothing. So a book in the app's own books folder is saved by its name in
// that folder, and the full path is made again from the current folder when
// it is read. Books in picked folders keep their full location.
import 'dart:io';

import 'package:drift/drift.dart';

class OwnBooksPath {
  OwnBooksPath._();

  /// Start of a saved value that is relative to the app's books folder.
  static const String prefix = 'app-books:';

  /// The app's books folder in this install. Set once at app start, before
  /// the first read of a book path. Null (tests): values stay as they are.
  static String? dir;

  /// A full path of an earlier install on iOS: the data folder of the app
  /// had another name, the part from Documents/books on is the same.
  static final RegExp _earlierInstall = RegExp(r'/Containers/Data/Application/[^/]+/Documents/books/(.+)$');

  /// The value to save for [path].
  static String toStored(String path) {
    final d = dir;
    if (d == null || !path.startsWith('$d/')) return path;
    return '$prefix${path.substring(d.length + 1)}';
  }

  /// The full path for a saved [value].
  static String fromStored(String value) {
    final d = dir;
    if (d == null || !value.startsWith(prefix)) return value;
    return '$d/${value.substring(prefix.length)}';
  }

  /// The path in the current books folder for [path], a full path saved by
  /// an earlier install (versions up to 1.2.1 (7) saved full paths). Null
  /// when [path] is not one: the file is still there, or the books folder
  /// has no file of that name. The two file checks keep a folder of another
  /// app that the user picked (also .../Documents/books) as it is.
  static String? moved(String path) {
    final d = dir;
    if (d == null || path.startsWith('$d/')) return null;
    final m = _earlierInstall.firstMatch(path);
    if (m == null) return null;
    final now = '$d/${m.group(1)}';
    if (File(path).existsSync() || !File(now).existsSync()) return null;
    return now;
  }
}

/// Drift converter of the book path column (see [OwnBooksPath]).
class OwnBooksPathConverter extends TypeConverter<String, String> {
  const OwnBooksPathConverter();

  @override
  String fromSql(String fromDb) => OwnBooksPath.fromStored(fromDb);

  @override
  String toSql(String value) => OwnBooksPath.toStored(value);
}
