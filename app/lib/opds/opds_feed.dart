// OPDS 1.x (Atom) feed model and parser. Link handling follows
// koreader/plugins/opds.koplugin/opdsbrowser.lua:
//   catalog_type     application/atom+xml
//   search_type      application/opensearchdescription+xml
//   acquisition_rel  ^http://opds-spec.org/acquisition
//   thumbnail_rel    http://opds-spec.org/image/thumbnail (and .../thumbnail)
//   image_rel        http://opds-spec.org/image (and .../cover)
import 'package:html/parser.dart' as html_parser;
import 'package:xml/xml.dart';

import '../library/book_formats.dart';

class OpdsLink {
  const OpdsLink({required this.href, this.rel = '', this.type = '', this.title = ''});

  final String href;
  final String rel;
  final String type;
  final String title;

  bool get isAcquisition => rel.startsWith('http://opds-spec.org/acquisition');
  bool get isCatalog => type.contains('application/atom+xml') || type.contains('opds-catalog');

  /// A link that says it leads to a web page (parameters such as charset
  /// are ignored).
  bool get isHtml => type.split(';').first.trim().toLowerCase() == 'text/html';
  bool get isThumbnail => rel == 'http://opds-spec.org/image/thumbnail' || rel == 'http://opds-spec.org/thumbnail';
  bool get isImage => rel == 'http://opds-spec.org/image' || rel == 'http://opds-spec.org/cover';
}

/// One downloadable format of a book.
class OpdsAcquisition {
  const OpdsAcquisition({required this.href, required this.type, this.title = ''});

  final String href;
  final String type;
  final String title;

  /// The format when the reader opens it, else null.
  BookFormat? get format => formatOfMimeType(type);

  /// Short label for the format, for example EPUB or FB2.
  String get label {
    final f = format;
    if (f != null) return f.label;
    // Formats that the reader does not open.
    final t = type.toLowerCase();
    if (t.contains('pdf')) return 'PDF';
    if (t.contains('mobi8') || t.contains('azw')) return 'AZW3';
    if (t.contains('djvu')) return 'DJVU';
    if (t.contains('cbz') || t.contains('comic')) return 'CBZ';
    final slash = t.lastIndexOf('/');
    return slash >= 0 ? t.substring(slash + 1).toUpperCase() : t.toUpperCase();
  }

  bool get isSupported => format != null;

  /// File extension for the download.
  String get extension => format?.extension ?? '';
}

class OpdsEntry {
  const OpdsEntry({
    required this.id,
    required this.title,
    this.authors = const [],
    this.summary = '',
    this.navigationHref,
    this.acquisitions = const [],
    this.thumbnailHref,
    this.imageHref,
    this.updated,
  });

  final String id;
  final String title;
  final List<String> authors;
  final String summary;

  /// Link to a sub-catalog, for navigation entries.
  final String? navigationHref;
  final List<OpdsAcquisition> acquisitions;
  final String? thumbnailHref;
  final String? imageHref;
  final String? updated;

  bool get isBook => acquisitions.isNotEmpty;
}

class OpdsFeed {
  const OpdsFeed({
    required this.title,
    required this.entries,
    this.nextHref,
    this.searchDescriptionHref,
    this.searchTemplate,
  });

  final String title;
  final List<OpdsEntry> entries;
  final String? nextHref;

  /// OpenSearch description document (to fetch for the template).
  final String? searchDescriptionHref;

  /// Search URL with {searchTerms}, when the feed gives one directly.
  final String? searchTemplate;

  bool get hasSearch => searchDescriptionHref != null || searchTemplate != null;
}

class OpdsParseException implements Exception {
  OpdsParseException(this.message);

  final String message;

  @override
  String toString() => message;
}

String _resolve(Uri base, String href) {
  // Keep {searchTerms} placeholders as they are.
  final protected = href.replaceAll('{', '%7B').replaceAll('}', '%7D');
  return base.resolve(protected).toString().replaceAll('%7B', '{').replaceAll('%7D', '}');
}

Iterable<XmlElement> _children(XmlElement e, String local) => e.childElements.where((c) => c.name.local == local);

String _text(XmlElement e, String local) {
  final c = _children(e, local).firstOrNull;
  return c?.innerText.trim() ?? '';
}

