# epub-reader

An ebook reader for Android and iOS, written in Flutter. It reads EPUB, FB2 and the other
text formats of its engine (see File formats).
The rendering engine is crengine, the engine that KOReader uses. Reading positions
are crengine XPointers, so they can be synchronized with KOReader through a kosync server.

## Layout

| Folder | Contents |
|---|---|
| `native/` | C interface to crengine (`src/cre_ffi.h`, `src/cre_ffi.cpp`) and the Android and iOS build scripts. `ios/` holds the patch that adds an iOS target to the KOReader build. |
| `app/` | The Flutter app. `lib/engine/` holds the FFI bindings and the engine isolate. |

## File formats

The table of formats is in `app/lib/library/book_formats.dart`. The library scan, the "open file"
entry, the OPDS downloads and the style sheet choice use it.

- Book formats: EPUB, FB2 (also zipped), FB3, MOBI, AZW, PRC, PDB (PalmDoc), TCR, CHM. The library
  scan always takes them.
- Text and office documents: TXT, RTF, DOC, DOCX, ODT, HTML, Markdown, and zipped TXT, RTF and
  HTML. A folder such as Download holds many of these that are not books. The library scan takes
  them only when "Also show text and office documents" is on (Library folders screen). A
  document that you open with "open file" or download from a catalog always shows.
- Not read: PDF, DjVu and comics (they need another engine), the newer Kindle format (azw3,
  KF8), files with copy protection, and zipped Markdown.

NOTE: A Kindle file that holds both the old and the new form opens with its old form.

## Library folders

Library and dictionary folders come from the system folder picker (`app/lib/library/folder_access.dart`).
The app has no storage permission.

- Android: a picked folder is a document tree of the Storage Access Framework. The app keeps the
  access over restarts. It has no path access to the files: the native code
  (`MainActivity.kt`, `FolderAccess.kt`) lists, copies, writes and deletes them. A book opens from a
  copy in the app's cache (the last 3 are kept). The library scan copies a new or changed file to
  read its fingerprint and metadata. A dictionary folder is copied into the app's private storage
  when the dictionaries are read again (only changed files).
- iOS: a picked folder is a security-scoped URL. The app keeps a bookmark and opens the folder again
  at each start. While it is open, the files are read by path. A file that is only in the cloud
  (iCloud Drive, Nextcloud and other file providers) is downloaded before the scan or the reader
  reads it. Writes and deletes go through the file coordinator.
- OPDS downloads go to the download folder (one of the library folders) or, without one, to the
  app's own folder.
- Android 11 and later do not give the whole internal storage or the Download folder to an app.
  Pick a folder inside them.

NOTE: The first scan of a cloud folder downloads every book, because the library needs the
fingerprint, title and cover of each file.

NOTE: Folders saved by earlier versions (paths read with the "All files access" permission) must be
picked again after the update. The library shows a notice. Books keep their reading positions,
because the library knows a book by its fingerprint.

## Line shift

A vertical drag on the page moves the text by whole lines, forward or back. On release a whole
line is at the top. A vertical drag in the left eighth of the screen still changes the brightness.

The page turns after a drag continue from the shifted line:

- Forward shows the text below the last line of the view. No line shows again and no line is
  skipped. Rows without text (margins) are skipped.
- Back shows the text above the first line of the view. Back after forward shows the same views.
- A view does not cross a forced page break (most books start each chapter on a new page). The
  view before a chapter start ends there, and the next turn shows the first page of the chapter.
  The reader is then on the fixed pages again.
- A link, the table of contents, the slider, a search hit or a position from the sync server goes
  to the fixed pages. The undo button and Android back after a link or a slider jump return to the
  shifted view that was on screen.
- A book that closes in a shifted view opens again as that view. A new layout (font, size, margins
  and the other reading settings) keeps the shifted view at its first line. The position is saved
  with a flag for this (`lastShifted` in the books table).

Highlights, the search mark and links operate in a shifted view. Text selection and in-page
footnotes do not.

The engine does not draw while the text moves. The reader places parts of the page images that
it already has (`app/lib/reader/widgets/shifted_page.dart`). The engine gives the rows of each
page with its forced page break, the rows of each text line, and the boxes of highlights and links
in these rows (`cre_doc_page_ranges`, `cre_doc_lines_in_range`, `cre_doc_range_rows` and
`cre_doc_links_in_rows` in `native/src/cre_ffi.h`). The rules are in `app/lib/reader/line_shift.dart`.

