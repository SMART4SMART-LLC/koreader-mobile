import 'package:epub_reader/net/browser.dart';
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
}
