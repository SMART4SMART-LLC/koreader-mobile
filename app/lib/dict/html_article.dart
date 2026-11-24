// A dictionary article in HTML, shown with Flutter text widgets.
//
// The article is parsed to a tree. Block elements (paragraphs, lists,
// tables) become widgets in a column; the text between them becomes rich
// text. Styles come from defaults for each tag, the style sheet of the
// dictionary and the style attribute (see dict_css.dart).
//
// Not shown: scripts, sound, video, formulas and images from the network.
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

import 'dict_css.dart';

/// Prefix of a link to another entry of the dictionary.
const String kEntryLinkScheme = 'bword://';

class HtmlArticle extends StatefulWidget {
  const HtmlArticle({
    super.key,
    required this.html,
    required this.fallbackText,
    this.css,
    this.resDir,
    this.onEntryLink,
    this.onOtherLink,
  });

  final String html;

  /// Shown when the article cannot be built from [html].
  final String fallbackText;

  /// Style sheet of the dictionary.
  final String? css;

  /// Folder with the images of the dictionary.
  final String? resDir;

  /// A tap on a link to another entry; the argument is the word.
  final void Function(String word)? onEntryLink;

  /// A tap on a link to an address outside the dictionary.
  final void Function(String href)? onOtherLink;

  @override
  State<HtmlArticle> createState() => _HtmlArticleState();
}

class _HtmlArticleState extends State<HtmlArticle> {
  final List<GestureRecognizer> _recognizers = [];
  Widget? _built;
  _Env? _env;

  @override
  void didUpdateWidget(HtmlArticle old) {
    super.didUpdateWidget(old);
    if (old.html != widget.html || old.css != widget.css || old.resDir != widget.resDir) _built = null;
  }

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  void _disposeRecognizers() {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();
  }

  void _onLink(String href) {
    final target = resolveArticleLink(href);
    if (target == null) return;
    if (target.isEntry) {
      widget.onEntryLink?.call(target.value);
    } else {
      widget.onOtherLink?.call(target.value);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final env = _Env(
      baseSize: DefaultTextStyle.of(context).style.fontSize ?? 14,
      surface: theme.colorScheme.surface,
      linkColor: theme.colorScheme.primary,
      lineColor: theme.dividerColor,
    );
    if (_built == null || _env != env) {
      _disposeRecognizers();
      _env = env;
      try {
        _built = _Renderer(
          env: env,
          sheet: DictStyleSheet.of(widget.css),
          resDir: widget.resDir,
          onLink: _onLink,
          recognizers: _recognizers,
        ).render(widget.html);
      } catch (_) {
        // An article that cannot be built is shown as plain text.
        _disposeRecognizers();
        _built = null;
      }
      _built ??= Text(widget.fallbackText);
    }
    return _built!;
  }
}

/// Where a link in an article goes.
class ArticleLink {
  const ArticleLink.entry(this.value) : isEntry = true;
  const ArticleLink.other(this.value) : isEntry = false;

  final bool isEntry;