NOTE: The page splitter of the engine does not keep the reason for a page end. The engine finds a
forced page break from the page-break styles of the elements at the page start.

NOTE: These functions are in version 7 of the C interface. The app does not start with an engine
library of another version, so build the Android and the iOS library again after an update.

## Dictionaries

The app reads StarDict dictionaries (`.ifo`, `.idx`, `.dict` or `.dict.dz`, `.syn`). A dictionary
comes from a folder that the user adds, or from a download in the app.

Download (Dictionaries screen, "Download dictionaries"):

- The list is the one that KOReader uses: `frontend/ui/data/dictionaries.lua` in the KOReader
  repository, and the list files that it names. The app reads it from GitHub when the screen
  opens. When that is not possible, it uses the list from the last good read, and then the list in
  the app (`app/assets/dict_catalog.json`). The screen tells which list it shows.
- Make the list in the app again before a release, in `app/`:
  `dart run tool/make_dict_catalog.dart [path to the KOReader source]`
- The steps are those of KOReader: language, dictionary, a box with languages, entries and
  license, the size from the server, the download, the extraction. The download can be stopped.
- Archives: `.tar.zst`, `.tar.gz`, `.tar.bz2` and `.zip`. The type comes from the first bytes of
  the file.
- A dictionary goes to its own folder in the private `dictionaries` folder of the app. The folder
  name is the dictionary name with the language pair (and the archive name for the few dictionaries
  that share both). A new download replaces the old copy only
  after a good extraction. Entries with a path outside the folder are not written, links are
  removed, and the extracted size is limited to 2 GB.
- The Dictionaries screen has a Delete action for a downloaded dictionary.
- The order and the on/off state of a downloaded dictionary are stored with a path relative to
  the private folder, because the path of the app data changes on iOS with each install.
- Network use: the download contacts GitHub for the list and the server of the dictionary for
  the archive (GitHub, GitLab, download.wikdict.com, reader-dict.com and others; four entries use
  plain HTTP). The app sends no user data.

NOTE: On iOS the private folder is kept out of the device backup (`AppDelegate.swift`), because the
dictionaries can be downloaded again.

Articles in HTML are shown with their formatting (`app/lib/dict/html_article.dart`):

- Text styles, headings, lists, definition lists, quotes, simple tables, and images from the
  `res` folder of the dictionary. Images from the network are not loaded.
- Styles come from the tag, from the style sheet of the dictionary (the `.css` file with the name
  of the `.ifo` file) and from the `style` attribute. The style sheet reader
  (`app/lib/dict/dict_css.dart`) knows tag and class selectors, alone and with an ancestor. It
  skips all other rules.
- A link to another entry (`bword://word`, or an address without a scheme) looks the word up in
  the same panel, and a Back button returns. Other links open the "External link" box, as a link
  out of a book does: Copy, and Open in browser for an http or https address.
- A text color that is hard to read on the page shows in the default text color. Text on its own
  background color shows in black or white. This keeps articles readable in the dark theme.
- Scripts, sound, video and formulas are not shown. An article larger than 500 KB, or one that
  cannot be built, shows as plain text.

## Build

### Android

The native library builds on Linux (WSL is fine). The KOReader build scripts support Linux hosts only
for Android.

1. Install the tools: Android NDK r28c, cmake, ninja 1.13 or newer, meson, autoconf,
   automake, libtool, pkg-config, nasm, git, make.
2. Set `ANDROID_NDK_HOME` to the NDK folder.
3. Run `native/build-android.sh`. It does these steps:
   - It clones koreader-base and koreader-fonts at pinned commits.
   - It builds crengine and its libraries for each ABI (default: `arm64-v8a x86_64`).
   - It links `libcre_ffi.so` into `app/android/app/src/main/jniLibs/<abi>/`.
   - It copies fonts, CSS and hyphenation patterns into `app/assets/engine/`.
4. Build the app with Flutter from `app/`, for example `flutter build apk --debug`.

NOTE: The first build takes about 10 to 20 minutes. It downloads and compiles about 20 libraries.

NOTE: The files of step 3 that a release build needs are kept in git:
`app/android/app/src/main/jniLibs/arm64-v8a/` and `app/assets/engine/`. A fresh clone and a CI build
then need no native build. The emulator library (`x86_64`) is not in git; run step 3 for emulator tests.
After an engine change, run step 3 again and commit these files.

