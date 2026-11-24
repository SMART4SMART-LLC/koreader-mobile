// The list of dictionaries that can be downloaded.
//
// The list is the one KOReader keeps in frontend/ui/data: dictionaries.lua
// and the files that it names with require("ui/data/..."). Each entry is a
// Lua record with name, lang_in, lang_out, entries, license and url.
//
// Sources, in this order:
//   1. the KOReader repository (read at run time),
//   2. the copy saved on the device after the last good read,
//   3. the copy in the app (assets/dict_catalog.json, made by
//      tool/make_dict_catalog.dart).
//
// This file has no Flutter imports, so that the tool can use it.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Address of the KOReader folder with the list files.
const String kKoreaderDictListUrl = 'https://raw.githubusercontent.com/koreader/koreader/master/frontend/ui/data/';

/// Name of the main list file, without the extension.
const String kDictListMainFile = 'dictionaries';

class CatalogEntry {
  const CatalogEntry({
    required this.name,
    required this.langIn,
    required this.langOut,
    required this.url,
    this.entries,
    this.license = '',
    this.variant,
  });

  final String name;

  /// ISO 639-3 codes, as KOReader writes them (some sources use other tags).
  final String langIn;
  final String langOut;

  /// Number of headwords, when the list gives it.
  final int? entries;
  final String license;
  final String url;

  bool get monolingual => langIn == langOut;

  /// Set by [DictCatalog] for the few dictionaries that share name and
  /// languages with another one: the file name of the archive.
  final String? variant;

  /// Name of the folder of this dictionary in the app's dictionaries folder.
  /// It has the language pair, because some names are used for two
  /// dictionaries (one for each direction).
  String get folderName =>
      safeFolderName(variant == null ? '$name ($langIn-$langOut)' : '$name ($langIn-$langOut) $variant');

  CatalogEntry withVariant(String? variant) => CatalogEntry(
    name: name,
    langIn: langIn,
    langOut: langOut,
    url: url,
    entries: entries,
    license: license,
    variant: variant,
  );

  List<Object?> toJson() => [name, langIn, langOut, entries, license, url];

  static CatalogEntry? fromJson(Object? j) {
    if (j is! List || j.length < 6) return null;
    final name = j[0], langIn = j[1], langOut = j[2], entries = j[3], license = j[4], url = j[5];
    if (name is! String || langIn is! String || langOut is! String || url is! String) return null;
    if (!isDownloadUrl(url)) return null;
    return CatalogEntry(
      name: name,
      langIn: langIn,
      langOut: langOut,
      entries: entries is int ? entries : null,
      license: license is String ? license : '',
      url: url,
    );
  }
}

bool isDownloadUrl(String url) {
  final u = Uri.tryParse(url);
  return u != null && (u.scheme == 'https' || u.scheme == 'http') && u.host.isNotEmpty;
}

/// A file or folder name without the characters that a file system refuses.
String safeFolderName(String name) {
  var s = name.replaceAll(RegExp(r'[\x00-\x1f<>:"/\\|?*]'), '_').replaceAll(RegExp(r'\s+'), ' ').trim();
  s = s.replaceAll(RegExp(r'^\.+|[. ]+$'), '');
  if (s.isEmpty) s = 'dictionary';
  // Stay below the 255 byte limit of a file name, with room for a suffix.
  while (utf8.encode(s).length > 180) {
    s = s.substring(0, s.length - 1);
  }
  return s;
}

/// Gives each entry its own folder name. Entries with the same name and
/// languages (compared without case, as some file systems do) get the file
/// name of their archive as [CatalogEntry.variant].
List<CatalogEntry> withUniqueFolders(List<CatalogEntry> entries) {
  final count = <String, int>{};
  for (final e in entries) {
    final key = e.withVariant(null).folderName.toLowerCase();
    count[key] = (count[key] ?? 0) + 1;
  }
  if (count.values.every((n) => n == 1)) return entries;
  final used = <String>{};
  return [
    for (final e in entries)
      if (count[e.withVariant(null).folderName.toLowerCase()] == 1)
        e.withVariant(null)
      else
        () {
          final file = Uri.tryParse(e.url)?.pathSegments.where((s) => s.isNotEmpty).lastOrNull ?? '';
          final base = file.replaceAll(RegExp(r'(\.tar\.[A-Za-z0-9]{1,4}|\.[A-Za-z0-9]{1,5})$'), '');
          var variant = base.isEmpty ? 'copy' : base;
          for (var n = 2; !used.add(e.withVariant(variant).folderName.toLowerCase()); n++) {
            variant = '${base.isEmpty ? 'copy' : base} $n';
          }
          return e.withVariant(variant);
        }(),
  ];
}

