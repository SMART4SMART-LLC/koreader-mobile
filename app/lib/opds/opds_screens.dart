// OPDS catalogs: list, feed browser, search and download.
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:http_image_provider/http_image_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app_services.dart';
import '../data/database.dart';
import '../library/book_formats.dart';
import '../library/folder_access.dart';
import '../net/app_http.dart';
import '../reader/reader_screen.dart';
import 'opds_client.dart';
import 'opds_feed.dart';

class OpdsCatalogsScreen extends StatelessWidget {
  const OpdsCatalogsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final db = ServicesScope.of(context).db;
    return Scaffold(
      appBar: AppBar(title: const Text('OPDS catalogs')),
      floatingActionButton: FloatingActionButton.extended(
        icon: const Icon(Icons.add),
        label: const Text('Add catalog'),
        onPressed: () => editCatalog(context, null),
      ),
      body: StreamBuilder<List<OpdsCatalog>>(
        stream: db.watchCatalogs(),
        builder: (context, snap) {
          final list = snap.data ?? const <OpdsCatalog>[];
          if (list.isEmpty) return const Center(child: Text('No catalogs.'));
          return ListView(
            children: [
              for (final c in list)
                ListTile(
                  leading: const Icon(Icons.local_library_outlined),
                  title: Text(c.title),
                  subtitle: Text(c.url),
                  trailing: IconButton(
                    icon: const Icon(Icons.edit_outlined),
                    tooltip: 'Edit',
                    onPressed: () => editCatalog(context, c),
                  ),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => OpdsFeedScreen(catalog: c, url: c.url, title: c.title),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

/// Add ([catalog] null) or edit a catalog.
Future<void> editCatalog(BuildContext context, OpdsCatalog? catalog) {
  return showDialog<void>(
    context: context,
    builder: (_) => _CatalogDialog(catalog: catalog),
  );
}

class _CatalogDialog extends StatefulWidget {
  const _CatalogDialog({this.catalog});

  final OpdsCatalog? catalog;

  @override
  State<_CatalogDialog> createState() => _CatalogDialogState();
}

class _CatalogDialogState extends State<_CatalogDialog> {
  late final _title = TextEditingController(text: widget.catalog?.title ?? '');
  late final _url = TextEditingController(text: widget.catalog?.url ?? 'http://');
  late final _user = TextEditingController(text: widget.catalog?.username ?? '');
  late final _pass = TextEditingController(text: widget.catalog?.password ?? '');

  @override
  void dispose() {
    _title.dispose();
    _url.dispose();
    _user.dispose();
    _pass.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final db = ServicesScope.of(context).db;
    final c = widget.catalog;
    return AlertDialog(
      title: Text(c == null ? 'Add catalog' : 'Edit catalog'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _title,
              decoration: const InputDecoration(labelText: 'Name'),
            ),
            TextField(
              controller: _url,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(labelText: 'Catalog address'),
            ),
            TextField(
              controller: _user,
              decoration: const InputDecoration(labelText: 'User name (optional)'),
            ),
            TextField(
              controller: _pass,
              obscureText: true,
              decoration: const InputDecoration(labelText: 'Password (optional)'),
            ),
          ],
        ),
      ),
      actions: [
        if (c != null)
          TextButton(
            onPressed: () async {
              await db.deleteCatalog(c.id);
              if (context.mounted) Navigator.pop(context);
            },
            child: Text('Delete', style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: () async {
            final url = _url.text.trim();
            if (Uri.tryParse(url)?.hasScheme != true) return;
            final title = _title.text.trim().isEmpty ? url : _title.text.trim();
            String? opt(TextEditingController t) => t.text.trim().isEmpty ? null : t.text;
            await db.saveCatalog(
              OpdsCatalogsCompanion(
                id: c == null ? const Value.absent() : Value(c.id),
                title: Value(title),
                url: Value(url),
                username: Value(opt(_user)),
                password: Value(opt(_pass)),
              ),
            );
            if (context.mounted) Navigator.pop(context);
          },
          child: const Text('Save'),
        ),
      ],
    );
  }
}

class OpdsFeedScreen extends StatefulWidget {
  const OpdsFeedScreen({super.key, required this.catalog, required this.url, required this.title});

  final OpdsCatalog catalog;
  final String url;
  final String title;

  @override
  State<OpdsFeedScreen> createState() => _OpdsFeedScreenState();
}

class _OpdsFeedScreenState extends State<OpdsFeedScreen> {
  late OpdsCatalog _catalog = widget.catalog;
  OpdsFeed? _feed;
  final List<OpdsEntry> _entries = [];
  String? _next;
  String? _error;
  String? _webPage;
  bool _loading = true;
  bool _loadingMore = false;

  OpdsClient _client() => OpdsClient(username: _catalog.username, password: _catalog.password);

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
      _webPage = null;
    });
    final client = _client();
    try {
      final feed = await client.fetchFeed(widget.url);
      if (!mounted) return;
      setState(() {
        _feed = feed;
        _entries
          ..clear()
          ..addAll(feed.entries);
        _next = feed.nextHref;
        _loading = false;
      });
    } on OpdsException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _webPage = e.webPage;
        _loading = false;
      });
      if (e.needsLogin) await _askLogin();
    } finally {
      client.close();
    }
  }

  Future<void> _loadMore() async {
    final next = _next;
    if (next == null || _loadingMore) return;
    setState(() => _loadingMore = true);
    final client = _client();
    try {
      final feed = await client.fetchFeed(next);
      if (!mounted) return;
      setState(() {
        _entries.addAll(feed.entries);
        _next = feed.nextHref;
      });
    } on OpdsException catch (e) {
      final page = e.webPage;
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(e.message),
            action: page == null
                ? null
                : SnackBarAction(label: 'Open in browser', onPressed: () => _openInBrowser(page)),
          ),
        );
      }
    } finally {
      client.close();
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  /// Opens [url] in the default browser of the device. Only web addresses
  /// are opened, never another scheme from the catalog data.
  Future<void> _openInBrowser(String url) async {
    final uri = Uri.tryParse(url);
    var opened = false;
    if (uri != null && (uri.isScheme('http') || uri.isScheme('https'))) {
      try {
        opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      } on PlatformException {
        // Android: no app opens web addresses.
      }
    }
    if (!opened && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No browser could open the page.')));
    }
  }

  Future<void> _askLogin() async {
    final db = ServicesScope.of(context).db;
    final user = TextEditingController(text: _catalog.username ?? '');
    final pass = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Login to ${_catalog.title}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: user,
              decoration: const InputDecoration(labelText: 'User name'),
            ),
            TextField(
              controller: pass,
              obscureText: true,
              decoration: const InputDecoration(labelText: 'Password'),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Login')),
        ],
      ),
    );
    if (ok != true) return;
    await db.saveCatalog(
      OpdsCatalogsCompanion(id: Value(_catalog.id), username: Value(user.text.trim()), password: Value(pass.text)),
    );
    _catalog = _catalog.copyWith(username: Value(user.text.trim()), password: Value(pass.text));
    await _load();
  }

  Future<void> _search() async {
    final feed = _feed;
    if (feed == null) return;
    final terms = TextEditingController();
    final q = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Search the catalog'),
        content: TextField(
          controller: terms,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'Title or author'),
          onSubmitted: (v) => Navigator.pop(context, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, terms.text), child: const Text('Search')),
        ],
      ),
    );
    if (q == null || q.trim().isEmpty || !mounted) return;
    final client = _client();
    try {
      final url = await client.searchUrl(feed, q.trim());
      if (!mounted) return;
      if (url == null) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('This catalog has no search.')));
        return;
      }
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => OpdsFeedScreen(catalog: _catalog, url: url, title: 'Search: ${q.trim()}'),
        ),
      );
    } on OpdsException catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    } finally {
      client.close();
    }
  }

  @override
  Widget build(BuildContext context) {
    final headers = OpdsClient.authHeaders(_catalog.username, _catalog.password);
    return Scaffold(
      appBar: AppBar(
        title: Text(_feed?.title.isNotEmpty == true ? _feed!.title : widget.title),
        actions: [
          if (_feed?.hasSearch == true)
            IconButton(icon: const Icon(Icons.search), tooltip: 'Search', onPressed: _search),
          IconButton(icon: const Icon(Icons.refresh), tooltip: 'Reload', onPressed: _load),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(_error!, textAlign: TextAlign.center),
                    if (_webPage case final page?) ...[
                      const SizedBox(height: 8),
                      Text(
                        page,
                        textAlign: TextAlign.center,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      const SizedBox(height: 16),
                      FilledButton.icon(
                        onPressed: () => _openInBrowser(page),
                        icon: const Icon(Icons.open_in_browser),
                        label: const Text('Open in browser'),
                      ),
                      const SizedBox(height: 8),
                      TextButton(onPressed: _load, child: const Text('Try again')),
                    ] else ...[
                      const SizedBox(height: 16),
                      FilledButton(onPressed: _load, child: const Text('Try again')),
                    ],
                  ],
                ),
              ),
            )
          : NotificationListener<ScrollNotification>(
              onNotification: (n) {
                if (n.metrics.extentAfter < 400) _loadMore();
                return false;
              },
              child: ListView.separated(
                itemCount: _entries.length + (_next != null ? 1 : 0),
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (context, i) {
                  if (i == _entries.length) {
                    return const Padding(
                      padding: EdgeInsets.all(16),
                      child: Center(child: CircularProgressIndicator()),
                    );
                  }
                  final e = _entries[i];
                  if (!e.isBook) {
                    return ListTile(
                      leading: const Icon(Icons.folder_outlined),
                      title: Text(e.title),
                      subtitle: e.summary.isEmpty
                          ? null
                          : Text(stripHtml(e.summary), maxLines: 1, overflow: TextOverflow.ellipsis),
                      enabled: e.navigationHref != null,
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => OpdsFeedScreen(catalog: _catalog, url: e.navigationHref!, title: e.title),
                        ),
                      ),
                    );
                  }
                  final thumb = e.thumbnailHref ?? e.imageHref;
                  return ListTile(
                    leading: SizedBox(
                      width: 40,
                      height: 60,
                      child: thumb == null
                          ? const Icon(Icons.menu_book)
                          : _catalogImage(thumb, headers, cacheWidth: 120, fallback: const Icon(Icons.menu_book)),
                    ),
                    title: Text(e.title, maxLines: 2, overflow: TextOverflow.ellipsis),
                    subtitle: Text(
                      [
                        e.authors.join(', '),
                        e.acquisitions.map((a) => a.label).toSet().join(' '),
                      ].where((s) => s.isNotEmpty).join('  -  '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onTap: () => showModalBottomSheet<void>(
                      context: context,
                      isScrollControlled: true,
                      // The sheet stays below the status bar, so its drag
                      // handle can be reached (on an iPhone the top edge
                      // belongs to the system).
                      useSafeArea: true,
                      showDragHandle: true,
                      builder: (_) => DraggableScrollableSheet(
                        expand: false,
                        // It opens at 60 % of the height: the list stays
                        // visible above it, and a tap there closes it. A drag
                        // up makes it full height, then scrolls the summary.
                        // A drag down with the text at its top makes it
                        // smaller; at the minimum it closes (iPhone has no
                        // back button). It snaps to 60 %, full or closed.
                        initialChildSize: _sheetSize,
                        minChildSize: 0.25,
                        snap: true,
                        snapSizes: const [_sheetSize],
                        builder: (_, scroll) => _BookSheet(catalog: _catalog, entry: e, scrollController: scroll),
                      ),
                    ),
                  );
                },
              ),
            ),
    );
  }
}

