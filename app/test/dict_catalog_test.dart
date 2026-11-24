import 'dart:convert';
import 'dart:io';

import 'package:epub_reader/dict/dict_catalog.dart';
import 'package:flutter_test/flutter_test.dart';

// The syntax of the KOReader list files (frontend/ui/data/dictionaries*.lua).
const _mainLua = '''
local _ = require("gettext")

-- largely thanks to https://tuxor1337.github.io/firedict/dictionaries.html
local dictionaries = {
    {
        name = "CIA World Factbook 2014",
        lang_in = "eng",
        lang_out = "eng",
        entries = 2577,
        license = _("Public Domain"),
        url = "http://build.koreader.rocks/download/dict/factbook.tar.gz",
    },
    {
        name = "Folkets lexikon",
        lang_in = "eng",
        lang_out = "swe",
        entries =  53618,
        license = "CC-BY-SA 2.5",
        url = "https://example.org/folkets_en-sv.tar.gz"
    },
    -- Dictionaries mirrored from Sourceforge
    {
        name = "Folkets lexikon",
        lang_in = "swe",
        lang_out = "eng",
        entries = 30000,
        license = nil,
        url = "https://example.org/folkets_sv-en.tar.gz",
    },
}

-- WikDict bilingual dictionaries (generated, see dictionaries_wikdict.lua)
local wikdict = require("ui/data/dictionaries_wikdict")
table.move(wikdict, 1, #wikdict, #dictionaries + 1, dictionaries)

return dictionaries
''';

const _extraLua = '''
-- WikDict bilingual dictionaries for KOReader.
return {
    {
        name = "Deutsch-English (WikDict)",
        lang_in = "deu",
        lang_out = "eng",
        entries = 71766,
        license = "CC BY-SA 3.0",
        url = "https://example.org/wikdict-de-en.zip",
    },
}
''';

String _bundled(int count) => DictCatalog(
  entries: [
    for (var i = 0; i < count; i++)
      CatalogEntry(name: 'Bundled $i', langIn: 'eng', langOut: 'eng', url: 'https://example.org/b$i.zip'),
  ],
  languages: const {'eng': 'English', 'deu': 'German', 'swe': 'Swedish'},
  source: CatalogSource.bundled,
  date: DateTime.utc(2026, 11, 1),
).encode();

