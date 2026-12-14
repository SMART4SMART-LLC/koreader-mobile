// App-wide services: database, engine and settings.
import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

import 'data/database.dart';
import 'data/own_books_path.dart';
import 'dict/dictionary_service.dart';
import 'engine/cre_engine.dart';
import 'engine/engine_assets.dart';
import 'library/folder_access.dart';
import 'library/library_scanner.dart';
import 'library/library_settings.dart';
import 'reader/advanced_settings.dart';
import 'reader/last_book.dart';
import 'reader/reader_settings.dart';
import 'sync/kosync_service.dart';

class AppServices {
  AppServices._(
    this.db,
    this.engine,
    this.settings,
    this.advanced,
    this.kosync,
    this.library,
    this.storage,
    this.scanner,
    this.booksDir,
    this.dictionaries,
    this.appVersion,
    this.lastBook,
    this.resumeBook,
  );

  final AppDatabase db;
  final CreEngine engine;
  final KoSyncService kosync;

  /// Library folders, view and sort.
  final ValueNotifier<LibrarySettings> library;

  /// Access to the picked folders and their files.
  final FolderAccess storage;
  final LibraryScanner scanner;

  /// The app's own folder for books opened with the file picker.
  final String booksDir;
  final DictionaryService dictionaries;

  /// Version name and build number of the installed app, for example
  /// "1.0.2 (1)". They come from the version line in pubspec.yaml.
  final String appVersion;

  /// The book that is open in the reader, kept over an app restart.
  final LastOpenBook lastBook;

  /// The book to open at start: it was open when the app closed and the
  /// file still exists. Null: the app starts in the library.
  final String? resumeBook;

  /// Current reading settings. The reader listens to this.
  final ValueNotifier<ReaderSettings> settings;

  /// Common advanced settings (library menu: Advanced). The reader listens
  /// to this.
  final ValueNotifier<AdvancedSettings> advanced;

  static const String _settingsKey = 'reader_settings';
  static const String _advancedKey = 'advanced_settings';
  static const String _libraryKey = 'library_settings';

  static Future<AppServices> start() async {
    final docs = await getApplicationDocumentsDirectory();
    final booksDir = '${docs.path}/books';
    // Before the first read of a book path.
    OwnBooksPath.dir = booksDir;
    final db = AppDatabase();
    await db.shortenOwnBookPaths();
    final paths = await prepareEngineData();
    final engine = await CreEngine.start(dataDir: paths.dataDir, cacheDir: paths.cacheDir);
    final settings = ReaderSettings.decode(await db.readPref(_settingsKey));
    final advanced = AdvancedSettings.decode(await db.readPref(_advancedKey));
    final kosync = await KoSyncService.create(db, deviceModel: await _deviceModel());
    // Send progress that was queued while offline.
    kosync.drainQueue().ignore();
    final support = await getApplicationSupportDirectory();
    final temp = (await getTemporaryDirectory()).path;
    await Directory(booksDir).create(recursive: true);
    final storage = FolderAccess(cacheDir: '$temp/folder-books', tempDir: temp);
    // Picked folders open before anything reads their files (iOS gives a
    // folder a new path when it opens it again).
    var library = LibrarySettings.decode(await db.readPref(_libraryKey));
    final opened = await _openFolders(storage, library.folders);
    if (opened != null) {
      library = library.copyWith(folders: opened);
      await db.writePref(_libraryKey, library.encode());
    }
    final scanner = LibraryScanner(
      db: db,
      engine: engine,
      storage: storage,
      coversDir: '${support.path}/covers',
      internalBooksDir: booksDir,
    );
    final dictionaries = await DictionaryService.create(
      db,
      storage: storage,
      downloadsDir: '${support.path}/dictionaries',
      mirrorDir: '${support.path}/dictionary-folders',
      tempDir: temp,
      savedCatalog: File('${support.path}/dict_catalog.json'),
      loadBundledCatalog: () => rootBundle.loadString('assets/dict_catalog.json'),
    );
    await excludeFromBackup('${support.path}/dictionaries');
    final info = await PackageInfo.fromPlatform();
    final lastBook = LastOpenBook(db);
    final resumeBook = await lastBook.take(exists: storage.exists);
    return AppServices._(
      db,
      engine,
      ValueNotifier(settings),
      ValueNotifier(advanced),
      kosync,
      ValueNotifier(library),
      storage,
      scanner,
      booksDir,
      dictionaries,
      formatAppVersion(info.version, info.buildNumber),
      lastBook,
      resumeBook,
    );
  }