/// One parsed list file: its records and the list files that it names.
class LuaDictFile {
  const LuaDictFile(this.entries, this.requires);

  final List<CatalogEntry> entries;
  final List<String> requires;
}

enum _Tok { ident, string, number, symbol, end }

class _Token {
  const _Token(this.type, this.text, this.offset);

  final _Tok type;
  final String text;
  final int offset;

  bool isSymbol(String s) => type == _Tok.symbol && text == s;
  bool isIdent(String s) => type == _Tok.ident && text == s;
}

/// Reads one KOReader list file.
///
/// The parser knows only the part of Lua that these files use. It throws a
/// [FormatException] for anything else, so that a new file layout is
/// noticed and the caller can use another source.
LuaDictFile parseLuaDictFile(String text) {
  final tokens = _tokenize(text);
  var p = 0;
  _Token peek() => tokens[p];
  _Token next() => tokens[p++];
  Never fail(String what, _Token t) => throw FormatException('dictionary list: $what', text, t.offset);
  void expectSymbol(String s) {
    final t = next();
    if (!t.isSymbol(s)) fail('"$s" expected', t);
  }

  Object? value() {
    final t = next();
    switch (t.type) {
      case _Tok.string:
        return t.text;
      case _Tok.number:
        final n = num.tryParse(t.text);
        if (n == null) fail('bad number', t);
        return n;
      case _Tok.ident:
        if (t.text == 'nil') return null;
        if (t.text == 'true') return true;
        if (t.text == 'false') return false;
        if (t.text == '_') {
          // _("text"): a string that KOReader translates.
          expectSymbol('(');
          final s = next();
          if (s.type != _Tok.string) fail('string expected', s);
          expectSymbol(')');
          return s.text;
        }
        fail('value expected', t);
      default:
        fail('value expected', t);
    }
  }

  CatalogEntry record() {
    final start = peek();
    expectSymbol('{');
    final fields = <String, Object?>{};
    while (!peek().isSymbol('}')) {
      final key = next();
      if (key.type != _Tok.ident) fail('field name expected', key);
      expectSymbol('=');
      fields[key.text] = value();
      if (peek().isSymbol(',') || peek().isSymbol(';')) {
        next();
      } else if (!peek().isSymbol('}')) {
        fail('"," expected', peek());
      }
    }
    next();
    final name = fields['name'], url = fields['url'], langIn = fields['lang_in'], langOut = fields['lang_out'];
    if (name is! String || name.isEmpty) fail('record without a name', start);
    if (url is! String || !isDownloadUrl(url)) fail('record without a download address', start);
    if (langIn is! String || langOut is! String) fail('record without languages', start);
    final entries = fields['entries'];
    final license = fields['license'];
    return CatalogEntry(
      name: name,
      langIn: langIn,
      langOut: langOut,
      url: url,
      entries: entries is num ? entries.toInt() : null,
      license: license is String ? license : '',
    );
  }

  List<CatalogEntry> records() {
    expectSymbol('{');
    final out = <CatalogEntry>[];
    while (!peek().isSymbol('}')) {
      out.add(record());
      if (peek().isSymbol(',') || peek().isSymbol(';')) {
        next();
      } else if (!peek().isSymbol('}')) {
        fail('"," expected', peek());
      }
    }
    next();
    return out;
  }

  final entries = <CatalogEntry>[];
  final requires = <String>[];
  while (peek().type != _Tok.end) {
    final t = next();
    if (t.isIdent('local')) {
      final name = next();
      if (name.type != _Tok.ident) fail('name expected', name);
      expectSymbol('=');
      if (peek().isIdent('require')) {
        next();
        expectSymbol('(');
        final s = next();
        if (s.type != _Tok.string) fail('string expected', s);
        expectSymbol(')');
        final m = RegExp(r'^ui/data/([a-z0-9_]+)$').firstMatch(s.text);
        if (m != null) requires.add(m.group(1)!);
      } else if (peek().isSymbol('{')) {
        entries.addAll(records());
      } else {
        fail('table or require expected', peek());
      }
    } else if (t.isIdent('return')) {
      if (peek().isSymbol('{')) {
        entries.addAll(records());
      } else if (peek().type == _Tok.ident) {
        next();
      } else {
        fail('table or name expected', peek());
      }
    } else if (t.type == _Tok.ident) {
      // A call such as table.move(a, 1, #a, #b + 1, b): skipped.
      while (peek().isSymbol('.')) {
        next();
        final part = next();
        if (part.type != _Tok.ident) fail('name expected', part);
      }
      if (!peek().isSymbol('(')) fail('statement not known', t);
      var depth = 0;
      do {
        final c = next();
        if (c.type == _Tok.end) fail('")" expected', c);
        if (c.isSymbol('(')) depth++;
        if (c.isSymbol(')')) depth--;
        if (c.isSymbol('{') || c.isSymbol('}')) fail('statement not known', c);
      } while (depth > 0);
    } else {
      fail('statement not known', t);
    }
  }
  return LuaDictFile(entries, requires);
}

