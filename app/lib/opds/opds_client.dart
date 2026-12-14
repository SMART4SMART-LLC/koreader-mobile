// OPDS HTTP client: feeds, OpenSearch and downloads, with HTTP Basic login.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../library/book_formats.dart';
import '../net/app_http.dart';
import 'opds_feed.dart';

class OpdsException implements Exception {
  OpdsException(this.message, {this.status, this.webPage});

  final String message;
  final int? status;

  /// The address of a web page that the server sent instead of a catalog
  /// page. The user can open it in the browser.
  final String? webPage;

  bool get needsLogin => status == 401;

  @override
  String toString() => message;
}

class OpdsClient {
  /// [client] is closed by [close]. Without one the client of the app is
  /// used (the system network stack on Android and iOS).
  OpdsClient({this.username, this.password, http.Client? client}) : _http = client ?? newAppHttpClient();

  final String? username;
  final String? password;
  final http.Client _http;

  static const Duration timeout = Duration(seconds: 20);

  /// HTTP Basic Authorization value, or null without a user name.
  static String? basicAuth(String? username, String? password) {
    final u = username ?? '';
    if (u.isEmpty) return null;
    return 'Basic ${base64Encode(utf8.encode('$u:${password ?? ''}'))}';
  }

  /// Headers for images loaded outside this client (covers, thumbnails).
  static Map<String, String> authHeaders(String? username, String? password) {
    final a = basicAuth(username, password);
    return {'Authorization': ?a};
  }

  String? get authorization => basicAuth(username, password);

  Future<http.StreamedResponse> _get(String url, {String accept = '*/*'}) async {
    // A request that does not answer in time is stopped, so that it does
    // not stay open in the shared client.
    final abort = Completer<void>();
    try {
      final req = http.AbortableRequest('GET', Uri.parse(url), abortTrigger: abort.future);
      req.headers['Accept'] = accept;
      final auth = authorization;
      if (auth != null) req.headers['Authorization'] = auth;
      final res = await _http.send(req).timeout(
        timeout,
        onTimeout: () {
          abort.complete();
          throw TimeoutException(null, timeout);
        },
      );
      if (res.statusCode == 401) {
        await res.stream.drain<void>();
        throw OpdsException('The catalog needs a user name and password.', status: 401);
      }
      if (res.statusCode < 200 || res.statusCode >= 300) {
        await res.stream.drain<void>();
        throw OpdsException('The catalog server returned HTTP ${res.statusCode}.', status: res.statusCode);
      }
      return res;
    } on TimeoutException {
      throw OpdsException('The catalog server did not answer in time.');
    } on HandshakeException catch (e) {
      // The Dart client (no system client on this device).
      throw OpdsException('Secure connection to the catalog failed: ${e.message}');
    } on http.ClientException catch (e) {
      // Cronet names certificate and TLS errors ERR_CERT_... and ERR_SSL_...
      if (e.message.contains('ERR_CERT') || e.message.contains('ERR_SSL')) {
        throw OpdsException('Secure connection to the catalog failed: ${e.message}');
      }
      throw OpdsException('Cannot reach the catalog server: ${e.message}');
    } on SocketException catch (e) {
      throw OpdsException('Cannot reach the catalog server: ${e.message}');
    } on FormatException {
      throw OpdsException('The catalog address is not valid.');
    } on ArgumentError {
      // An address without a scheme or host, for the system clients.
      throw OpdsException('The catalog address is not valid.');
    }
  }

  Future<String> _readText(http.StreamedResponse res) async {
    try {
      final bytes = await res.stream.toBytes().timeout(timeout);
      return utf8.decode(bytes, allowMalformed: true);
    } on TimeoutException {
      throw OpdsException('The catalog server did not answer in time.');
    } on http.ClientException catch (e) {
      throw OpdsException('The catalog server stopped sending: ${e.message}');
    }
  }

  Future<String> _getText(String url, {String accept = '*/*'}) async => _readText(await _get(url, accept: accept));

  Future<OpdsFeed> fetchFeed(String url) async {
    final res = await _get(url, accept: 'application/atom+xml;profile=opds-catalog, application/atom+xml, */*');
    final xml = await _readText(res);
    try {
      return parseOpdsFeed(xml, url);
    } on OpdsParseException catch (e) {
      // A link that only says it is a web page can lead to one (see the
      // lenient link rule in parseOpdsFeed), and so can a typed address.
      if (_mimeType(res.headers['content-type']) == 'text/html') {
        throw OpdsException('The server sent a web page, not a catalog page.', webPage: url);
      }
      throw OpdsException(e.message);
    }
  }

