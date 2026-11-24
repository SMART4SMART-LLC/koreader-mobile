import 'dart:io';

import 'package:epub_reader/dict/html_article.dart';
import 'package:epub_reader/dict/stardict.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// All text spans of the article with the style they are drawn with.
List<(String, TextStyle)> _runs(WidgetTester tester) {
  final out = <(String, TextStyle)>[];
  for (final rt in tester.widgetList<RichText>(find.byType(RichText))) {
    void visit(InlineSpan span, TextStyle style) {
      if (span is! TextSpan) return;
      final s = style.merge(span.style);
      if (span.text != null && span.text!.isNotEmpty) out.add((span.text!, s));
      for (final c in span.children ?? const <InlineSpan>[]) {
        visit(c, s);
      }
    }

    visit(rt.text, const TextStyle());
  }
  return out;
}

TextStyle _styleOf(WidgetTester tester, String text) => _runs(tester).firstWhere((r) => r.$1.trim() == text).$2;

String _plain(WidgetTester tester) => _runs(tester).map((r) => r.$1).join('|');

Future<void> _show(
  WidgetTester tester,
  String html, {
  String? css,
  String? resDir,
  Brightness brightness = Brightness.light,
  void Function(String)? onEntry,
  void Function(String)? onOther,
}) => tester.pumpWidget(
  MaterialApp(
    theme: ThemeData(brightness: brightness),
    home: Scaffold(
      body: SingleChildScrollView(
        child: SelectionArea(
          child: HtmlArticle(
            html: html,
            fallbackText: 'plain text',
            css: css,
            resDir: resDir,
            onEntryLink: onEntry,
            onOtherLink: onOther,
          ),
        ),
      ),
    ),
  ),
);