void main() {
  group('list file parser', () {
    test('records, translated strings, nil, comments and require lines', () {
      final f = parseLuaDictFile(_mainLua);
      expect(f.entries.map((e) => e.name), ['CIA World Factbook 2014', 'Folkets lexikon', 'Folkets lexikon']);
      expect(f.requires, ['dictionaries_wikdict']);
      final first = f.entries.first;
      expect(first.langIn, 'eng');
      expect(first.entries, 2577);
      expect(first.license, 'Public Domain');
      expect(first.url, 'http://build.koreader.rocks/download/dict/factbook.tar.gz');
      expect(first.monolingual, isTrue);
      expect(f.entries[1].entries, 53618);
      expect(f.entries[2].license, '');
    });

    test('a file that returns the table', () {
      final f = parseLuaDictFile(_extraLua);
      expect(f.entries.single.name, 'Deutsch-English (WikDict)');
      expect(f.requires, isEmpty);
    });

    test('CRLF line ends', () {
      expect(parseLuaDictFile(_mainLua.replaceAll('\n', '\r\n')).entries.length, 3);
    });

    test('a layout that is not known gives a format error', () {
      for (final bad in [
        'return {',
        'return { { name = "A", lang_in = "eng", lang_out = "eng", url = "https://e.org/a.zip" }',
        'return { { name = "A", lang_in = "eng", lang_out = "eng" } }',
        'return { { name = "A", lang_in = "eng", lang_out = "eng", url = "ftp://e.org/a.zip" } }',
        'return { { name = "A", lang_in = "eng", lang_out = "eng", url = make("a") } }',
        'return { { name = "A", lang_in = "eng", lang_out = "eng", url = "https://e.org/a.zip", more = { 1 } } }',
        'return { { name = "A", lang_in = "eng", lang_out = "eng", url = "https://e.org/a.zip } }',
        'for i = 1, 2 do end',
        'local d = function() end',
        '--[[ block ]] return {}',
        'return { { name = "A\\x41", lang_in = "eng", lang_out = "eng", url = "https://e.org/a.zip" } }',
      ]) {
        expect(() => parseLuaDictFile(bad), throwsFormatException, reason: bad);
      }
    });

    test('language names', () {
      final names = parseLuaLanguageNames('''
local locale_lang_map = {
    aar = _("Afar"),
    ell = _("Modern Greek"), -- (1453-)
}
local other = { en = "eng" }
''');
      expect(names, {'aar': 'Afar', 'ell': 'Modern Greek'});
    });
  });

  group('entries', () {
    test('the folder name has the language pair and only safe characters', () {
      const a = CatalogEntry(name: 'Folkets lexikon', langIn: 'eng', langOut: 'swe', url: 'https://e.org/a.zip');
      const b = CatalogEntry(name: 'Folkets lexikon', langIn: 'swe', langOut: 'eng', url: 'https://e.org/b.zip');
      expect(a.folderName, 'Folkets lexikon (eng-swe)');
      expect(a.folderName, isNot(b.folderName));
      expect(safeFolderName('Dictionnaire: 8/9 <a> "b" ?*|\\.'), 'Dictionnaire_ 8_9 _a_ _b_ ____');
      expect(safeFolderName('..'), 'dictionary');
      expect(utf8.encode(safeFolderName('Ж' * 300)).length, lessThanOrEqualTo(180));
    });

    test('dictionaries with the same name and languages get the archive name in the folder name', () {
      CatalogEntry e(String name, String url) => CatalogEntry(name: name, langIn: 'deu', langOut: 'eng', url: url);
      final catalog = DictCatalog(
        entries: [
          e('German-English dictionary', 'https://e.org/1/ger_eng-2.4.2.tar.gz'),
          e('Other', 'https://e.org/other.zip'),
          e('german-english Dictionary', 'https://e.org/2/german-english.zip'),
          e('German-English dictionary', 'https://e.org/3/ger_eng-2.4.2.tar.gz'),
        ],
        languages: const {},
        source: CatalogSource.bundled,
      );
      expect(catalog.entries.map((x) => x.folderName), [
        'German-English dictionary (deu-eng) ger_eng-2.4.2',
        'Other (deu-eng)',
        'german-english Dictionary (deu-eng) german-english',
        'German-English dictionary (deu-eng) ger_eng-2.4.2 2',
      ]);
      // The names stay the same after the list is saved and read again.
      final back = DictCatalog.decode(catalog.encode(), CatalogSource.saved)!;
      expect(back.entries.map((x) => x.folderName), catalog.entries.map((x) => x.folderName));
    });

    test('languages: a dictionary is under its two languages; a code without a name is shown', () {
      final catalog = DictCatalog(
        entries: [...parseLuaDictFile(_mainLua).entries, ...parseLuaDictFile(_extraLua).entries],
        languages: const {'eng': 'English', 'swe': 'Swedish'},
        source: CatalogSource.bundled,
      );
      final by = catalog.byLanguage();
      expect(by.keys, ['deu', 'English', 'Swedish']);
      expect(by['English']!.length, 4);
      expect(by['Swedish']!.length, 2);
      expect(by['deu']!.single.name, 'Deutsch-English (WikDict)');
    });

    test('JSON round trip', () {
      final catalog = DictCatalog(
        entries: parseLuaDictFile(_mainLua).entries,
        languages: const {'eng': 'English'},
        source: CatalogSource.bundled,
        date: DateTime.utc(2026, 11, 24),
      );
      final back = DictCatalog.decode(catalog.encode(), CatalogSource.saved)!;
      expect(back.entries.length, 3);
      expect(back.entries[1].entries, 53618);
      expect(back.languages, {'eng': 'English'});
      expect(back.date, DateTime.utc(2026, 11, 24));
      expect(back.source, CatalogSource.saved);
      expect(DictCatalog.decode('not json', CatalogSource.saved), isNull);
    });
  });

  test('the list in the app is complete', () {
    final catalog = DictCatalog.decode(File('assets/dict_catalog.json').readAsStringSync(), CatalogSource.bundled)!;
    expect(catalog.entries.length, greaterThan(1500));
    expect(catalog.languages.length, greaterThan(150));
    expect(catalog.languageName('eng'), 'English');
    for (final e in catalog.entries) {
      expect(isDownloadUrl(e.url), isTrue, reason: e.name);
      expect(e.name, isNotEmpty);
    }
    // No two dictionaries share a folder.
    expect(catalog.entries.map((e) => e.folderName.toLowerCase()).toSet().length, catalog.entries.length);
  });

  group('loader', () {
    late HttpServer server;
    late Directory tmp;
    late Map<String, String> files;
    late List<String> requests;

    setUp(() async {
      tmp = Directory.systemTemp.createTempSync('dict_catalog_test');
      files = {'dictionaries.lua': _mainLua, 'dictionaries_wikdict.lua': _extraLua};
      requests = [];
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        final name = req.uri.pathSegments.last;
        requests.add(name);
        final text = files[name];
        if (text == null) {
          req.response.statusCode = 404;
        } else {
          req.response.add(utf8.encode(text));
        }
        await req.response.close();
      });
    });

    tearDown(() async {
      await server.close(force: true);
      tmp.deleteSync(recursive: true);
    });

    DictCatalogLoader loader({int bundled = 4}) => DictCatalogLoader(
      savedFile: File('${tmp.path}/saved/dict_catalog.json'),
      loadBundled: () async => _bundled(bundled),
      baseUrl: 'http://127.0.0.1:${server.port}/data/',
      timeout: const Duration(seconds: 5),
    );

    test('network: all files that the main file names; the list is saved; one read for each run', () async {
      final l = loader();
      final c = await l.load();
      expect(c.source, CatalogSource.network);
      expect(c.entries.length, 4);
      expect(c.entries.last.name, 'Deutsch-English (WikDict)');
      expect(c.languageName('deu'), 'German');
      expect(requests, ['dictionaries.lua', 'dictionaries_wikdict.lua']);
      expect(File('${tmp.path}/saved/dict_catalog.json').existsSync(), isTrue);
      expect(identical(await l.load(), c), isTrue);
      expect(requests.length, 2);
    });

    test('no network: the saved list, then the list in the app', () async {
      await loader().load();
      files.clear();
      final saved = await loader().load();
      expect(saved.source, CatalogSource.saved);
      expect(saved.entries.length, 4);
      expect(saved.date, isNotNull);

      File('${tmp.path}/saved/dict_catalog.json').deleteSync();
      final bundled = await loader().load();
      expect(bundled.source, CatalogSource.bundled);
      expect(bundled.entries.first.name, 'Bundled 0');
      expect(bundled.date, DateTime.utc(2026, 11, 1));
    });

    test('a new layout: the list in the app', () async {
      files['dictionaries_wikdict.lua'] = 'return load_all()';
      expect((await loader().load()).source, CatalogSource.bundled);
    });

    test('a list much shorter than the list in the app is not used', () async {
      expect((await loader(bundled: 9).load()).source, CatalogSource.bundled);
      expect((await loader(bundled: 8).load()).source, CatalogSource.network);
    });

    test('a missing list file: the list in the app', () async {
      files.remove('dictionaries_wikdict.lua');
      expect((await loader().load()).source, CatalogSource.bundled);
    });

    test('too many list files: the list in the app', () async {
      files['dictionaries.lua'] = [
        for (var i = 0; i < 9; i++) 'local f$i = require("ui/data/f$i")',
        'return {}',
      ].join('\n');
      for (var i = 0; i < 9; i++) {
        files['f$i.lua'] = _extraLua;
      }
      expect((await loader(bundled: 1).load()).source, CatalogSource.bundled);
    });

    test('after a failure the next call reads the network again', () async {
      final l = loader();
      files.clear();
      expect((await l.load()).source, CatalogSource.bundled);
      files.addAll({'dictionaries.lua': _mainLua, 'dictionaries_wikdict.lua': _extraLua});
      expect((await l.load()).source, CatalogSource.network);
    });
  });

  test('the KOReader source, when it is on this machine, gives the list in the app', () {
    final data = Directory('../_koreader/frontend/ui/data');
    if (!File('${data.path}/dictionaries.lua').existsSync()) return;
    final main = parseLuaDictFile(File('${data.path}/dictionaries.lua').readAsStringSync());
    var count = main.entries.length;
    for (final name in main.requires) {
      count += parseLuaDictFile(File('${data.path}/$name.lua').readAsStringSync()).entries.length;
    }
    final catalog = DictCatalog.decode(File('assets/dict_catalog.json').readAsStringSync(), CatalogSource.bundled)!;
    expect(catalog.entries.length, count);
  });
}