  Future<void> updateLibrary(LibrarySettings value) async {
    library.value = value;
    await db.writePref(_libraryKey, value.encode());
  }

  /// Opens [folders] (see [FolderAccess.open]). Returns the new list when
  /// a folder changed, or null.
  static Future<List<LibraryFolder>?> _openFolders(FolderAccess storage, List<LibraryFolder> folders) async {
    try {
      final opened = await storage.open(folders);
      for (var i = 0; i < folders.length; i++) {
        if (opened[i].location != folders[i].location || opened[i].bookmark != folders[i].bookmark) return opened;
      }
    } on PlatformException {
      // The folders stay closed; the folder screen offers to pick them again.
    }
    return null;
  }

  /// Locations of the library folders that the app can read now.
  List<String> get openLibraryFolders => [
    for (final f in library.value.folders)
      if (storage.isOpen(f)) f.location,
  ];

  /// Scans the open library folders.
  Future<void> scanLibrary() {
    final s = library.value;
    return scanner.scan(openLibraryFolders, documents: s.scanDocuments);
  }

  /// Gives up the access to [folder] when neither the library nor the
  /// dictionaries use it any more.
  Future<void> releaseFolder(LibraryFolder folder) =>
      storage.release(folder, [...library.value.folders, ...dictionaries.settings.value.folders]);

  /// The download folder when the app can write to it now, else null.
  String? get openDownloadFolder {
    final s = library.value;
    final d = s.effectiveDownloadFolder;
    if (d == null) return null;
    for (final f in s.folders) {
      if (f.location == d) return storage.isOpen(f) ? d : null;
    }
    return null;
  }

  /// Device model, as KOReader sends it (Device.model).
  static Future<String> _deviceModel() async {
    try {
      final info = DeviceInfoPlugin();
      if (Platform.isAndroid) return (await info.androidInfo).model;
      if (Platform.isIOS) return (await info.iosInfo).model;
    } catch (_) {}
    return Platform.operatingSystem;
  }

  Future<void> updateAdvanced(AdvancedSettings value) async {
    advanced.value = value;
    await db.writePref(_advancedKey, value.encode());
  }

  Future<void> updateSettings(ReaderSettings value) async {
    settings.value = value;
    await db.writePref(_settingsKey, value.encode());
  }
}

/// Keeps [folder] out of the device backup (iOS). Downloaded dictionaries
/// can be downloaded again, so they do not belong in a backup. Other
/// platforms: no effect.
Future<void> excludeFromBackup(String folder) async {
  if (!Platform.isIOS) return;
  try {
    await Directory(folder).create(recursive: true);
    await const MethodChannel('epub_reader/storage').invokeMethod<void>('excludeFromBackup', folder);
  } catch (_) {
    // The folder stays in the backup. The app works the same.
  }
}

/// Version text for the settings panel: "1.0.2 (1)".
String formatAppVersion(String name, String build) => build.isEmpty ? name : '$name ($build)';

/// Gives the widget tree access to [AppServices].
class ServicesScope extends InheritedWidget {
  const ServicesScope({super.key, required this.services, required super.child});

  final AppServices services;

  static AppServices of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<ServicesScope>()!.services;

  @override
  bool updateShouldNotify(ServicesScope oldWidget) => services != oldWidget.services;
}
