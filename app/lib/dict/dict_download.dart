// Download of one dictionary from the list: size request, download to a
// temporary file, extraction into the app's dictionaries folder.
//
// Layout of the dictionaries folder:
//   <folder>/<name (in-out)>/...     one folder for each dictionary
//   <folder>/.tmp-<n>/               extraction in progress (not scanned)
//
// This file has no Flutter imports.
import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';

import 'dict_catalog.dart';

/// A failure with a message for the user.
class DictDownloadException implements Exception {
  const DictDownloadException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// The user stopped the download.
class DictDownloadCancelled implements Exception {
  const DictDownloadCancelled();
}

/// Stops a download that is in progress.
class DownloadCancel {
  bool _cancelled = false;
  void Function()? _onCancel;

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _onCancel?.call();
  }
}

/// The largest size of the extracted files of one dictionary.
const int kMaxDictionaryBytes = 2 * 1024 * 1024 * 1024;

class DictDownloader {
  DictDownloader({
    required this.dictionariesDir,
    required this.tempDir,
    HttpClient? http,
    this.connectTimeout = const Duration(seconds: 15),
    this.idleTimeout = const Duration(seconds: 60),
  }) : _http = http ?? HttpClient() {
    _http.connectionTimeout = connectTimeout;
  }

  /// The app's folder for downloaded dictionaries.
  final String dictionariesDir;

  /// Folder for the archive while it downloads.
  final String tempDir;
  final Duration connectTimeout;

  /// The longest wait for the next part of the data.
  final Duration idleTimeout;
  final HttpClient _http;

  String folderOf(CatalogEntry entry) => '$dictionariesDir/${entry.folderName}';

  bool isInstalled(CatalogEntry entry) => Directory(folderOf(entry)).existsSync();

  /// Removes what an interrupted download left behind.
  Future<void> cleanUp() async {
    try {
      final dir = Directory(dictionariesDir);
      if (await dir.exists()) {
        await for (final e in dir.list(followLinks: false)) {
          if (_baseName(e.path).startsWith('.tmp-')) await e.delete(recursive: true);
        }
      }
      final temp = Directory(tempDir);
      if (await temp.exists()) {
        await for (final e in temp.list(followLinks: false)) {
          if (e is File && _baseName(e.path).startsWith('dict-download-')) await e.delete();
        }
      }
    } on FileSystemException {
      // Leftovers stay until the next start.
    }
  }

  /// The size of the archive in bytes. Null when the server does not give it.
  Future<int?> fetchSize(CatalogEntry entry) async {
    try {
      final req = await _http.headUrl(Uri.parse(entry.url)).timeout(connectTimeout);
      _plainTransfer(req);
      final res = await req.close().timeout(connectTimeout);
      await res.drain<void>();
      if (res.statusCode != 200) return null;
      return res.contentLength >= 0 ? res.contentLength : null;
    } on Exception catch (e) {
      throw _userError(e);
    }
  }

  /// Downloads and extracts [entry]. Returns the folder of the dictionary.
  ///
  /// [onProgress] gets the bytes received and the total (null when not
  /// known). [onExtract] is called when the download is complete and the
  /// extraction starts; from then on [cancel] has no effect.
  Future<String> install(
    CatalogEntry entry, {
    void Function(int received, int? total)? onProgress,
    void Function()? onExtract,
    DownloadCancel? cancel,
  }) async {
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final archive = File('$tempDir/dict-download-$stamp${_archiveExtension(entry.url)}');
    try {
      await Directory(tempDir).create(recursive: true);
      await Directory(dictionariesDir).create(recursive: true);
      await _download(Uri.parse(entry.url), archive, onProgress, cancel);
      if (cancel?.isCancelled ?? false) throw const DictDownloadCancelled();
      onExtract?.call();
      final archivePath = archive.path;
      final target = folderOf(entry);
      final work = '$dictionariesDir/.tmp-$stamp';
      await Isolate.run(() => extractDictionaryArchive(archivePath, target, work));
      return target;
    } on DictDownloadCancelled {
      rethrow;
    } on Exception catch (e) {
      throw _userError(e);
    } finally {
      try {
        if (await archive.exists()) await archive.delete();
      } on FileSystemException {
        // cleanUp() removes it at the next start.
      }
    }
  }

