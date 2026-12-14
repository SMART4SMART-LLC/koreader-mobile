// Opens web addresses in the default browser of the device.
import 'package:flutter/services.dart' show PlatformException;
import 'package:url_launcher/url_launcher.dart';

const String kNoBrowserMessage = 'No browser could open the page.';

/// True for an http or https address with a host. Only these open in the
/// browser, never another scheme from a book or a catalog.
bool isWebAddress(String url) {
  final uri = Uri.tryParse(url.trim());
  return uri != null && (uri.isScheme('http') || uri.isScheme('https')) && uri.host.isNotEmpty;
}

/// Opens [url] in the browser app and tells whether it opened.
Future<bool> openInBrowser(String url) async {
  if (!isWebAddress(url)) return false;
  try {
    return await launchUrl(Uri.parse(url.trim()), mode: LaunchMode.externalApplication);
  } on PlatformException {
    // Android: no app opens web addresses.
    return false;
  }
}
