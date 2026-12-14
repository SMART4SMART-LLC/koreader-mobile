// Opens web addresses in the default browser of the device, and the box
// that asks first for a link in a book or a dictionary article.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData, PlatformException;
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

enum _LinkAction { copy, open }

/// Asks what to do with a link that leads out of the book or the dictionary
/// (as the KOReader external link dialog): copy the address, or open a web
/// address in the browser. Other addresses (mailto and others) can only be
/// copied.
Future<void> showExternalLink(BuildContext context, String href) async {
  final address = href.trim();
  final web = isWebAddress(address);
  final action = await showDialog<_LinkAction>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('External link'),
      content: SelectableText(address),
      scrollable: true,
      // The buttons do not fit in one row on a phone: stacked, the main
      // action comes first.
      actionsOverflowDirection: VerticalDirection.up,
      actionsOverflowButtonSpacing: 4,
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, _LinkAction.copy), child: const Text('Copy')),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        if (web)
          FilledButton(onPressed: () => Navigator.pop(context, _LinkAction.open), child: const Text('Open in browser')),
      ],
    ),
  );
  switch (action) {
    case _LinkAction.copy:
      await Clipboard.setData(ClipboardData(text: address));
      if (context.mounted) _tell(context, 'Copied.');
    case _LinkAction.open:
      if (!await openInBrowser(address) && context.mounted) _tell(context, kNoBrowserMessage);
    case null:
      break;
  }
}

void _tell(BuildContext context, String text) {
  ScaffoldMessenger.maybeOf(context)
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));
}
