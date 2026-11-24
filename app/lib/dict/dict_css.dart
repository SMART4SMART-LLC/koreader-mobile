// A small style sheet reader for dictionary articles.
//
// It knows the part of CSS that dictionaries use for text: rules with tag
// and class selectors (alone, together, and with ancestors) and plain
// "property: value" declarations. All other rules are skipped: @font-face,
// @media, attribute selectors, pseudo classes and ids.
//
// This file has no Flutter imports.

/// One element on the path from the article root: its tag and classes.
class CssElement {
  const CssElement(this.tag, this.classes);

  final String tag;
  final Set<String> classes;
}

/// A tag with classes, for example "span.label". A null tag fits all tags.
class CssCompound {
  const CssCompound(this.tag, this.classes);

  final String? tag;
  final List<String> classes;

  bool matches(CssElement e) => (tag == null || tag == e.tag) && classes.every(e.classes.contains);
}

class CssRule {
  const CssRule(this.chain, this.declarations, this.order);

  /// Ancestors first; the last part is the element that gets the style.
  final List<CssCompound> chain;
  final Map<String, String> declarations;
  final int order;

  /// Classes count more than tags, as in CSS.
  int get specificity {
    var s = 0;
    for (final c in chain) {
      s += c.classes.length * 100 + (c.tag == null ? 0 : 1);
    }
    return s;
  }

  /// [path] is the element with its ancestors, the root first.
  bool matches(List<CssElement> path) {
    if (path.isEmpty || !chain.last.matches(path.last)) return false;
    var p = path.length - 2;
    for (var c = chain.length - 2; c >= 0; c--) {
      while (p >= 0 && !chain[c].matches(path[p])) {
        p--;
      }
      if (p < 0) return false;
      p--;
    }
    return true;
  }
}

class DictStyleSheet {
  const DictStyleSheet(this.rules);

  static const DictStyleSheet empty = DictStyleSheet([]);

  final List<CssRule> rules;

  static final Map<String, DictStyleSheet> _cache = {};

  /// The parsed sheet. The last sheets are kept, because all articles of a
  /// dictionary use the same one.
  static DictStyleSheet of(String? css) {
    if (css == null || css.isEmpty) return empty;
    final hit = _cache[css];
    if (hit != null) return hit;
    if (_cache.length >= 8) _cache.remove(_cache.keys.first);
    return _cache[css] = parse(css);
  }

  static DictStyleSheet parse(String css) {
    final text = css.replaceAll(RegExp(r'/\*.*?\*/', dotAll: true), ' ');
    final rules = <CssRule>[];
    var i = 0;
    while (i < text.length) {
      final open = text.indexOf('{', i);
      if (open < 0) break;
      var prelude = text.substring(i, open).trim();
      // An at-rule without a block, for example @import "a.css";
      while (prelude.startsWith('@') && prelude.contains(';')) {
        prelude = prelude.substring(prelude.indexOf(';') + 1).trim();
      }
      // The end of the block. A block can hold other blocks (@media).
      var depth = 1;
      var close = open + 1;
      while (close < text.length && depth > 0) {
        final c = text[close];
        if (c == '{') depth++;
        if (c == '}') depth--;
        close++;
      }
      final body = text.substring(open + 1, depth == 0 ? close - 1 : close);
      i = close;
      if (prelude.isEmpty || prelude.startsWith('@') || body.contains('{')) continue;
      final declarations = parseCssDeclarations(body);
      if (declarations.isEmpty) continue;
      for (final selector in prelude.split(',')) {
        final chain = _parseSelector(selector);
        if (chain != null) rules.add(CssRule(chain, declarations, rules.length));
      }
    }
    return DictStyleSheet(rules);
  }

  static final RegExp _compound = RegExp(r'^([a-zA-Z][a-zA-Z0-9-]*|\*)?((?:\.[a-zA-Z0-9_-]+)*)$');