  /// The word of the entry, or the address.
  final String value;
}

/// Reads the href of a link. An address with "bword://" and an address
/// without a scheme are links to another entry. Null: nothing to follow.
ArticleLink? resolveArticleLink(String href) {
  final h = href.trim();
  if (h.isEmpty || h.startsWith('#')) return null;
  String decode(String s) {
    try {
      return Uri.decodeComponent(s);
    } on ArgumentError {
      return s;
    }
  }

  if (h.toLowerCase().startsWith(kEntryLinkScheme)) {
    final word = decode(h.substring(kEntryLinkScheme.length)).trim();
    return word.isEmpty ? null : ArticleLink.entry(word);
  }
  if (RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*:').hasMatch(h)) return ArticleLink.other(h);
  final word = decode(h.split('#').first).trim();
  return word.isEmpty ? null : ArticleLink.entry(word);
}

/// Values of the theme that the article depends on.
@immutable
class _Env {
  const _Env({required this.baseSize, required this.surface, required this.linkColor, required this.lineColor});

  final double baseSize;
  final Color surface;
  final Color linkColor;
  final Color lineColor;

  @override
  bool operator ==(Object other) =>
      other is _Env &&
      other.baseSize == baseSize &&
      other.surface == surface &&
      other.linkColor == linkColor &&
      other.lineColor == lineColor;

  @override
  int get hashCode => Object.hash(baseSize, surface, linkColor, lineColor);
}

/// Contrast ratio of two colors (WCAG): 1 for the same color, 21 for black
/// on white.
double contrastRatio(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

/// The text color to use for [color] (null: the default) on [background]
/// (null: the page). A color that is hard to read is replaced: on the page
/// by the default text color, on a colored background by black or white.
Color? readableTextColor(Color? color, Color? background, Color surface) {
  const minContrast = 3.0;
  if (background != null) {
    if (color != null && contrastRatio(color, background) >= minContrast) return color;
    return background.computeLuminance() > 0.4 ? const Color(0xDD000000) : const Color(0xFFFFFFFF);
  }
  if (color == null) return null;
  return contrastRatio(color, surface) >= minContrast ? color : null;
}

/// Text style that children take over from their parent.
@immutable
class _Txt {
  const _Txt({
    this.bold = false,
    this.italic = false,
    this.underline = false,
    this.strike = false,
    this.mono = false,
    this.scale = 1,
    this.color,
    this.background,
    this.link,
  });

  final bool bold;
  final bool italic;
  final bool underline;
  final bool strike;
  final bool mono;
  final double scale;
  final Color? color;
  final Color? background;
  final String? link;

  _Txt copyWith({
    bool? bold,
    bool? italic,
    bool? underline,
    bool? strike,
    bool? mono,
    double? scale,
    Color? color,
    Color? background,
    String? link,
  }) => _Txt(
    bold: bold ?? this.bold,
    italic: italic ?? this.italic,
    underline: underline ?? this.underline,
    strike: strike ?? this.strike,
    mono: mono ?? this.mono,
    scale: scale ?? this.scale,
    color: color ?? this.color,
    background: background ?? this.background,
    link: link ?? this.link,
  );
}

class _Block {
  const _Block(this.widget, {this.top = 0, this.bottom = 0});

  final Widget widget;

  /// Space above and below. Between two blocks the larger value is used.
  final double top;
  final double bottom;
}

/// Collects the content of one container: text runs become paragraphs
/// between the block children.
class _Flow {
  _Flow(this.dir);

  final TextDirection? dir;
  final List<_Block> blocks = [];
  final List<InlineSpan> _spans = [];
  bool _space = true;
  bool _content = false;

  static final RegExp _whiteSpace = RegExp(r'[ \t\r\n\f]+');

  void text(String raw, TextStyle? style, GestureRecognizer? recognizer) {
    var t = raw.replaceAll(_whiteSpace, ' ');
    if (_space && t.startsWith(' ')) t = t.substring(1);
    if (t.isEmpty) return;
    _spans.add(TextSpan(text: t, style: style, recognizer: recognizer));
    _space = t.endsWith(' ');
    if (t.trim().isNotEmpty) _content = true;
  }

  void lineBreak() {
    if (!_content && blocks.isEmpty && _spans.isEmpty) return;
    _spans.add(const TextSpan(text: '\n'));
    _space = true;
  }

  void inline(InlineSpan span) {
    _spans.add(span);
    _space = false;
    _content = true;
  }

  void flush() {
    if (_content) {
      // Line breaks at the end of a paragraph add no line.
      while (_spans.isNotEmpty && _spans.last is TextSpan && (_spans.last as TextSpan).text == '\n') {
        _spans.removeLast();
      }
      blocks.add(_Block(Text.rich(TextSpan(children: List.of(_spans)), textDirection: dir)));
    }
    _spans.clear();
    _space = true;
    _content = false;
  }

  void block(_Block b) {
    flush();
    blocks.add(b);
  }

  double get firstTop => blocks.isEmpty ? 0 : blocks.first.top;
  double get lastBottom => blocks.isEmpty ? 0 : blocks.last.bottom;

  /// The blocks in a column. Null when there is no content.
  Widget? build() {
    flush();
    if (blocks.isEmpty) return null;
    if (blocks.length == 1) return blocks.single.widget;
    final children = <Widget>[];
    for (var i = 0; i < blocks.length; i++) {
      if (i > 0) {
        final gap = math.max(blocks[i - 1].bottom, blocks[i].top);
        if (gap > 0) children.add(SizedBox(height: gap));
      }
      children.add(blocks[i].widget);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      textDirection: dir,
      children: children,
    );
  }
}

class _Renderer {
  _Renderer({
    required this.env,
    required this.sheet,
    required this.resDir,
    required this.onLink,
    required this.recognizers,
  });

  final _Env env;
  final DictStyleSheet sheet;
  final String? resDir;
  final void Function(String href) onLink;
  final List<GestureRecognizer> recognizers;

  static const _dropped = {
    'script', 'style', 'head', 'title', 'meta', 'link', 'audio', 'video', 'source', 'track', 'object', 'embed', //
    'iframe', 'svg', 'math', 'template', 'noscript', 'canvas', 'input', 'button', 'select', 'textarea',
  };
  static const _blockTags = {
    'p', 'div', 'section', 'article', 'header', 'footer', 'main', 'aside', 'nav', 'figure', 'figcaption', //
    'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'ul', 'ol', 'li', 'dl', 'dt', 'dd', 'blockquote', 'pre', 'address',
    'table', 'thead', 'tbody', 'tfoot', 'tr', 'td', 'th', 'caption', 'center', 'details', 'summary', 'hr',
  };
  static const _headingScale = {'h1': 1.5, 'h2': 1.35, 'h3': 1.2, 'h4': 1.1, 'h5': 1.0, 'h6': 0.9};

  double get em => env.baseSize;

  Widget render(String html) {
    final fragment = html_parser.parseFragment(html);
    final flow = _Flow(null);
    _walk(fragment, const _Txt(), flow, const []);
    return flow.build() ?? const SizedBox.shrink();
  }

  TextStyle? _style(_Txt t) {
    final color = readableTextColor(t.link != null ? env.linkColor : t.color, t.background, env.surface);
    final decorations = [if (t.underline) TextDecoration.underline, if (t.strike) TextDecoration.lineThrough];
    if (!t.bold &&
        !t.italic &&
        !t.mono &&
        t.scale == 1 &&
        color == null &&
        t.background == null &&
        decorations.isEmpty) {
      return null;
    }
    return TextStyle(
      fontWeight: t.bold ? FontWeight.w700 : null,
      fontStyle: t.italic ? FontStyle.italic : null,
      fontFamily: t.mono ? 'monospace' : null,
      fontSize: t.scale == 1 ? null : env.baseSize * t.scale,
      color: color,
      backgroundColor: t.background,
      decoration: decorations.isEmpty ? null : TextDecoration.combine(decorations),
    );
  }

  GestureRecognizer? _recognizer(String? link) {
    if (link == null) return null;
    final r = TapGestureRecognizer()..onTap = () => onLink(link);
    recognizers.add(r);
    return r;
  }

  void _walk(dom.Node parent, _Txt txt, _Flow flow, List<CssElement> path) {
    for (final node in parent.nodes) {
      if (node is dom.Text) {
        flow.text(node.text, _style(txt), _recognizer(txt.link));
      } else if (node is dom.Element) {
        _element(node, txt, flow, path);
      }
    }
  }

  /// The text style of [e], from its parent style [txt], the tag and the
  /// declarations.
  _Txt _apply(_Txt txt, String tag, dom.Element e, Map<String, String> decl) {
    var t = txt;
    switch (tag) {
      case 'b' || 'strong' || 'th' || 'dt' || 'h1' || 'h2' || 'h3' || 'h4' || 'h5' || 'h6':
        t = t.copyWith(bold: true, scale: t.scale * (_headingScale[tag] ?? 1));
      case 'i' || 'em' || 'cite' || 'var' || 'dfn' || 'address':
        t = t.copyWith(italic: true);
      case 'u' || 'ins':
        t = t.copyWith(underline: true);
      case 's' || 'strike' || 'del':
        t = t.copyWith(strike: true);
      case 'code' || 'kbd' || 'tt' || 'samp' || 'pre':
        t = t.copyWith(mono: true);
      case 'small' || 'sup' || 'sub':
        t = t.copyWith(scale: t.scale * (tag == 'small' ? 0.83 : 0.75));
      case 'big':
        t = t.copyWith(scale: t.scale * 1.17);
      case 'mark':
        t = t.copyWith(background: const Color(0xFFFFF59D));
      case 'a':
        final href = e.attributes['href'];
        if (href != null && resolveArticleLink(href) != null) t = t.copyWith(link: href);
      case 'font':
        final c = parseCssColor(e.attributes['color']);
        if (c != null) t = t.copyWith(color: Color(c));
    }

    final weight = decl['font-weight'];
    if (weight != null) {
      final n = int.tryParse(weight);
      if (weight == 'bold' || weight == 'bolder' || (n != null && n >= 600)) t = t.copyWith(bold: true);
      if (weight == 'normal' || weight == 'lighter' || (n != null && n < 600)) t = t.copyWith(bold: false);
    }
    final fontStyle = decl['font-style'];
    if (fontStyle != null) t = t.copyWith(italic: fontStyle == 'italic' || fontStyle == 'oblique');
    final decoration = decl['text-decoration'] ?? decl['text-decoration-line'];
    if (decoration != null) {
      if (decoration.contains('none')) t = t.copyWith(underline: false, strike: false);
      if (decoration.contains('underline')) t = t.copyWith(underline: true);
      if (decoration.contains('line-through')) t = t.copyWith(strike: true);
    }
    final color = parseCssColor(decl['color']);
    if (color != null) t = t.copyWith(color: Color(color));
    final background = parseCssColor(decl['background-color']) ?? parseCssColor(decl['background']);
    if (background != null && (background >> 24) != 0) t = t.copyWith(background: Color(background));
    final scale = parseCssFontScale(decl['font-size'], t.scale);
    if (scale != null) t = t.copyWith(scale: scale);
    return t;
  }

  static TextDirection? _direction(dom.Element e, Map<String, String> decl) {
    final d = (e.attributes['dir'] ?? decl['direction'])?.trim().toLowerCase();
    return switch (d) {
      'rtl' => TextDirection.rtl,
      'ltr' => TextDirection.ltr,
      _ => null,
    };
  }

  void _element(dom.Element e, _Txt parentTxt, _Flow flow, List<CssElement> parentPath) {
    final tag = (e.localName ?? '').toLowerCase();
    if (_dropped.contains(tag)) return;
    final path = [...parentPath, CssElement(tag, e.classes.toSet())];
    final decl = sheet.declarationsFor(path, e.attributes['style']);
    final display = decl['display']?.toLowerCase();
    if (display == 'none') return;
    final txt = _apply(parentTxt, tag, e, decl);

    switch (tag) {
      case 'br':
        flow.lineBreak();
        return;
      case 'hr':
        flow.block(
          _Block(
            Divider(height: 1, thickness: 1, color: env.lineColor),
            top: em * 0.5,
            bottom: em * 0.5,
          ),
        );
        return;
      case 'img':
        final image = _image(e);
        if (image != null) flow.inline(image);
        return;
    }

    final block = switch (display) {
      null => _blockTags.contains(tag),
      'inline' || 'inline-block' || 'contents' => false,
      _ => true,
    };
    if (!block) {
      if ((tag == 'sup' || tag == 'sub') && e.nodes.every((n) => n is dom.Text)) {
        final text = e.text.replaceAll(RegExp(r'\s+'), ' ').trim();
        if (text.isEmpty) return;
        final size = env.baseSize * txt.scale;
        flow.inline(
          WidgetSpan(
            alignment: PlaceholderAlignment.baseline,
            baseline: TextBaseline.alphabetic,
            child: Transform.translate(
              offset: Offset(0, tag == 'sup' ? -size * 0.45 : size * 0.2),
              child: Text.rich(TextSpan(text: text, style: _style(txt), recognizer: _recognizer(txt.link))),
            ),
          ),
        );
        return;
      }
      _walk(e, txt, flow, path);
      return;
    }

    final dir = _direction(e, decl) ?? flow.dir;
    final Widget? content;
    // Space that the first and the last child ask for. It moves out of
    // the block, as margins do in a browser.
    var innerTop = 0.0, innerBottom = 0.0;
    switch (tag) {
      case 'ul' || 'ol':
        content = _list(e, tag == 'ol', txt, dir, path, decl);
      case 'table':
        content = _table(e, txt, dir, path);
      default:
        final child = _Flow(dir);
        _walk(e, txt, child, path);
        content = child.build();
        innerTop = child.firstTop;
        innerBottom = child.lastBottom;
    }
    if (content == null) return;
    final box = _boxOf(tag, decl, txt);
    flow.block(
      _Block(
        box.indent > 0
            ? Padding(
                padding: EdgeInsetsDirectional.only(start: box.indent),
                child: content,
              )
            : content,
        top: math.max(box.top, innerTop),
        bottom: math.max(box.bottom, innerBottom),
      ),
    );
  }

  /// Space above and below a block and its indent, from the tag and the
  /// margin and padding declarations.
  ({double top, double bottom, double indent}) _boxOf(String tag, Map<String, String> decl, _Txt txt) {
    final size = em * txt.scale;
    var top = 0.0, bottom = 0.0, indent = 0.0;
    switch (tag) {
      case 'p' || 'blockquote' || 'pre' || 'figure':
        top = bottom = size * 0.5;
      case 'h1' || 'h2' || 'h3' || 'h4' || 'h5' || 'h6':
        top = size * 0.6;
        bottom = size * 0.3;
      case 'ul' || 'ol' || 'dl' || 'table':
        top = bottom = size * 0.3;
    }
    if (tag == 'blockquote' || tag == 'dd' || tag == 'figure') indent = size * 1.4;

    final margin = parseCssBox(decl['margin'], size);
    final padding = parseCssBox(decl['padding'], size);
    double? pick(String name, double? shorthand) => parseCssLength(decl[name], size) ?? shorthand;
    final marginTop = pick('margin-top', margin[0]);
    final marginBottom = pick('margin-bottom', margin[2]);
    final paddingTop = pick('padding-top', padding[0]) ?? 0;
    final paddingBottom = pick('padding-bottom', padding[2]) ?? 0;
    if (marginTop != null || paddingTop > 0) top = math.max(0, marginTop ?? top) + math.max(0, paddingTop);
    if (marginBottom != null || paddingBottom > 0) {
      bottom = math.max(0, marginBottom ?? bottom) + math.max(0, paddingBottom);
    }
    // A list keeps its own indent: the column of the markers.
    if (tag != 'ul' && tag != 'ol') {
      final marginStart = pick('margin-inline-start', null) ?? pick('margin-left', margin[3]);
      final paddingStart = pick('padding-inline-start', null) ?? pick('padding-left', padding[3]) ?? 0;
      if (marginStart != null || paddingStart > 0) {
        indent = math.max(0, marginStart ?? indent) + math.max(0, paddingStart);
      }
    }
    // A wrong value must not push the text off the screen.
    return (top: math.min(top, size * 3), bottom: math.min(bottom, size * 3), indent: math.min(indent, size * 6));
  }

  static String _alpha(int n, {bool upper = false}) {
    var s = '';
    var v = n;
    while (v > 0) {
      v--;
      s = String.fromCharCode((upper ? 0x41 : 0x61) + v % 26) + s;
      v ~/= 26;
    }
    return s.isEmpty ? '$n' : s;
  }

  Widget? _list(
    dom.Element list,
    bool ordered,
    _Txt txt,
    TextDirection? dir,
    List<CssElement> path,
    Map<String, String> listDecl,
  ) {
    final out = _Flow(dir);
    var number = int.tryParse(list.attributes['start'] ?? '') ?? 1;
    final listType = (listDecl['list-style-type'] ?? listDecl['list-style'])?.toLowerCase();
    for (final node in list.nodes) {
      if (node is! dom.Element) continue; // Text between the items is white space.
      final tag = (node.localName ?? '').toLowerCase();
      if (tag != 'li') {
        _element(node, txt, out, path);
        continue;
      }
      final itemPath = [...path, CssElement(tag, node.classes.toSet())];
      final decl = sheet.declarationsFor(itemPath, node.attributes['style']);
      if (decl['display']?.toLowerCase() == 'none') continue;
      final itemTxt = _apply(txt, tag, node, decl);
      number = int.tryParse(node.attributes['value'] ?? '') ?? number;
      final type = (decl['list-style-type'] ?? decl['list-style'])?.toLowerCase() ?? listType;
      final String? marker;
      if (type != null && type.contains('none')) {
        marker = null;
      } else if (type != null && type.contains('lower-alpha') || type == 'lower-latin') {
        marker = '${_alpha(number)}.';
      } else if (type != null && type.contains('upper-alpha') || type == 'upper-latin') {
        marker = '${_alpha(number, upper: true)}.';
      } else if (type != null && type.contains('decimal')) {
        marker = '$number.';
      } else if (type != null && (type.contains('disc') || type.contains('circle') || type.contains('square'))) {
        marker = '•';
      } else {
        marker = ordered ? '$number.' : '•';
      }
      number++;

      final item = _Flow(_direction(node, decl) ?? dir);
      _walk(node, itemTxt, item, itemPath);
      final content = item.build();
      if (content == null) continue;
      final size = em * itemTxt.scale;
      out.block(
        _Block(
          marker == null
              ? content
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  textDirection: dir,
                  children: [
                    SizedBox(
                      width: size * (ordered ? 2.0 : 1.2),
                      child: Padding(
                        padding: EdgeInsetsDirectional.only(end: size * 0.35),
                        child: Text(
                          marker,
                          textAlign: TextAlign.end,
                          style: _style(_Txt(bold: itemTxt.bold, scale: itemTxt.scale, color: itemTxt.color)),
                        ),
                      ),
                    ),
                    Expanded(child: content),
                  ],
                ),
          top: size * 0.1,
          bottom: size * 0.1,
        ),
      );
    }
    return out.build();
  }

  Widget? _table(dom.Element table, _Txt txt, TextDirection? dir, List<CssElement> path) {
    final rows = <List<Widget>>[];
    void row(dom.Element tr, List<CssElement> trPath) {
      final cells = <Widget>[];
      for (final cell in tr.children) {
        final tag = (cell.localName ?? '').toLowerCase();
        if (tag != 'td' && tag != 'th') continue;
        final cellPath = [...trPath, CssElement(tag, cell.classes.toSet())];
        final decl = sheet.declarationsFor(cellPath, cell.attributes['style']);
        if (decl['display']?.toLowerCase() == 'none') continue;
        final flow = _Flow(_direction(cell, decl) ?? dir);
        _walk(cell, _apply(txt, tag, cell, decl), flow, cellPath);
        cells.add(Padding(padding: const EdgeInsets.all(4), child: flow.build() ?? const SizedBox.shrink()));
      }
      if (cells.isNotEmpty) rows.add(cells);
    }

    for (final child in table.children) {
      final tag = (child.localName ?? '').toLowerCase();
      final childPath = [...path, CssElement(tag, child.classes.toSet())];
      if (tag == 'tr') {
        row(child, childPath);
      } else if (tag == 'thead' || tag == 'tbody' || tag == 'tfoot') {
        for (final tr in child.children) {
          if ((tr.localName ?? '').toLowerCase() == 'tr') {
            row(tr, [...childPath, CssElement('tr', tr.classes.toSet())]);
          }
        }
      }
    }
    if (rows.isEmpty) return null;
    final columns = rows.map((r) => r.length).reduce(math.max);
    return Table(
      border: TableBorder.all(color: env.lineColor, width: 0.5),
      defaultVerticalAlignment: TableCellVerticalAlignment.top,
      textDirection: dir,
      children: [
        for (final r in rows)
          TableRow(children: [...r, for (var i = r.length; i < columns; i++) const SizedBox.shrink()]),
      ],
    );
  }

  /// An image from the image folder of the dictionary. Null for all other
  /// sources.
  InlineSpan? _image(dom.Element e) {
    final dir = resDir;
    final src = e.attributes['src']?.trim();
    if (dir == null || src == null || src.isEmpty) return null;
    if (src.contains(':') || src.startsWith('/') || src.startsWith('\\')) return null;
    String name;
    try {
      name = Uri.decodeComponent(src.split('?').first.split('#').first);
    } on ArgumentError {
      name = src;
    }
    final parts = name.split(RegExp(r'[/\\]'));
    if (parts.any((p) => p == '..' || p.isEmpty)) return null;
    final file = File('$dir/${parts.join('/')}');
    if (!file.existsSync()) return null;
    double? size(String attr) {
      final v = double.tryParse((e.attributes[attr] ?? '').replaceAll('px', '').trim());
      return v != null && v > 0 && v < 2000 ? v : null;
    }

    return WidgetSpan(
      alignment: PlaceholderAlignment.middle,
      child: Image.file(
        file,
        width: size('width'),
        height: size('height'),
        errorBuilder: (_, _, _) => const SizedBox.shrink(),
      ),
    );
  }
}
