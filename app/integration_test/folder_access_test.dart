// The iOS side of the storage channel (AppDelegate.swift) on a folder in
// the app's own storage: coordinated save with a unique name, download of
// a file that is only in the cloud (here: a local file, nothing to do),
// delete, and a bookmark that does not open. The system folder picker
// itself needs a person: pick a folder in Library folders to check it.
//
//   flutter test integration_test/folder_access_test.dart -d <simulator>
import 'dart:io';

import 'package:epub_reader/library/folder_access.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('epub_reader/storage');

  testWidgets('iOS storage calls on a local folder', (tester) async {
    if (!Platform.isIOS) {
      markTestSkipped('iOS only');
      return;
    }
    final temp = await getTemporaryDirectory();
    final folder = Directory('${temp.path}/folder-access-test');
    if (folder.existsSync()) folder.deleteSync(recursive: true);
    folder.createSync(recursive: true);
    final source = File('${temp.path}/source.fb2.zip')..writeAsStringSync('zip');

    Future<String?> save() => channel.invokeMethod<String>('saveFile', {
      'folder': folder.path,
      'name': 'Book.fb2.zip',
      'extension': '.fb2.zip',
      'source': source.path,
    });

    final first = await save();
    final second = await save();
    expect(first, '${folder.path}/Book.fb2.zip');
    expect(second, '${folder.path}/Book (2).fb2.zip', reason: 'a taken name gets a number before the format');
    expect(File(second!).readAsStringSync(), 'zip');

    await channel.invokeMethod<void>('materialize', {'location': first});
    await channel.invokeMethod<void>('prepareFolders', {
      'locations': [folder.path],
      'suffixes': ['.fb2.zip'],
    });

    expect(await channel.invokeMethod<bool>('delete', {'location': first}), isTrue);
    expect(File(first!).existsSync(), isFalse);
    expect(await channel.invokeMethod<bool>('delete', {'location': first}), isTrue, reason: 'gone already is fine');

    final opened = await channel.invokeListMethod<Object?>('openFolders', {
      'bookmarks': ['bm90IGEgYm9va21hcms='],
    });
    expect(opened, [null], reason: 'a bookmark that does not resolve leaves the folder closed');
    await channel.invokeMethod<void>('releaseFolder', {'location': folder.path});

    // The Dart side: a folder that iOS does not open stays closed.
    final access = FolderAccess(cacheDir: '${temp.path}/c', tempDir: temp.path);
    const old = LibraryFolder('/storage/emulated/0/Books');
    const marked = LibraryFolder('/gone', bookmark: 'bm90IGEgYm9va21hcms=');
    final list = await access.open(const [old, marked]);
    expect(list, const [old, marked]);
    expect(access.isOpen(old), isFalse);
    expect(access.isOpen(marked), isFalse);
    folder.deleteSync(recursive: true);
  });
}