void main() {
  testWidgets('inline tags give bold, italic, underline, strike, size and color', (tester) async {
    await _show(
      tester,
      '<p>plain <b>bold</b> <i>italic</i> <u>under</u> <s>strike</s> <small>small</small> '
      '<font color="green">green</font> <span style="color:#FF0000;font-weight:bold">red</span> '
      '<b><i>both</i></b> <code>mono</code></p>',
    );
    expect(_styleOf(tester, 'plain').fontWeight, isNot(FontWeight.w700));
    expect(_styleOf(tester, 'bold').fontWeight, FontWeight.w700);
    expect(_styleOf(tester, 'italic').fontStyle, FontStyle.italic);
    expect(_styleOf(tester, 'under').decoration, TextDecoration.underline);
    expect(_styleOf(tester, 'strike').decoration, TextDecoration.lineThrough);
    final base = _styleOf(tester, 'plain').fontSize!;
    expect(_styleOf(tester, 'small').fontSize, closeTo(base * 0.83, 0.01));
    expect(_styleOf(tester, 'green').color, const Color(0xff008000));
    expect(_styleOf(tester, 'red').color, const Color(0xffff0000));
    expect(_styleOf(tester, 'red').fontWeight, FontWeight.w700);
    expect(_styleOf(tester, 'both').fontWeight, FontWeight.w700);
    expect(_styleOf(tester, 'both').fontStyle, FontStyle.italic);
    expect(_styleOf(tester, 'mono').fontFamily, 'monospace');
  });

  testWidgets('white space is joined; blocks and line breaks split the text', (tester) async {
    await _show(tester, '  <div>one\n   two</div>\n<div>  three<br>four <br/></div> tail  ');
    expect(_plain(tester), 'one two|three|\n|four |tail ');
    // Three paragraphs: two blocks and the text after them.
    expect(find.byType(RichText), findsNWidgets(3));
  });

  testWidgets('entities, unknown tags, dropped tags and hidden elements', (tester) async {
    await _show(
      tester,
      '<p>a &amp; b &lt;c&gt; &nbsp;d</p><custom-tag>shown</custom-tag>'
      '<script>alert(1)</script><style>p{color:red}</style><span style="display:none">hidden</span>'
      '<audio src="a.mp3">sound</audio>',
    );
    final text = _plain(tester);
    expect(text, contains('a & b <c>'));
    expect(text, contains('shown'));
    expect(text, isNot(contains('alert')));
    expect(text, isNot(contains('color:red')));
    expect(text, isNot(contains('hidden')));
    expect(text, isNot(contains('sound')));
  });

  testWidgets('lists: bullets, numbers, start and value, nested lists, no markers', (tester) async {
    await _show(
      tester,
      '<ul><li>first</li><li>second<ol start="3"><li>three</li><li value="7">seven</li><li>eight</li></ol></li></ul>'
      '<ol style="list-style-type: lower-alpha"><li>alpha</li><li>beta</li></ol>'
      '<ul style="list-style-type: none"><li>bare</li></ul>',
    );
    final text = _runs(tester).map((r) => r.$1).toList();
    expect(text.where((t) => t == '•').length, 2);
    expect(text, containsAllInOrder(['•', 'first', '•', 'second', '3.', 'three', '7.', 'seven', '8.', 'eight']));
    expect(text, containsAllInOrder(['a.', 'alpha', 'b.', 'beta', 'bare']));
    // The nested list is to the right of its parent item.
    expect(tester.getTopLeft(find.text('three')).dx, greaterThan(tester.getTopLeft(find.text('first')).dx));
    expect(tester.getTopLeft(find.text('seven')).dy, greaterThan(tester.getTopLeft(find.text('three')).dy));
  });

  testWidgets('headings, definition lists, quotes and rules', (tester) async {
    await _show(
      tester,
      '<h4>Meaning</h4><dl><dt>term</dt><dd>definition</dd></dl>'
      '<blockquote>quote</blockquote><hr><p>after</p>',
    );
    final base = Theme.of(tester.element(find.byType(HtmlArticle))).textTheme.bodyMedium!.fontSize!;
    expect(_styleOf(tester, 'Meaning').fontWeight, FontWeight.w700);
    expect(_styleOf(tester, 'Meaning').fontSize, closeTo(base * 1.1, 0.01));
    expect(_styleOf(tester, 'term').fontWeight, FontWeight.w700);
    final term = tester.getTopLeft(find.text('term')).dx;
    expect(tester.getTopLeft(find.text('definition')).dx, greaterThan(term));
    expect(tester.getTopLeft(find.text('quote')).dx, greaterThan(term));
    expect(tester.getTopLeft(find.text('after')).dx, term);
    expect(find.byType(Divider), findsOneWidget);
    // Blocks follow each other from top to bottom.
    final ys = [
      for (final t in ['Meaning', 'term', 'definition', 'quote', 'after']) tester.getTopLeft(find.text(t)).dy,
    ];
    expect(ys, orderedEquals([...ys]..sort()));
    expect(ys.toSet().length, ys.length);
  });

  testWidgets('tables: rows of cells, short rows are filled', (tester) async {
    await _show(
      tester,
      '<table><tbody><tr><th>h1</th><th>h2</th></tr><tr><td>a</td><td>b</td></tr><tr><td>only</td></tr></tbody></table>',
    );
    expect(find.byType(Table), findsOneWidget);
    expect(_styleOf(tester, 'h1').fontWeight, FontWeight.w700);
    expect(tester.getTopLeft(find.text('b')).dx, greaterThan(tester.getTopLeft(find.text('a')).dx));
    expect(tester.getTopLeft(find.text('a')).dy, greaterThan(tester.getTopLeft(find.text('h1')).dy));
    expect(find.text('only'), findsOneWidget);
  });

  testWidgets('the style sheet of the dictionary and the style attribute', (tester) async {
    await _show(
      tester,
      '<section class="mw-parser-output"><p><span class="label">label</span> '
      '<span class="label" style="font-style: normal">upright</span> <a href="bword://x">link</a></p></section>'
      '<p class="big">large</p>',
      css:
          '.label { font-style: italic; color: #008000 } .mw-parser-output a { text-decoration: underline } '
          'p.big { font-size: 150% } @font-face { font-family: X }',
    );
    expect(_styleOf(tester, 'label').fontStyle, FontStyle.italic);
    expect(_styleOf(tester, 'label').color, const Color(0xff008000));
    expect(_styleOf(tester, 'upright').fontStyle, isNot(FontStyle.italic));
    expect(_styleOf(tester, 'link').decoration, TextDecoration.underline);
    final base = _styleOf(tester, 'label').fontSize!;
    expect(_styleOf(tester, 'large').fontSize, closeTo(base * 1.5, 0.01));
  });

  testWidgets('margins of the style sheet move the text', (tester) async {
    await _show(tester, '<p>zero</p><p class="in">indent</p>', css: '.in { margin-left: 2em; margin-top: 3em }');
    final zero = tester.getTopLeft(find.text('zero'));
    final indent = tester.getTopLeft(find.text('indent'));
    final base = _styleOf(tester, 'zero').fontSize!;
    expect(indent.dx - zero.dx, closeTo(base * 2, 0.5));
    expect(indent.dy - tester.getBottomLeft(find.text('zero')).dy, closeTo(base * 3, 0.5));
  });

  testWidgets('links: entry links, links without a scheme, other addresses', (tester) async {
    final entries = <String>[];
    final others = <String>[];
    await _show(
      tester,
      '<p><a href="bword://%D0%B4%D0%BE%D0%BC">home</a> <a href="them">them</a> '
      '<a href="https://example.org/a">site</a> <a href="#top">anchor</a> <a>none</a></p>',
      onEntry: entries.add,
      onOther: others.add,
    );
    TapGestureRecognizer? recognizer(String text) {
      TapGestureRecognizer? found;
      for (final rt in tester.widgetList<RichText>(find.byType(RichText))) {
        rt.text.visitChildren((span) {
          if (span is TextSpan && span.text?.trim() == text) found = span.recognizer as TapGestureRecognizer?;
          return true;
        });
      }
      return found;
    }

    recognizer('home')!.onTap!();
    recognizer('them')!.onTap!();
    recognizer('site')!.onTap!();
    expect(entries, ['дом', 'them']);
    expect(others, ['https://example.org/a']);
    expect(recognizer('anchor'), isNull);
    expect(recognizer('none'), isNull);
    final primary = Theme.of(tester.element(find.byType(HtmlArticle))).colorScheme.primary;
    expect(_styleOf(tester, 'home').color, primary);
    expect(_styleOf(tester, 'none').color, isNot(primary));
  });

  test('link targets', () {
    expect(resolveArticleLink('bword://Some%20word')!.value, 'Some word');
    expect(resolveArticleLink('BWORD://x')!.isEntry, isTrue);
    expect(resolveArticleLink('word#sense')!.value, 'word');
    expect(resolveArticleLink('mailto:a@b.c')!.isEntry, isFalse);
    expect(resolveArticleLink('bword://100%')!.value, '100%');
    expect(resolveArticleLink('bword://'), isNull);
    expect(resolveArticleLink('  '), isNull);
  });

  testWidgets('colors that are hard to read are replaced, in the light and in the dark theme', (tester) async {
    const html =
        '<p><span style="color:#111111">dark</span> <span style="color:#EEEEEE">light</span> '
        '<span style="background-color:#CCFFFF">marked</span> '
        '<span style="background-color:#000080;color:#FFFF00">yellow</span></p>';
    await _show(tester, html);
    expect(_styleOf(tester, 'dark').color, const Color(0xff111111));
    expect(_styleOf(tester, 'light').color, isNot(const Color(0xffeeeeee)));
    expect(_styleOf(tester, 'marked').backgroundColor, const Color(0xffccffff));
    expect(_styleOf(tester, 'yellow').color, const Color(0xffffff00));

    await _show(tester, html, brightness: Brightness.dark);
    await tester.pumpAndSettle();
    expect(_styleOf(tester, 'dark').color, isNot(const Color(0xff111111)));
    expect(_styleOf(tester, 'light').color, const Color(0xffeeeeee));
    // Text on its own light background is dark in the dark theme too.
    final marked = _styleOf(tester, 'marked');
    expect(marked.backgroundColor, const Color(0xffccffff));
    expect(contrastRatio(marked.color!, marked.backgroundColor!), greaterThan(4.5));
    expect(_styleOf(tester, 'yellow').color, const Color(0xffffff00));
  });

  testWidgets('text direction follows the dir attribute', (tester) async {
    await _show(tester, '<div dir="rtl"><p>مرحبا</p></div><p>left</p>');
    final rtl = tester.widget<RichText>(find.byType(RichText).first);
    final ltr = tester.widget<RichText>(find.byType(RichText).last);
    expect(rtl.textDirection, TextDirection.rtl);
    // No direction of its own: the paragraph takes the direction of the app.
    expect(ltr.textDirection, isNull);
  });

  testWidgets('images come only from the image folder of the dictionary', (tester) async {
    final dir = Directory.systemTemp.createTempSync('html_article_test');
    addTearDown(() => dir.deleteSync(recursive: true));
    Directory('${dir.path}/res').createSync();
    File('${dir.path}/res/pic.png').writeAsBytesSync(File('images/icon.png').readAsBytesSync());
    File('${dir.path}/secret.png').writeAsBytesSync(File('images/icon.png').readAsBytesSync());
    await _show(
      tester,
      '<p>a <img src="pic.png" width="22" height="22"> <img src="missing.png"> <img src="../secret.png"> '
      '<img src="https://example.org/x.png"> <img src="/etc/x.png"> b</p>',
      resDir: '${dir.path}/res',
    );
    expect(find.byType(Image), findsOneWidget);
    await _show(tester, '<p>a <img src="pic.png"> b</p>');
    expect(find.byType(Image), findsNothing);
  });

  testWidgets('superscript and subscript are small and moved', (tester) async {
    await _show(tester, '<p>x<sup>2</sup> H<sub>2</sub>O</p>');
    expect(find.descendant(of: find.byType(HtmlArticle), matching: find.byType(Transform)), findsNWidgets(2));
    final base = _styleOf(tester, 'x').fontSize!;
    expect(_styleOf(tester, '2').fontSize, closeTo(base * 0.75, 0.01));
  });

  testWidgets('a new article replaces the old one', (tester) async {
    await _show(tester, '<p>first</p>');
    expect(find.text('first'), findsOneWidget);
    await _show(tester, '<p>second</p>');
    expect(find.text('first'), findsNothing);
    expect(find.text('second'), findsOneWidget);
  });

  testWidgets('an article without content shows nothing and does not fail', (tester) async {
    await _show(tester, '  <p> </p><div><span></span></div>');
    expect(find.byType(RichText), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('the HTML of an entry: HTML parts as they are, other text parts as paragraphs', () {
    expect(const DictEntry('w', [ArticlePart('m', 'plain')]).html, isNull);
    expect(const DictEntry('w', [ArticlePart('h', '<b>x</b>')]).html, '<b>x</b>');
    expect(
      const DictEntry('w', [ArticlePart('t', 'f<o'), ArticlePart('h', '<b>x</b>'), ArticlePart('m', 'a & b\nc')]).html,
      '<p>[f&lt;o]</p><b>x</b><p>a &amp; b<br>c</p>',
    );
    final d = StarDict.open(StarDictInfo.read('test/fixtures/dict/dict_b.ifo')!);
    expect(d.lookup('book').single.html, '<b>book</b><br/>to reserve a seat &amp; a room');
    d.close();
  });
}