  static List<CssCompound>? _parseSelector(String selector) {
    // A child selector (a > b) is read as an ancestor selector (a b).
    final parts = selector.replaceAll('>', ' ').trim().split(RegExp(r'\s+'));
    final chain = <CssCompound>[];
    for (final part in parts) {
      if (part.isEmpty) return null;
      final m = _compound.firstMatch(part);
      if (m == null) return null;
      final tag = m.group(1);
      final classes = m.group(2)!.split('.').where((c) => c.isNotEmpty).toList();
      chain.add(CssCompound(tag == null || tag == '*' ? null : tag.toLowerCase(), classes));
    }
    return chain.isEmpty ? null : chain;
  }

  /// The declarations for the last element of [path]: the rules of the
  /// sheet in CSS order, then the style attribute [inline].
  Map<String, String> declarationsFor(List<CssElement> path, String? inline) {
    final out = <String, String>{};
    if (rules.isNotEmpty) {
      final hits = [
        for (final r in rules)
          if (r.matches(path)) r,
      ];
      if (hits.length > 1) {
        hits.sort((a, b) {
          final s = a.specificity.compareTo(b.specificity);
          return s != 0 ? s : a.order.compareTo(b.order);
        });
      }
      for (final r in hits) {
        out.addAll(r.declarations);
      }
    }
    if (inline != null && inline.isNotEmpty) out.addAll(parseCssDeclarations(inline));
    return out;
  }
}

/// "a: b; c: d" as a map. Names are in lower case; "!important" is dropped.
Map<String, String> parseCssDeclarations(String text) {
  final out = <String, String>{};
  for (final part in text.split(';')) {
    final colon = part.indexOf(':');
    if (colon <= 0) continue;
    final name = part.substring(0, colon).trim().toLowerCase();
    final value = part.substring(colon + 1).replaceAll(RegExp(r'!\s*important', caseSensitive: false), '').trim();
    if (name.isEmpty || value.isEmpty || !RegExp(r'^[a-z-]+$').hasMatch(name)) continue;
    out[name] = value;
  }
  return out;
}

/// A CSS color as 0xAARRGGBB, or null when the text is not a known color.
int? parseCssColor(String? text) {
  if (text == null) return null;
  final s = text.trim().toLowerCase();
  if (s.startsWith('#')) {
    final hex = s.substring(1);
    if (!RegExp(r'^[0-9a-f]+$').hasMatch(hex)) return null;
    switch (hex.length) {
      case 3:
      case 4:
        final d = hex.split('').map((c) => '$c$c').toList();
        final a = hex.length == 4 ? d[3] : 'ff';
        return int.parse('$a${d[0]}${d[1]}${d[2]}', radix: 16);
      case 6:
        return int.parse('ff$hex', radix: 16);
      case 8:
        return int.parse('${hex.substring(6)}${hex.substring(0, 6)}', radix: 16);
    }
    return null;
  }
  final rgb = RegExp(r'^rgba?\(\s*(\d{1,3})\s*[, ]\s*(\d{1,3})\s*[, ]\s*(\d{1,3})\s*(?:[,/]\s*([0-9.]+%?)\s*)?\)$')
      .firstMatch(s);
  if (rgb != null) {
    int channel(int g) => int.parse(rgb.group(g)!).clamp(0, 255);
    var alpha = 255;
    final a = rgb.group(4);
    if (a != null) {
      final v = a.endsWith('%')
          ? (double.tryParse(a.substring(0, a.length - 1)) ?? 100) / 100
          : double.tryParse(a) ?? 1;
      alpha = (v.clamp(0, 1) * 255).round();
    }
    return (alpha << 24) | (channel(1) << 16) | (channel(2) << 8) | channel(3);
  }
  final named = _namedColors[s];
  return named == null ? null : 0xff000000 | named;
}