/// A cover or thumbnail of a catalog. It comes through the client of the
/// app (the system network stack on Android and iOS), with the login of the
/// catalog. [fallback] shows for an address that is not valid and when the
/// image does not load.
Widget _catalogImage(String url, Map<String, String> headers, {required int cacheWidth, required Widget fallback}) {
  final uri = Uri.tryParse(url);
  if (uri == null) return fallback;
  return Image(
    image: ResizeImage.resizeIfNeeded(
      cacheWidth,
      null,
      HttpImageProvider(uri, headers: headers, client: imageHttpClient),
    ),
    fit: BoxFit.cover,
    errorBuilder: (_, _, _) => fallback,
  );
}

/// The height of the book sheet when it opens, as a part of the height
/// that the sheet can use (below the status bar and the drag handle).
const double _sheetSize = 0.6;

class _BookSheet extends StatefulWidget {
  const _BookSheet({required this.catalog, required this.entry, required this.scrollController});

  final OpdsCatalog catalog;
  final OpdsEntry entry;

  /// The controller of the sheet: the content scrolls with it, so a drag
  /// moves the sheet first and the text after.
  final ScrollController scrollController;

  @override
  State<_BookSheet> createState() => _BookSheetState();
}

class _BookSheetState extends State<_BookSheet> {
  // Made once: the sheet is built again at each download progress step.
  late final String _summary = stripHtml(widget.entry.summary);
  double? _progress;
  String? _status;
  String? _downloaded;