List<OpdsLink> _links(XmlElement e, Uri base) => [
  for (final l in _children(e, 'link'))
    if ((l.getAttribute('href') ?? '').isNotEmpty)
      OpdsLink(
        href: _resolve(base, l.getAttribute('href')!),
        rel: l.getAttribute('rel') ?? '',
        type: l.getAttribute('type') ?? '',
        title: l.getAttribute('title') ?? '',
      ),
];

final RegExp _descriptionOpen = RegExp(r'<((?:[A-Za-z_][\w.-]*:)?(?:content|summary))\b([^<>]*)>');
final RegExp _cdata = RegExp(r'<!\[CDATA\[(.*?)\]\]>', dotAll: true);

String _escapeMarkup(String s) => s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');

/// Makes the body of each content and summary element plain text for the
/// XML parser: the markup in it is escaped. A description holds HTML or
/// XHTML from the catalog data, and an error in it (an unclosed tag, a bad
/// attribute) must not stop the whole page. KOReader does the same
/// (opds.koplugin/opdsparser.lua). After the parse the element text is the
/// body as the catalog wrote it: real tags as tags, escaped markup still
/// escaped. [stripHtml] makes plain text from it.
String descriptionsAsText(String xml) {
  final out = StringBuffer();
  var pos = 0;
  for (final open in _descriptionOpen.allMatches(xml)) {
    if (open.start < pos) continue; // inside a body that is done
    // An empty element has no body. (A search for its end tag would run
    // into the next entry.)
    if (open.group(2)!.trimRight().endsWith('/')) continue;
    final close = RegExp('</${RegExp.escape(open.group(1)!)}\\s*>').firstMatch(xml.substring(open.end));
    if (close == null) break;
    final bodyEnd = open.end + close.start;
    out.write(xml.substring(pos, open.end));
    var from = open.end;
    for (final c in _cdata.allMatches(xml.substring(open.end, bodyEnd))) {
      out.write(_escapeMarkup(xml.substring(from, open.end + c.start)));
      // A CDATA section is text as it is: the same as escaped markup.
      out.write(_escapeMarkup(_escapeMarkup(c.group(1)!)));
      from = open.end + c.end;
    }
    out.write(_escapeMarkup(xml.substring(from, bodyEnd)));
    pos = bodyEnd;
  }
  out.write(xml.substring(pos));
  return out.toString();
}

/// Parses an Atom OPDS feed. [url] is the feed address, for relative links.
OpdsFeed parseOpdsFeed(String xml, String url) {
  final XmlDocument doc;
  try {
    doc = XmlDocument.parse(descriptionsAsText(xml));
  } on XmlException catch (e) {
    throw OpdsParseException('The catalog sent a page with errors.\n(${e.message})');
  }
  final feed = doc.rootElement;
  if (feed.name.local != 'feed') {
    throw OpdsParseException('This is not an OPDS catalog (no Atom feed).');
  }
  final base = Uri.parse(url);
  final feedLinks = _links(feed, base);
  String? next;
  String? osd;
  String? template;
  for (final l in feedLinks) {
    if (l.rel == 'next') next ??= l.href;
    if (l.rel == 'search') {
      if (l.type.contains('opensearchdescription')) {
        osd ??= l.href;
      } else if (l.href.contains('{searchTerms}')) {
        template ??= l.href;
      }
    }
  }

  final entries = <OpdsEntry>[];
  for (final e in _children(feed, 'entry')) {
    final links = _links(e, base);
    final acquisitions = [
      for (final l in links)
        if (l.isAcquisition && !l.rel.endsWith('/borrow')) OpdsAcquisition(href: l.href, type: l.type, title: l.title),
    ];
    String? nav;
    if (acquisitions.isEmpty) {
      for (final l in links) {
        if (l.isCatalog || l.rel == 'subsection' || l.rel == 'http://opds-spec.org/subsection') {
          nav = l.href;
          break;
        }
      }
      // More lenient than KOReader: an entry with nothing else opens a link
      // without rel that says it is a web page. ManyBooks labels the link of
      // a search result this way, though it leads to a catalog page. A link
      // with a rel (alternate: the web page of a book) is never taken.
      nav ??= links.where((l) => l.rel.isEmpty && l.isHtml).firstOrNull?.href;
    }
    final content = _text(e, 'content');
    entries.add(
      OpdsEntry(
        id: _text(e, 'id'),
        title: _text(e, 'title'),
        authors: [for (final a in _children(e, 'author')) _text(a, 'name')].where((n) => n.isNotEmpty).toList(),
        summary: content.isNotEmpty ? content : _text(e, 'summary'),
        navigationHref: nav,
        acquisitions: acquisitions,
        thumbnailHref: links.where((l) => l.isThumbnail).firstOrNull?.href,
        imageHref: links.where((l) => l.isImage).firstOrNull?.href,
        updated: _text(e, 'updated'),
      ),
    );
  }
  return OpdsFeed(
    title: _text(feed, 'title'),
    entries: entries,
    nextHref: next,
    searchDescriptionHref: osd,
    searchTemplate: template,
  );
}