const Map<String, int> _namedColors = {
  'black': 0x000000,
  'white': 0xffffff,
  'red': 0xff0000,
  'green': 0x008000,
  'blue': 0x0000ff,
  'gray': 0x808080,
  'grey': 0x808080,
  'silver': 0xc0c0c0,
  'maroon': 0x800000,
  'purple': 0x800080,
  'fuchsia': 0xff00ff,
  'magenta': 0xff00ff,
  'lime': 0x00ff00,
  'olive': 0x808000,
  'yellow': 0xffff00,
  'navy': 0x000080,
  'teal': 0x008080,
  'aqua': 0x00ffff,
  'cyan': 0x00ffff,
  'orange': 0xffa500,
  'brown': 0xa52a2a,
  'pink': 0xffc0cb,
  'gold': 0xffd700,
  'indigo': 0x4b0082,
  'violet': 0xee82ee,
  'crimson': 0xdc143c,
  'darkred': 0x8b0000,
  'darkgreen': 0x006400,
  'darkblue': 0x00008b,
  'darkgray': 0xa9a9a9,
  'darkgrey': 0xa9a9a9,
  'dimgray': 0x696969,
  'dimgrey': 0x696969,
  'lightgray': 0xd3d3d3,
  'lightgrey': 0xd3d3d3,
  'darkorange': 0xff8c00,
  'darkcyan': 0x008b8b,
  'darkmagenta': 0x8b008b,
  'steelblue': 0x4682b4,
  'royalblue': 0x4169e1,
  'firebrick': 0xb22222,
  'tomato': 0xff6347,
  'chocolate': 0xd2691e,
  'sienna': 0xa0522d,
  'seagreen': 0x2e8b57,
  'forestgreen': 0x228b22,
  'slategray': 0x708090,
  'slategrey': 0x708090,
};

/// A CSS length in logical pixels. [em] is the size of one em. Percent
/// values, "auto" and unknown units give null.
double? parseCssLength(String? text, double em) {
  if (text == null) return null;
  final s = text.trim().toLowerCase();
  if (s == '0') return 0;
  final m = RegExp(r'^(-?[0-9]*\.?[0-9]+)(px|em|rem|pt|ex|ch)$').firstMatch(s);
  if (m == null) return null;
  final v = double.parse(m.group(1)!);
  return switch (m.group(2)!) {
    'px' => v,
    'pt' => v * 4 / 3,
    'ex' || 'ch' => v * em / 2,
    _ => v * em,
  };
}

/// The font size of [text] as a factor of the base size. [scale] is the
/// factor of the parent. Null when the text is not a known size.
double? parseCssFontScale(String? text, double scale) {
  if (text == null) return null;
  final s = text.trim().toLowerCase();
  const names = {
    'xx-small': 0.6,
    'x-small': 0.75,
    'small': 0.83,
    'medium': 1.0,
    'large': 1.17,
    'x-large': 1.5,
    'xx-large': 2.0,
  };
  final double? out;
  if (names.containsKey(s)) {
    out = names[s];
  } else if (s == 'smaller') {
    out = scale * 0.83;
  } else if (s == 'larger') {
    out = scale * 1.17;
  } else {
    final m = RegExp(r'^([0-9]*\.?[0-9]+)(px|em|rem|pt|%)$').firstMatch(s);
    if (m == null) return null;
    final v = double.parse(m.group(1)!);
    out = switch (m.group(2)!) {
      'px' => v / 16,
      'pt' => v / 12,
      '%' => scale * v / 100,
      'rem' => v,
      _ => scale * v,
    };
  }
  return out?.clamp(0.5, 3.0).toDouble();
}

/// The four values of a "margin" or "padding" shorthand: top, right,
/// bottom, left. A value that is not a known length is null.
List<double?> parseCssBox(String? text, double em) {
  if (text == null) return const [null, null, null, null];
  final v = [for (final p in text.trim().split(RegExp(r'\s+'))) parseCssLength(p, em)];
  return switch (v.length) {
    1 => [v[0], v[0], v[0], v[0]],
    2 => [v[0], v[1], v[0], v[1]],
    3 => [v[0], v[1], v[2], v[1]],
    4 => v,
    _ => const [null, null, null, null],
  };
}
