// The HTTP client of the app for catalog pages, downloads and covers.
//
// On Android and iOS the requests go through the network stack of the
// system: Cronet on Android, the URL Loading System (NSURLSession) on iOS.
// The system checks the server certificate as the browser does. The Dart
// client (dart:io) checks it with its own rules, and it refuses some valid
// chains: a chain that carries a new root certificate, which an older
// Android does not have, next to a copy of it signed by an older root that
// Android has (Project Gutenberg, 2026). The system stacks also use the
// proxy and VPN settings of the device.
//
// Without Cronet (a phone without Google Play services) the app uses the
// Dart client, as before. Tests and desktop builds use the Dart client too.
import 'dart:io';

import 'package:cronet_http/cronet_http.dart';
import 'package:cupertino_http/cupertino_http.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

/// The system client, made at the first request. Null where there is none.
/// It is never closed: one engine serves the whole app.
final http.Client? _system = _makeSystemClient();

http.Client? _makeSystemClient() {
  try {
    if (Platform.isAndroid) {
      // Cronet from Google Play services. No cache: each page and file
      // comes from the server, as with the Dart client.
      return CronetClient.fromCronetEngine(CronetEngine.build(cacheMode: CacheMode.disabled), closeEngine: true);
    }
    if (Platform.isIOS) {
      // An ephemeral session keeps no cache and no cookies on disk.
      return CupertinoClient.fromSessionConfiguration(URLSessionConfiguration.ephemeralSessionConfiguration());
    }
  } catch (e) {
    debugPrint('System HTTP client not available, the Dart client is used: $e');
  }
  return null;
}

/// Which client the app uses: 'Cronet', 'URLSession' or 'dart:io'.
String get appHttpStack => switch (_system) {
  CronetClient() => 'Cronet',
  CupertinoClient() => 'URLSession',
  _ => 'dart:io',
};

/// A client for one piece of work. Close it when the work is done. On
/// Android and iOS the close does not stop the shared system client.
http.Client newAppHttpClient() {
  final system = _system;
  return system != null ? _Shared(system) : IOClient(HttpClient());
}

/// The client for cover and thumbnail images. It is never closed.
final http.Client imageHttpClient = newAppHttpClient();

class _Shared extends http.BaseClient {
  _Shared(this._inner);

  final http.Client _inner;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) => _inner.send(request);

  @override
  void close() {}
}
