import 'package:epub_reader/net/browser.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('only http and https addresses with a host open in the browser', () {
    expect(isWebAddress('https://www.gutenberg.org/'), isTrue);
    expect(isWebAddress('http://example.com/a?b=c#d'), isTrue);
    expect(isWebAddress('HTTPS://EXAMPLE.COM'), isTrue);
    expect(isWebAddress('  https://example.com/  '), isTrue);
    expect(isWebAddress('mailto:someone@example.com'), isFalse);
    expect(isWebAddress('javascript:alert(1)'), isFalse);
    expect(isWebAddress('file:///etc/hosts'), isFalse);
    expect(isWebAddress('intent://example.com#Intent;end'), isFalse);
    expect(isWebAddress('#chapter2'), isFalse);
    expect(isWebAddress('chapter2.html'), isFalse);
    expect(isWebAddress('www.example.com'), isFalse);
    expect(isWebAddress('https://'), isFalse);
    expect(isWebAddress(''), isFalse);
  });

  Future<void> openBox(WidgetTester tester, String href) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) =>
                TextButton(onPressed: () => showExternalLink(context, href), child: const Text('link')),
          ),
        ),
      ),
    );
    await tester.tap(find.text('link'));
    await tester.pumpAndSettle();
  }

  testWidgets('a web link asks first: copy, cancel or open in the browser', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String?;
      return null;
    });
    await openBox(tester, ' https://www.gutenberg.org/ebooks/80003 ');
    expect(find.text('External link'), findsOneWidget);
    expect(find.text('https://www.gutenberg.org/ebooks/80003'), findsOneWidget);
    expect(find.text('Open in browser'), findsOneWidget);
    expect(find.text('Cancel'), findsOneWidget);
    await tester.tap(find.text('Copy'));
    await tester.pumpAndSettle();
    expect(copied, 'https://www.gutenberg.org/ebooks/80003');
    expect(find.text('External link'), findsNothing);
    expect(find.text('Copied.'), findsOneWidget);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });

  testWidgets('another link can be copied but not opened, and Cancel closes the box', (tester) async {
    await openBox(tester, 'mailto:someone@example.com');
    expect(find.text('mailto:someone@example.com'), findsOneWidget);
    expect(find.text('Open in browser'), findsNothing);
    expect(find.text('Copy'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('External link'), findsNothing);
  });
}