NOTE: Release builds (`flutter build apk` and `flutter build appbundle`) contain only `arm64-v8a`, so
Google Play offers the app only to 64-bit ARM devices. A release APK may not run on the `x86_64`
emulator; use a debug build there. To add an ABI to releases, commit its engine library and add the
ABI to `abiFilters` in `app/android/app/build.gradle.kts`.

#### Release signing (Google Play)

Google Play does not accept a build that has a debug signature. The app uses Play App Signing:
Google keeps the app signing key, and you sign each upload with your upload key. If you lose the
upload key, you can ask Google to reset it.

1. Make the upload key one time, outside the repository:
   `keytool -genkeypair -keystore upload.jks -storetype PKCS12 -alias upload -keyalg RSA -keysize 2048 -validity 10000`
2. Make `app/android/key.properties` with these lines. Git ignores this file.
   ```
   storeFile=/full/path/to/upload.jks
   storePassword=<password>
   keyAlias=upload
   keyPassword=<password>
   ```
   On Windows, write the path with forward slashes (`D:/keys/upload.jks`). A backslash is an escape
   character in this file. A PKCS12 keystore uses the same password for the store and the key.
3. Build the bundle from `app/`: `flutter build appbundle --release`. The output is
   `build/app/outputs/bundle/release/app-release.aab`.

Each build machine needs a copy of the keystore and its own `key.properties`. Keep a backup of the
keystore and the password.

If `key.properties` is not there, release builds use the debug key and Gradle shows a warning. You can
install such a build on your own device, but Google Play rejects it. If the file has an empty or missing
entry, or the keystore is not found, the build stops with a message.

The application id is `com.smart4smart.koreader`, the same as the iOS bundle id. Do not change it after
the first upload to Google Play. A new id makes a different app.

### iOS

The native library builds on macOS with Xcode. KOReader has no iOS target. The script applies
`native/ios/koreader-base-ios.patch` to its koreader-base checkout to add one.

1. Install Xcode and the tools from Homebrew:
   `brew install cmake ninja meson make autoconf automake libtool pkg-config wget coreutils findutils util-linux`
2. Run `native/build-ios.sh`. It does these steps:
   - It clones koreader-base and koreader-fonts at the same pinned commits as the Android script.
   - It builds crengine and its libraries for each SDK (default: `iphonesimulator iphoneos`).
     To build for the simulator only, set `SDKS=iphonesimulator`.
   - It merges `cre_ffi` and the libraries into one object, in which only the `cre_*` functions
     are global, and writes it to `app/ios/CreEngine/<sdk>/libcre_ffi.a`.
   - It copies fonts, CSS and hyphenation patterns into `app/assets/engine/`.
3. Build the app with Flutter from `app/`, for example `flutter build ios --simulator --debug`.

The app links the engine statically (`app/ios/Flutter/CreEngine.xcconfig`). Dart finds the
functions with `DynamicLibrary.process()`. The simulator build is for Apple silicon Macs only (arm64).

NOTE: The files of step 2 that a release build needs are kept in git:
`app/ios/CreEngine/iphoneos/libcre_ffi.a` and `app/assets/engine/`. A fresh clone and a CI build then
need no native build. The simulator library is not in git; for simulator runs, run step 2 with
`SDKS=iphonesimulator`. After an engine change, run step 2 again and commit these files. Without the
library, the Xcode build stops with "Build input file cannot be found" for `libcre_ffi.a`.

### Release packages

`./build-release.sh` (in the repository folder, on the Mac) builds the signed packages for the
stores. It does not build the engine libraries; it uses the ones in git.

- Android: the app bundle for Google Play and an APK, signed with the upload key.
- iOS: the IPA for App Store Connect, signed for App Store distribution (automatic signing; Xcode
  must be signed in to the team of the project).

`./build-release.sh android` or `./build-release.sh ios` builds one platform only.

Before the build, the script stops if the work tree has changes that are not committed
(`ALLOW_DIRTY=1` permits them). If `app/android/key.properties` is not there, it copies it from
the `_keys` folder of the repository (`KEYS_DIR` selects another folder). If both files are there
and are not the same, it stops.

After the build, it checks the packages and stops at the first error:

- The APK and the bundle have the upload key certificate (`UPLOAD_KEY_SHA256`), the application id,
  the version of `app/pubspec.yaml`, only `arm64-v8a`, and the engine library.
- The IPA has an Apple Distribution signature, an App Store provisioning profile (no device list),
  the bundle id and version, and one exported `cre_` function for each function in
  `native/src/cre_ffi.h`.