/// Reads the Atom search template from an OpenSearch description document.
String? parseOpenSearchTemplate(String xml, String url) {
  final XmlDocument doc;
  try {
    doc = XmlDocument.parse(xml);
  } on XmlException {
    return null;
  }
  final base = Uri.parse(url);
  String? any;
  for (final u in doc.rootElement.childElements.where((c) => c.name.local == 'Url')) {
    final t = u.getAttribute('template');
    if (t == null) continue;
    final type = u.getAttribute('type') ?? '';
    final resolved = _resolve(base, t);
    if (type.contains('atom')) return resolved;
    any ??= resolved;
  }
  return any;
}

final RegExp _scriptOrStyle = RegExp(r'<(script|style)\b[^>]*>.*?</\1\s*>', caseSensitive: false, dotAll: true);
final RegExp _comment = RegExp(r'<!--.*?-->', dotAll: true);
final RegExp _tag = RegExp(r'</?[A-Za-z!][^>]*>');

/// The start or end tag of an element that a browser shows with space
/// above and below it: it gives an empty line.
final RegExp _paragraphTag = RegExp(r'</?(?:p|h[1-6]|blockquote)\b[^>]*>', caseSensitive: false);

/// The start or end tag of another element that starts a new line.
final RegExp _blockTag = RegExp(
  r'</?(?:div|li|ul|ol|dl|dt|dd|tr|table|pre|section|article|header|footer|hr)\b[^>]*>',
  caseSensitive: false,
);

// Marks for the two kinds of break while the tags are removed (Unicode
// private use characters; they never leave [_stripOnce]).
const String _lineMark = '\uE000';
const String _paragraphMark = '\uE001';

/// Tags next to each other and the source white space around them give
/// one break, as in a browser: an empty line if one of them is a
/// paragraph tag, else a new line.
final RegExp _breakRun = RegExp('[ \\t\\r\\n]*[$_lineMark$_paragraphMark][$_lineMark$_paragraphMark \\t\\r\\n]*');

/// Decodes all character references of HTML: the named ones (&mdash;,
/// &eacute;), the numbered ones (&#34;, &#x2019;), the ones without the
/// closing semicolon that browsers accept, and the old Windows numbers
/// (&#150;). The HTML parser does this as a browser does. Each "<" is
/// escaped first, so the parser sees only text and never a tag. A
/// non-breaking space becomes a normal space.
String _decodeReferences(String s) {
  if (!s.contains('&')) return s;
  final text = html_parser.parseFragment(s.replaceAll('<', '&lt;')).text ?? '';
  return text.replaceAll('\u00A0', ' ');
}

String _stripOnce(String s) => _decodeReferences(
  s
      // A script or a style sheet is not text: it goes with its body.
      .replaceAll(_scriptOrStyle, '')
      .replaceAll(_comment, '')
      .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
      .replaceAll(_paragraphTag, _paragraphMark)
      .replaceAll(_blockTag, _lineMark)
      .replaceAll(_tag, '')
      .replaceAllMapped(_breakRun, (m) => m[0]!.contains(_paragraphMark) ? '\n\n' : '\n'),
);

/// Plain text from a description as the catalog wrote it (see
/// [descriptionsAsText]). The first pass removes the real tags and decodes
/// the text once. Escaped markup (Atom type "html", or markup that a
/// catalog escaped a second time) is then tags, and a second pass removes
/// it: the text of a description never shows tags or script source.
/// Spaces at the start and end of each line go (the indent of the HTML
/// source), and a run of spaces becomes one space.
String stripHtml(String s) {
  var out = _stripOnce(s);
  if (_tag.hasMatch(out)) out = _stripOnce(out);
  return out
      .replaceAll(RegExp(r'[ \t]+'), ' ')
      .replaceAll(RegExp(r' ?\n ?'), '\n')
      .replaceAll(RegExp(r'\n{3,}'), '\n\n')
      .trim();
}
