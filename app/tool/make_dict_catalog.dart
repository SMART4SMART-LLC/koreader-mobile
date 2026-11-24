// Makes assets/dict_catalog.json: the list of dictionaries that the app can
// download when it cannot read the list from the KOReader repository.
//
// Run it in the app folder before a release:
//   dart run tool/make_dict_catalog.dart [path to the KOReader source]
//
// The default path is ../_koreader. The script reads
// frontend/ui/data/dictionaries.lua, the list files that it names, and the
// language names in isolanguage.lua.
import 'dart:convert';
import 'dart:io';

import 'package:epub_reader/dict/dict_catalog.dart';

void main(List<String> args) {
  final root = args.isEmpty ? '../_koreader' : args.first;
  final data = '$root/frontend/ui/data';
  String read(String name) => File('$data/$name.lua').readAsStringSync();

  final main = parseLuaDictFile(read(kDictListMainFile));
  final entries = [...main.entries];
  for (final name in main.requires) {
    entries.addAll(parseLuaDictFile(read(name)).entries);
  }
  final languages = parseLuaLanguageNames(read('isolanguage'));
  final catalog = DictCatalog(
    entries: entries,
    languages: languages,
    source: CatalogSource.bundled,
    date: DateTime.now(),
  );
  // One entry on each line keeps the changes between releases readable.
  final out = StringBuffer()
    ..writeln('{')
    ..writeln('"date": ${jsonEncode(catalog.date!.toUtc().toIso8601String())},')
    ..writeln('"languages": ${jsonEncode(languages)},')
    ..writeln('"entries": [');
  for (var i = 0; i < entries.length; i++) {
    out.writeln('${jsonEncode(entries[i].toJson())}${i == entries.length - 1 ? '' : ','}');
  }
  out
    ..writeln(']')
    ..writeln('}');
  File('assets/dict_catalog.json').writeAsStringSync(out.toString());
  stdout.writeln('assets/dict_catalog.json: ${entries.length} dictionaries, ${languages.length} language names');
}