  Future<void> _download(OpdsAcquisition acq) async {
    final services = ServicesScope.of(context);
    final library = services.library.value;
    // A text or office document goes to the app's own folder while the
    // library folders show book formats only: there it always shows.
    final inFolders = acq.format?.group == FormatGroup.book || library.scanDocuments;
    final target = inFolders ? services.openDownloadFolder : null;
    // A picked folder is written through the system: the file comes to the
    // app's temporary folder first.
    final viaTemp = target != null && services.storage.writesNatively(target);
    final folder = viaTemp ? '${services.storage.tempDir}/opds-download' : (target ?? services.booksDir);
    setState(() {
      _progress = 0;
      _status = 'Downloading...';
    });
    final client = OpdsClient(username: widget.catalog.username, password: widget.catalog.password);
    try {
      final name = [if (widget.entry.authors.isNotEmpty) widget.entry.authors.first, widget.entry.title].join(' - ');
      var path = await client.download(
        acq,
        folder,
        name,
        onProgress: (r, t) {
          if (mounted) setState(() => _progress = t == null || t == 0 ? null : r / t);
        },
      );
      if (viaTemp) {
        final temp = path;
        try {
          path = await services.storage.save(target, fileNameOf(temp), temp);
        } finally {
          await File(temp).delete().catchError((_) => File(temp));
        }
      }
      final readable = await services.scanner.addFile(path);
      if (!mounted) return;
      final where = FolderAccess.describe(path, library.folders);
      setState(() {
        _progress = 1;
        _downloaded = readable ? path : null;
        _status = readable ? 'Saved to $where' : 'Saved to $where\n$kCannotOpenMessage';
      });
    } on OpdsException catch (e) {
      if (mounted) {
        setState(() {
          _progress = null;
          _status = e.message;
        });
      }
    } on FileSystemException catch (e) {
      if (mounted) {
        setState(() {
          _progress = null;
          _status = 'The book was not saved: ${e.message}';
        });
      }
    } finally {
      client.close();
    }
  }