List<_Token> _tokenize(String s) {
  final out = <_Token>[];
  var i = 0;
  Never fail(String what) => throw FormatException('dictionary list: $what', s, i);
  bool isIdentStart(int c) => (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x5F;
  bool isDigit(int c) => c >= 0x30 && c <= 0x39;
  while (i < s.length) {
    final c = s.codeUnitAt(i);
    if (c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D) {
      i++;
    } else if (c == 0x2D && i + 1 < s.length && s.codeUnitAt(i + 1) == 0x2D) {
      // Comment to the end of the line. Block comments are not used.
      if (s.startsWith('--[', i)) fail('block comment');
      final end = s.indexOf('\n', i);
      i = end < 0 ? s.length : end;
    } else if (c == 0x22 || c == 0x27) {
      final start = i;
      final b = StringBuffer();
      i++;
      while (true) {
        if (i >= s.length) fail('string without an end');
        final d = s.codeUnitAt(i);
        if (d == c) break;
        if (d == 0x0A) fail('string without an end');
        if (d == 0x5C) {
          if (i + 1 >= s.length) fail('string without an end');
          final e = s[i + 1];
          switch (e) {
            case 'n':
              b.write('\n');
            case 't':
              b.write('\t');
            case '\\' || '"' || "'":
              b.write(e);
            default:
              fail('escape not known');
          }
          i += 2;
        } else {
          b.writeCharCode(d);
          i++;
        }
      }
      i++;
      out.add(_Token(_Tok.string, b.toString(), start));
    } else if (isIdentStart(c)) {
      final start = i;
      while (i < s.length && (isIdentStart(s.codeUnitAt(i)) || isDigit(s.codeUnitAt(i)))) {
        i++;
      }
      out.add(_Token(_Tok.ident, s.substring(start, i), start));
    } else if (isDigit(c)) {
      final start = i;
      while (i < s.length && (isDigit(s.codeUnitAt(i)) || s.codeUnitAt(i) == 0x2E)) {
        i++;
      }
      out.add(_Token(_Tok.number, s.substring(start, i), start));
    } else if ('{}=,;().#+-'.contains(s[i])) {
      out.add(_Token(_Tok.symbol, s[i], i));
      i++;
    } else {
      fail('character not known');
    }
  }
  out.add(_Token(_Tok.end, '', s.length));
  return out;
}

/// Language names from KOReader isolanguage.lua: lines `code = _("Name"),`.
Map<String, String> parseLuaLanguageNames(String text) {
  final out = <String, String>{};
  for (final m in RegExp(r'^\s+([a-z]{3})\s*=\s*_\("([^"]+)"\)', multiLine: true).allMatches(text)) {
    out[m.group(1)!] = m.group(2)!;
  }
  return out;
}

enum CatalogSource { network, saved, bundled }

class DictCatalog {
  DictCatalog({required List<CatalogEntry> entries, required this.languages, required this.source, this.date})
    : entries = withUniqueFolders(entries);

  /// The dictionaries. No two have the same [CatalogEntry.folderName].
  final List<CatalogEntry> entries;

  /// Language code to English name.
  final Map<String, String> languages;
  final CatalogSource source;

  /// When the list was made (bundled) or read (saved), when known.
  final DateTime? date;

  /// The name of a language. A code without a name is shown as it is.
  String languageName(String code) => languages[code] ?? code;

  /// Language names in order, each with its dictionaries. A dictionary is
  /// listed under its two languages.
  Map<String, List<CatalogEntry>> byLanguage() {
    final map = <String, List<CatalogEntry>>{};
    for (final e in entries) {
      map.putIfAbsent(languageName(e.langIn), () => []).add(e);
      if (!e.monolingual) map.putIfAbsent(languageName(e.langOut), () => []).add(e);
    }
    final names = map.keys.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return {for (final n in names) n: map[n]!};
  }

  String encode() => jsonEncode({
    'date': date?.toUtc().toIso8601String(),
    'languages': languages,
    'entries': [for (final e in entries) e.toJson()],
  });

  static DictCatalog? decode(String text, CatalogSource source, {Map<String, String>? languages}) {
    try {
      final j = jsonDecode(text) as Map<String, dynamic>;
      final entries = [for (final e in j['entries'] as List) CatalogEntry.fromJson(e)].whereType<CatalogEntry>();
      final names = <String, String>{
        for (final e in ((j['languages'] as Map?) ?? const {}).entries)
          if (e.key is String && e.value is String) e.key as String: e.value as String,
      };
      final date = j['date'];
      return DictCatalog(
        entries: entries.toList(),
        languages: languages ?? names,
        source: source,
        date: date is String ? DateTime.tryParse(date) : null,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Reads the list from the three sources.
class DictCatalogLoader {
  DictCatalogLoader({
    required this.savedFile,
    required this.loadBundled,
    HttpClient? http,
    this.baseUrl = kKoreaderDictListUrl,
    this.timeout = const Duration(seconds: 15),
  }) : _http = http ?? HttpClient();

  static const int maxFiles = 8;
  static const int maxFileBytes = 2 * 1024 * 1024;

  /// Where an accepted list from the network is kept.
  final File savedFile;

  /// The text of the list in the app (JSON).
  final Future<String> Function() loadBundled;
  final String baseUrl;
  final Duration timeout;
  final HttpClient _http;

  DictCatalog? _fromNetwork;

  /// The list. The network is read one time for each app run; after a
  /// failure the next call tries again.
  Future<DictCatalog> load() async {
    final done = _fromNetwork;
    if (done != null) return done;
    final bundled =
        DictCatalog.decode(await loadBundled(), CatalogSource.bundled) ??
        DictCatalog(entries: const [], languages: const {}, source: CatalogSource.bundled);
    try {
      final entries = await fetch();
      // A much shorter list than the one in the app is a sign of a new
      // file layout that the parser did not see.
      if (entries.isNotEmpty && entries.length * 2 >= bundled.entries.length) {
        final catalog = DictCatalog(
          entries: entries,
          languages: bundled.languages,
          source: CatalogSource.network,
          date: DateTime.now(),
        );
        try {
          await savedFile.parent.create(recursive: true);
          await savedFile.writeAsString(catalog.encode(), flush: true);
        } on FileSystemException {
          // The list is still good for this run.
        }
        return _fromNetwork = catalog;
      }
    } catch (_) {
      // Network or format failure, or a list layout that the parser did
      // not expect: use the next source.
    }
    try {
      if (await savedFile.exists()) {
        final saved = DictCatalog.decode(
          await savedFile.readAsString(),
          CatalogSource.saved,
          languages: bundled.languages,
        );
        if (saved != null && saved.entries.isNotEmpty) return saved;
      }
    } on FileSystemException {
      // Use the list in the app.
    }
    return bundled;
  }

  /// All records of the KOReader list files. Throws when a file cannot be
  /// read or parsed.
  Future<List<CatalogEntry>> fetch() async {
    final main = parseLuaDictFile(await _get('$kDictListMainFile.lua'));
    final entries = [...main.entries];
    final seen = {kDictListMainFile};
    for (final name in main.requires) {
      if (!seen.add(name)) continue;
      if (seen.length > maxFiles) throw const FormatException('dictionary list: too many files');
      entries.addAll(parseLuaDictFile(await _get('$name.lua')).entries);
    }
    return entries;
  }

  Future<String> _get(String file) async {
    Future<String> run() async {
      final req = await _http.getUrl(Uri.parse('$baseUrl$file'));
      final res = await req.close();
      if (res.statusCode != 200) {
        await res.drain<void>();
        throw HttpException('HTTP ${res.statusCode}', uri: req.uri);
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in res) {
        bytes.add(chunk);
        if (bytes.length > maxFileBytes) throw const FormatException('dictionary list: file too large');
      }
      return utf8.decode(bytes.takeBytes());
    }

    return run().timeout(timeout);
  }
}
