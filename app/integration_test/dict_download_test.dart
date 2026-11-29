// On-device check of the dictionary download: the list from the network,
// one small dictionary of each archive type from the real servers, a
// lookup with a formatted article in the light and the dark theme, and
// delete.
//
// It needs network access:
//   flutter test integration_test/dict_download_test.dart -d <device>
// HOLD (seconds, default 0) keeps each article on screen, to look at it.
// LARGE=true also downloads the largest dictionary of the list (about
// 140 MB) and prints the time and the memory use.
import 'dart:io';

import 'package:epub_reader/app_services.dart';
import 'package:epub_reader/dict/dict_catalog.dart';
import 'package:epub_reader/dict/dictionary_screens.dart';
import 'package:epub_reader/dict/html_article.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

const int hold = int.fromEnvironment('HOLD');
const bool large = bool.fromEnvironment('LARGE');

// One dictionary for each archive type: the end of its address.
const String zstUrl = 'wiktionary_stardict/releases/latest/download/ast-es.tar.zst';
const String zipUrl = 'wikdict-ja-bg.zip';
const String gzUrl = 'Afar-English%20Wiktionary%20dictionary%20stardict.tar.gz';
const String bz2Url = 'stardict-DicAberto.tar.bz2';
const String largeUrl = 'wiktionary_stardict/releases/latest/download/en-en.tar.zst';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('list, download of each archive type, formatted article, delete', (tester) async {
    final services = await AppServices.start();
    final service = services.dictionaries;

    Widget app(Brightness brightness) => ServicesScope(
      services: services,
      child: MaterialApp(
        theme: ThemeData(brightness: brightness),
        home: const DictionariesScreen(),
      ),
    );

    Future<void> until(bool Function() done, String what, {int seconds = 60}) async {
      for (var i = 0; i < seconds * 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        if (done()) return;
      }
      fail('timeout: $what');
    }

    bool shows(Finder f) => f.evaluate().isNotEmpty;
    Future<void> frames(double seconds) async {
      for (var i = 0; i < seconds * 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    Future<void> look(String what) async {
      // ignore: avoid_print
      print('HOLD $what');
      await frames(hold.toDouble());
    }

    // A new start: no downloaded dictionary from a run before.
    for (final d in [...service.dictionaries.value]) {
      await service.deleteDownloaded(d);
    }

    await tester.pumpWidget(app(Brightness.light));
    await frames(1);

    // The list comes from the KOReader repository.
    final catalog = await service.catalog!.load();
    // ignore: avoid_print
    print('LIST source=${catalog.source.name} entries=${catalog.entries.length}');
    expect(catalog.source, CatalogSource.network);
    expect(catalog.entries.length, greaterThan(1500));
    CatalogEntry pick(String end) => catalog.entries.firstWhere((e) => e.url.endsWith(end));

    // 1. Through the screens: language, dictionary, the two confirmations.
    final zst = pick(zstUrl);
    await tester.tap(find.text('Download dictionaries'));
    final language = catalog.languageName(zst.langIn);
    await until(() => shows(find.widgetWithText(TextField, 'Language')), 'the language list');
    await tester.enterText(find.byType(TextField), language);
    await frames(0.5);
    await tester.tap(find.widgetWithText(ListTile, language).first);
    await until(() => shows(find.text(zst.name)), 'the dictionaries of $language');
    expect(find.byIcon(Icons.download_done), findsNothing);
    await tester.tap(find.text('Bilingual'), warnIfMissed: false);
    await frames(0.5);
    // The filter is on the screen and takes the tap (a narrow screen once
    // laid it out past the right edge).
    expect(
      tester.getRect(find.text('Bilingual')).right,
      lessThanOrEqualTo(tester.view.physicalSize.width / tester.view.devicePixelRatio),
    );
    expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Bilingual')).selected, isTrue);
    await tester.tap(find.text(zst.name));
    await until(() => shows(find.textContaining('License:')), 'the dictionary box');
    await look('dictionary box');
    await tester.tap(find.widgetWithText(FilledButton, 'Download'));
    await until(() => shows(find.textContaining('Continue with the download?')), 'the size', seconds: 30);
    expect(find.textContaining('The size of the dictionary is'), findsOneWidget);
    await look('size box');
    await tester.tap(find.widgetWithText(FilledButton, 'Download'));
    await until(
      () => shows(find.text('Dictionary downloaded')) || shows(find.textContaining('Download failed')),
      'the download',
      seconds: 120,
    );
    expect(find.textContaining('Download failed'), findsNothing);
    await frames(0.5);
    expect(find.byIcon(Icons.download_done), findsOneWidget);

    // 2. The other archive types, without the screens.
    for (final end in [zipUrl, gzUrl, bz2Url]) {
      final e = pick(end);
      final sw = Stopwatch()..start();
      final size = await service.downloader!.fetchSize(e);
      await service.install(e);
      // ignore: avoid_print
      print('INSTALLED ${e.url.split('/').last} size=$size in ${sw.elapsedMilliseconds} ms');
      expect(service.downloader!.isInstalled(e), isTrue);
    }

    // Back to the Dictionaries screen: four downloaded dictionaries.
    await tester.pageBack();
    await frames(0.5);
    await tester.pageBack();
    await until(() => find.textContaining(', downloaded').evaluate().length == 4, 'four downloaded dictionaries');
    for (final d in service.dictionaries.value) {
      expect(service.isDownloaded(d), isTrue);
      expect(service.keyOf(d), startsWith('app:'));
    }
    await look('dictionaries screen');

    // 3. A lookup: a formatted article, in the light and the dark theme.
    for (final brightness in Brightness.values.reversed) {
      await tester.pumpWidget(app(brightness));
      await frames(0.5);
      showDictionary(tester.element(find.byType(DictionariesScreen)), 'agua').ignore();
      await until(() => shows(find.byType(HtmlArticle)), 'the article');
      await frames(0.5);
      expect(tester.takeException(), isNull);
      await look('article ${brightness.name}');
      Navigator.of(tester.element(find.byType(HtmlArticle).first)).pop();
      await frames(0.5);
    }

    // 4. Delete one dictionary.
    final before = service.dictionaries.value.length;
    await tester.ensureVisible(find.byIcon(Icons.delete_outline).first);
    await tester.tap(find.byIcon(Icons.delete_outline).first);
    await until(() => shows(find.text('Delete dictionary')), 'the delete box');
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await until(() => service.dictionaries.value.length == before - 1, 'the delete');
    final folders = Directory(service.downloadsDir!).listSync().whereType<Directory>().length;
    expect(folders, before - 1);

    // 5. The largest dictionary: time and memory.
    if (large) {
      final e = pick(largeUrl);
      final start = ProcessInfo.currentRss;
      var peak = start;
      var extractAt = 0;
      final sw = Stopwatch()..start();
      await service.install(
        e,
        onProgress: (r, t) {
          final rss = ProcessInfo.currentRss;
          if (rss > peak) peak = rss;
        },
        onExtract: () => extractAt = sw.elapsedMilliseconds,
      );
      final total = sw.elapsedMilliseconds;
      final atEnd = ProcessInfo.currentRss;
      if (atEnd > peak) peak = atEnd;
      final bytes = Directory(service.downloader!.folderOf(e))
          .listSync(recursive: true)
          .whereType<File>()
          .fold<int>(0, (a, f) => a + f.lengthSync());
      // ignore: avoid_print
      print(
        'LARGE download=$extractAt ms extract=${total - extractAt} ms files=$bytes bytes '
        'rss start=${start ~/ 1048576} MB peak=${peak ~/ 1048576} MB end=${atEnd ~/ 1048576} MB',
      );
      sw.reset();
      final results = await service.lookup('water');
      // ignore: avoid_print
      print('LARGE first lookup=${sw.elapsedMilliseconds} ms results=${results.length}');
      expect(results, isNotEmpty);
      await tester.pumpWidget(app(Brightness.light));
      await frames(0.5);
      showDictionary(tester.element(find.byType(DictionariesScreen)), 'water').ignore();
      await until(() => shows(find.byType(HtmlArticle)), 'the large article');
      await frames(1);
      expect(tester.takeException(), isNull);
      await look('large article');
      Navigator.of(tester.element(find.byType(HtmlArticle).first)).pop();
      await frames(0.5);
    }

    // Leave nothing on the device.
    for (final d in [...service.dictionaries.value]) {
      await service.deleteDownloaded(d);
    }
    expect(service.dictionaries.value, isEmpty);
  });
}