  @override
  Widget build(BuildContext context) {
    final e = widget.entry;
    final image = e.imageHref ?? e.thumbnailHref;
    final headers = OpdsClient.authHeaders(widget.catalog.username, widget.catalog.password);
    final busy = _status == 'Downloading...';
    return SafeArea(
      child: SingleChildScrollView(
        controller: widget.scrollController,
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (image != null)
                  SizedBox(
                    width: 96,
                    height: 144,
                    child: _catalogImage(image, headers, cacheWidth: 300, fallback: const Icon(Icons.menu_book, size: 48)),
                  ),
                if (image != null) const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(e.title, style: Theme.of(context).textTheme.titleMedium),
                      if (e.authors.isNotEmpty) Text(e.authors.join(', ')),
                    ],
                  ),
                ),
              ],
            ),
            // The actions come before the summary: a long summary does not
            // push them below the screen edge.
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final a in e.acquisitions)
                  FilledButton.tonal(
                    onPressed: a.isSupported && !busy ? () => _download(a) : null,
                    // Two files of one format (Project Gutenberg has two Kindle
                    // files): the name from the catalog tells them apart.
                    child: Text(
                      a.title.isNotEmpty && e.acquisitions.where((b) => b.label == a.label).length > 1
                          ? 'Download ${a.label}: ${a.title}'
                          : 'Download ${a.label}',
                    ),
                  ),
              ],
            ),
            if (e.acquisitions.every((a) => !a.isSupported))
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text('The catalog offers this book only in formats that the reader does not open.'),
              ),
            if (_status != null) ...[
              const SizedBox(height: 12),
              if (busy) LinearProgressIndicator(value: _progress),
              Text(_status!),
            ],
            if (_downloaded != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: FilledButton.icon(
                  icon: const Icon(Icons.menu_book),
                  label: const Text('Open'),
                  onPressed: () {
                    final path = _downloaded!;
                    Navigator.of(context)
                      ..pop()
                      ..push(MaterialPageRoute<void>(builder: (_) => ReaderScreen(path: path)));
                  },
                ),
              ),
            // The full summary, without a line limit: the sheet scrolls.
            if (_summary.isNotEmpty) ...[
              const SizedBox(height: 16),
              SelectableText(_summary),
            ],
          ],
        ),
      ),
    );
  }
}