The packages go to `dist/<version>/` (git ignores it) with a `SHA256SUMS` file. The Xcode archive,
with the debug symbols, stays in `app/build/ios/archive/Runner.xcarchive`. The script does not upload.
Upload the IPA with Transporter or the Xcode Organizer, and the bundle in the Google Play Console.

## Tests

- `flutter test` in `app/` checks the KOReader document fingerprint (partial MD5) against
  the values in the KOReader unit tests.
- Sample books are not in the app. For manual tests, copy them to a folder on the device and add
  that folder in Library folders:
  `adb push app/test/fixtures/leaves.epub app/test/fixtures/juliet.epub app/test/fixtures/sample.fb2 /sdcard/Books/`
- `integration_test/engine_test.dart` runs the engine on a device or simulator. It opens the sample
  books, draws a page of each, and checks the KOReader XPointers in `juliet.epub`. With `sample.fb2` it
  also checks that the book language and each advanced setting change the page. The sample books
  are not in the app, so give their folder. On the iOS simulator, which can read the Mac file system:
  `flutter test integration_test/engine_test.dart -d <simulator> --dart-define=FIXTURES=$PWD/test/fixtures`
- The same test opens one sample file per format, when the files of `app/test/fixtures/formats/` are
  in the same folder as the sample books. `make_formats.py` in that folder makes the files again
  (it needs LibreOffice for RTF, DOC, DOCX and ODT). There is no CHM sample in the repository; put a
  CHM file there as `sample.chm` to check that format. A format without a sample is skipped.
- `integration_test/line_shift_test.dart` writes its own book (two long chapters and a footnote) and
  opens it in the reader screen. It drags the text three lines forward, turns the pages up to the
  next chapter and back again, and checks a highlight and a footnote link in a shifted view and the
  return from the footnote. It also checks a short drag, a drag of a whole page, a jump, a font size
  change in a shifted view, and a reopen in a shifted view and on a fixed page. It needs no sample
  files. `--dart-define=HOLD=5` keeps each state on screen for 5 seconds.
- `integration_test/opds_test.dart` uses the live Project Gutenberg catalog (network access and a new
  install are needed). It searches "The Picture of Dorian Gray", opens the page of book 174, checks the
  book sheet text, the sheet size and the ways to close it (drag down, tap above), downloads the MOBI
  and the EPUB file, and opens the EPUB. Since December 2026 it stops at the search: the OpenSearch
  description of the catalog answers HTTP 404 (a server fault). It also reports whether
  the page from the server still has the markup error that the app corrects; when it no longer has
  it, `test/opds_repair_test.dart` with its saved pages is the proof of the correction.
- `integration_test/dict_download_test.dart` uses the real dictionary servers (network access is
  needed). It reads the list, downloads one small dictionary of each archive type, shows a
  formatted article in the light and the dark theme, and deletes a dictionary.
  `--dart-define=LARGE=true` also downloads the largest dictionary of the list (about 140 MB) and
  prints the time and the memory use. `--dart-define=HOLD=5` keeps each state on screen.
- On Android, an integration test removes the app from the device when it ends. The app has no
  storage permission, so `FIXTURES` must be a folder that the app reads by path, such as its own
  folder `/sdcard/Android/data/com.smart4smart.koreader/files`.
- In debug builds, the reader's Position info panel has a KOReader XPointer test for `juliet.epub`.
  It checks that the engine finds the same text as KOReader at five XPointers from the KOReader
  unit tests.

## License

Copyright (C) 2026 Anatoli Arkhipenko.

This program is free software under the GNU Affero General Public License, version 3 or
(at your option) any later version. The license text is in `LICENSE`.

The app includes parts from other projects: crengine (GPL), parts of KOReader (AGPL-3.0), fonts
and libraries. `NOTICE.md` lists them with their licenses and sources. The app shows the same
notices in About: the library menu, or a tap on the version line in the reading settings.

### Before you give the app to other persons

The GPL and AGPL apply when you give the app to other persons, for example through Google Play.
They do not apply to your own use.

1. Give the source code of the same version. Make this repository public, or give the source in a
   different way. Put a tag on the commit of each release build.
2. Keep the source available. koreader-base, crengine, koreader-fonts and the library sources are
   on servers that you do not control, and the GPL makes you responsible for them. Keep copies,
   for example a source archive with each release.
3. Give the license and the source code address in the store listing.

Google Play permits this. For the Apple App Store, the Free Software Foundation considers that the
App Store terms add restrictions that the GPL does not permit. A copyright holder of crengine or
KOReader can ask Apple to remove the app. TestFlight for your own use is not distribution to other
persons.
