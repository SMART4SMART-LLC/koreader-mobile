import 'package:epub_reader/dict/dict_css.dart';
import 'package:flutter_test/flutter_test.dart';

CssElement _el(String tag, [List<String> classes = const []]) => CssElement(tag, classes.toSet());

void main() {
  test('declarations', () {
    expect(parseCssDeclarations('font-style: italic;background-color:#CCFFFF ; cursor:help;'), {
      'font-style': 'italic',
      'background-color': '#CCFFFF',
      'cursor': 'help',
    });
    expect(parseCssDeclarations('COLOR: Red !important; ; bad; : x; a b: c'), {'color': 'Red'});
  });

  test('rules: tag, class, tag with class, ancestor; other rules are skipped', () {
    final sheet = DictStyleSheet.parse('''
/* a comment { } */
@import "other.css";
@font-face { font-family: X; src: url(x.ttf); }
@media print { p { color: red } }
h4 { margin: 0.25em 0; padding: 0; }
.label, span.mark { font-style: italic }
.mw-parser-output a { text-decoration: none }
ul > li { color: blue }
mjx-container[jax="SVG"] { direction: ltr }
a:hover { color: red }
#id { color: red }
p { }
''');
    expect(sheet.rules.length, 5);
    expect(sheet.declarationsFor([_el('h4')], null), {'margin': '0.25em 0', 'padding': '0'});
    expect(
      sheet.declarationsFor([
        _el('div', ['label']),
      ], null),
      {'font-style': 'italic'},
    );
    expect(
      sheet.declarationsFor([
        _el('span', ['mark', 'x']),
      ], null),
      {'font-style': 'italic'},
    );
    expect(
      sheet.declarationsFor([
        _el('div', ['mark']),
      ], null),
      isEmpty,
    );
    expect(sheet.declarationsFor([_el('a')], null), isEmpty);
    expect(
      sheet.declarationsFor([
        _el('section', ['mw-parser-output']),
        _el('p'),
        _el('a'),
      ], null),
      {'text-decoration': 'none'},
    );
    expect(sheet.declarationsFor([_el('ul'), _el('li')], null), {'color': 'blue'});
    expect(sheet.declarationsFor([_el('ol'), _el('li')], null), isEmpty);
    expect(sheet.declarationsFor([_el('p')], null), isEmpty);
  });

  test('order: classes before tags, later rules before earlier, the style attribute last', () {
    final sheet = DictStyleSheet.parse('''
.x { color: green; font-weight: bold }
span { color: red; font-style: italic }
span { font-style: normal }
''');
    final path = [
      _el('span', ['x']),
    ];
    expect(sheet.declarationsFor(path, null), {'color': 'green', 'font-style': 'normal', 'font-weight': 'bold'});
    expect(sheet.declarationsFor(path, 'color: blue')['color'], 'blue');
  });

  test('a damaged sheet gives the rules that can be read', () {
    expect(DictStyleSheet.parse('p { color: red').rules.single.declarations, {'color': 'red'});
    expect(DictStyleSheet.parse('}}} p { color: red }').rules, isEmpty);
    expect(DictStyleSheet.parse('').rules, isEmpty);
    expect(identical(DictStyleSheet.of(null), DictStyleSheet.empty), isTrue);
    expect(identical(DictStyleSheet.of('b { color: red }'), DictStyleSheet.of('b { color: red }')), isTrue);
  });

  test('colors', () {
    expect(parseCssColor('#CCFFFF'), 0xffccffff);
    expect(parseCssColor('#f00'), 0xffff0000);
    expect(parseCssColor('#11223344'), 0x44112233);
    expect(parseCssColor('rgb(1, 2, 3)'), 0xff010203);
    expect(parseCssColor('rgba(255,0,0,0.5)'), 0x80ff0000);
    expect(parseCssColor(' Green '), 0xff008000);
    expect(parseCssColor('transparent'), isNull);
    expect(parseCssColor('#xyz'), isNull);
    expect(parseCssColor('url(a.png)'), isNull);
    expect(parseCssColor(null), isNull);
  });

  test('lengths, font sizes and box values', () {
    expect(parseCssLength('0', 16), 0);
    expect(parseCssLength('1.5em', 16), 24);
    expect(parseCssLength('.5em', 16), 8);
    expect(parseCssLength('12px', 16), 12);
    expect(parseCssLength('12pt', 16), 16);
    expect(parseCssLength('50%', 16), isNull);
    expect(parseCssLength('auto', 16), isNull);
    expect(parseCssFontScale('small', 1), 0.83);
    expect(parseCssFontScale('120%', 1), 1.2);
    expect(parseCssFontScale('0.5em', 2), 1);
    expect(parseCssFontScale('32px', 1), 2);
    expect(parseCssFontScale('100px', 1), 3);
    expect(parseCssFontScale('huge', 1), isNull);
    expect(parseCssBox('0.3em 0 0 1.6em', 10), [3, 0, 0, 16]);
    expect(parseCssBox('1em auto', 10), [10, null, 10, null]);
    expect(parseCssBox('2px', 10), [2, 2, 2, 2]);
    expect(parseCssBox(null, 10), [null, null, null, null]);
  });
}