  /// The search URL for [terms], from the feed template or its OpenSearch document.
  Future<String?> searchUrl(OpdsFeed feed, String terms) async {
    var template = feed.searchTemplate;
    if (template == null && feed.searchDescriptionHref != null) {
      final osd = await _getText(feed.searchDescriptionHref!, accept: 'application/opensearchdescription+xml, */*');
      template = parseOpenSearchTemplate(osd, feed.searchDescriptionHref!);
    }
    if (template == null) return null;
    return template
        .replaceAll('{searchTerms}', Uri.encodeComponent(terms))
        .replaceAll(RegExp(r'\{[^}]*\?\}'), ''); // optional OpenSearch parameters
  }

  /// Downloads [acq] into [folder]. Returns the file path. The name comes
  /// from Content-Disposition, or from [fallbackName] and the format.
  Future<String> download(
    OpdsAcquisition acq,
    String folder,
    String fallbackName, {
    void Function(int received, int? total)? onProgress,
  }) async {
    final res = await _get(acq.href);
    // A book link that leads to a web page (ManyBooks sends its home page
    // for its EPUB links) is not saved as the book. A book that the catalog
    // lists as an HTML file is a web page on purpose.
    if (_mimeType(res.headers['content-type']) == 'text/html' && acq.format?.label != 'HTML') {
      // The page itself is not needed: stop the transfer.
      await res.stream.listen(null).cancel();
      throw OpdsException('The server sent a web page, not the book.', webPage: acq.href);
    }
    final name = _fileName(res.headers['content-disposition'], fallbackName, acq);
    await Directory(folder).create(recursive: true);
    final target = await _unique(File('$folder/$name'));
    final part = File('${target.path}.part');
    final sink = part.openWrite();
    var received = 0;
    final total = res.contentLength;
    try {
      await for (final chunk in res.stream.timeout(timeout)) {
        sink.add(chunk);
        received += chunk.length;
        onProgress?.call(received, total);
      }
      await sink.close();
      await part.rename(target.path);
      return target.path;
    } on TimeoutException {
      await sink.close();
      if (await part.exists()) await part.delete();
      throw OpdsException('The download stopped.');
    } on http.ClientException catch (e) {
      // The connection broke during the transfer.
      await sink.close();
      if (await part.exists()) await part.delete();
      throw OpdsException('The download stopped: ${e.message}');
    } catch (_) {
      await sink.close();
      if (await part.exists()) await part.delete();
      rethrow;
    }
  }

  /// The media type of a Content-Type value, without parameters, in lower case.
  static String? _mimeType(String? contentType) => contentType?.split(';').first.trim().toLowerCase();

  static String _fileName(String? disposition, String fallback, OpdsAcquisition acq) {
    String? name;
    if (disposition != null) {
      final star = RegExp(r"filename\*\s*=\s*UTF-8''([^;]+)", caseSensitive: false).firstMatch(disposition);
      final plain = RegExp(r'filename\s*=\s*"?([^";]+)"?', caseSensitive: false).firstMatch(disposition);
      if (star != null) {
        name = Uri.decodeComponent(star.group(1)!.trim());
      } else if (plain != null) {
        name = plain.group(1)!.trim();
      }
    }
    name ??= '$fallback${acq.extension}';
    name = name.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F]'), '_').trim();
    if (name.isEmpty) name = 'book${acq.extension}';
    // The library knows a file by its extension. A name from the server
    // can come without one, or with one that the reader does not know.
    if (formatOfPath(name) == null) name = '$name${acq.extension}';
    return name;
  }

  /// Adds " (2)", " (3)" ... when the file exists.
  static Future<File> _unique(File f) async {
    if (!await f.exists()) return f;
    final path = f.path;
    // A two-part extension (".fb2.zip") stays whole.
    final known = formatOfPath(path)?.extension;
    final dot = known != null ? path.length - known.length : path.lastIndexOf('.');
    final stem = dot > path.lastIndexOf('/') ? path.substring(0, dot) : path;
    final ext = dot > path.lastIndexOf('/') ? path.substring(dot) : '';
    for (var i = 2; ; i++) {
      final c = File('$stem ($i)$ext');
      if (!await c.exists()) return c;
    }
  }

  void close() => _http.close();
}