  Future<void> _download(
    Uri uri,
    File file,
    void Function(int received, int? total)? onProgress,
    DownloadCancel? cancel,
  ) async {
    final req = await _http.getUrl(uri).timeout(connectTimeout);
    _plainTransfer(req);
    final res = await req.close().timeout(idleTimeout);
    if (res.statusCode != 200) {
      await res.drain<void>();
      throw DictDownloadException('The server answered with an error (HTTP ${res.statusCode}).');
    }
    final total = res.contentLength >= 0 ? res.contentLength : null;
    final out = await file.open(mode: FileMode.write);
    final done = Completer<void>();
    var received = 0;
    // The write that is in progress. The file is closed only after it.
    Future<void>? writing;
    late final StreamSubscription<List<int>> sub;
    sub = res
        .timeout(idleTimeout)
        .listen(
          (chunk) {
            // The stream waits while the part is written, so that a fast
            // network does not fill the memory.
            final write = out
                .writeFrom(chunk)
                .then((_) {
                  received += chunk.length;
                  onProgress?.call(received, total);
                })
                .catchError((Object e, StackTrace s) {
                  // For example: no space left on the device.
                  sub.cancel();
                  if (!done.isCompleted) done.completeError(e, s);
                });
            writing = write;
            sub.pause(write);
          },
          onError: (Object e, StackTrace s) {
            if (!done.isCompleted) done.completeError(e, s);
          },
          onDone: () {
            if (!done.isCompleted) done.complete();
          },
          cancelOnError: true,
        );
    cancel?._onCancel = () {
      sub.cancel();
      if (!done.isCompleted) done.completeError(const DictDownloadCancelled());
    };
    if (cancel?.isCancelled ?? false) cancel!._onCancel!();
    try {
      await done.future;
      if (total != null && received != total) {
        throw const DictDownloadException('The download stopped before the end of the file.');
      }
    } finally {
      cancel?._onCancel = null;
      await writing;
      await out.close();
    }
  }

  /// Asks for the file as it is. The client asks for gzip transfer by
  /// default; a server that does it for an archive gives no size, and the
  /// archive is compressed already.
  static void _plainTransfer(HttpClientRequest req) {
    req.headers.removeAll(HttpHeaders.acceptEncodingHeader);
  }

  /// Removes one downloaded dictionary. [folder] must be a folder directly
  /// in the dictionaries folder.
  Future<void> delete(String folder) async {
    final dir = Directory(folder);
    if (dir.parent.path != Directory(dictionariesDir).path) {
      throw ArgumentError.value(folder, 'folder', 'not in the dictionaries folder');
    }
    if (await dir.exists()) await dir.delete(recursive: true);
  }

  static Object _userError(Object e) {
    if (e is DictDownloadException || e is DictDownloadCancelled) return e;
    if (e is TimeoutException) return const DictDownloadException('The server did not answer in time.');
    if (e is SocketException || e is HandshakeException || e is HttpException) {
      return const DictDownloadException('No connection to the server.');
    }
    if (e is ArchiveLimitException) return const DictDownloadException('The dictionary is too large.');
    if (e is FileSystemException) {
      return DictDownloadException(
        e.osError?.errorCode == 28 ? 'Not enough free space on the device.' : 'The files could not be written.',
      );
    }
    if (e is ArchiveException || e is FormatException || e is ArgumentError) {
      return const DictDownloadException('The archive is damaged or its format is not supported.');
    }
    return DictDownloadException('The download failed: $e');
  }
}

String _baseName(String path) => path.substring(path.lastIndexOf(RegExp(r'[/\\]')) + 1);

/// The extension of the archive in [url]: ".tar.zst", ".zip" and so on.
/// The extractor looks at the first bytes of the file; the extension is
/// its second source.
String _archiveExtension(String url) {
  final path = Uri.tryParse(url)?.path.toLowerCase() ?? '';
  return RegExp(r'(\.tar\.[a-z0-9]{1,4}|\.[a-z0-9]{1,5})$').firstMatch(path)?.group(1) ?? '';
}

/// Extracts the archive at [archivePath] and puts the dictionary in
/// [target]. [work] is a new folder next to [target] for the extraction.
///
/// An old [target] is replaced only when the extraction was good. Entries
/// that point outside the folder are not written, and links are removed.
/// Runs in a background isolate.
Future<void> extractDictionaryArchive(String archivePath, String target, String work) async {
  final workDir = Directory(work);
  try {
    workDir.createSync(recursive: true);
    // The helper stops with an exception at a damaged entry and at the size
    // limit. It skips entries with a path outside the folder. For that
    // check it needs the real path of the folder: with a link in the path
    // (the app data folder on Android is one) it would skip all entries.
    final real = workDir.resolveSymbolicLinksSync();
    await extractFileToDisk(archivePath, real, verify: true, maxSize: kMaxDictionaryBytes);

    var hasIfo = false;
    for (final e in workDir.listSync(recursive: true, followLinks: false)) {
      if (e is Link) {
        e.deleteSync();
      } else if (e is File && e.path.toLowerCase().endsWith('.ifo')) {
        hasIfo = true;
      }
    }
    if (!hasIfo) throw const FormatException('no dictionary in the archive');

    // A single folder at the top is the dictionary folder. Without one,
    // the files at the top are the dictionary.
    final top = workDir.listSync(followLinks: false);
    final root = top.length == 1 && top.single is Directory ? top.single as Directory : workDir;

    final targetDir = Directory(target);
    final old = Directory('$work.old');
    if (targetDir.existsSync()) targetDir.renameSync(old.path);
    try {
      root.renameSync(target);
    } on FileSystemException {
      if (old.existsSync()) old.renameSync(target);
      rethrow;
    }
    if (old.existsSync()) old.deleteSync(recursive: true);
  } finally {
    if (workDir.existsSync()) workDir.deleteSync(recursive: true);
  }
}
