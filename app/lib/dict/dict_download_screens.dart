// Download of dictionaries: language list, dictionaries of a language, and
// the download dialog. The steps are those of the KOReader menu "Download
// dictionaries".
import 'package:flutter/material.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../app_services.dart';
import 'dict_catalog.dart';
import 'dict_download.dart';
import 'dictionary_service.dart';

/// "1.5 MB": a file size for a message.
String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  if (bytes < 1024 * 1024 * 1024) return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

/// The text that tells the user where the list came from. Null for the
/// list read from the network.
String? catalogSourceNote(DictCatalog catalog) {
  String day(DateTime d) {
    final l = d.toLocal();
    return '${l.year}-${l.month.toString().padLeft(2, '0')}-${l.day.toString().padLeft(2, '0')}';
  }

  final date = catalog.date;
  return switch (catalog.source) {
    CatalogSource.network => null,
    CatalogSource.saved =>
      'The current list could not be read from the network. '
          'This is the list that was read${date == null ? ' before' : ' on ${day(date)}'}.',
    CatalogSource.bundled =>
      'The current list could not be read from the network. '
          'This is the list that came with the app${date == null ? '' : ' (${day(date)})'}.',
  };
}

class DictDownloadScreen extends StatefulWidget {
  const DictDownloadScreen({super.key});

  @override
  State<DictDownloadScreen> createState() => _DictDownloadScreenState();
}

class _DictDownloadScreenState extends State<DictDownloadScreen> {
  Future<DictCatalog>? _catalog;
  String _filter = '';

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _catalog ??= ServicesScope.of(context).dictionaries.catalog?.load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Download dictionaries')),
      body: FutureBuilder<DictCatalog>(
        future: _catalog,
        builder: (context, snap) {
          if (_catalog != null && snap.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          final catalog = snap.data;
          if (catalog == null || catalog.entries.isEmpty) {
            return const Padding(
              padding: EdgeInsets.all(24),
              child: Text('The list of dictionaries is not available.'),
            );
          }
          final languages = catalog.byLanguage();
          final filter = _filter.trim().toLowerCase();
          final names = [
            for (final n in languages.keys)
              if (filter.isEmpty || n.toLowerCase().contains(filter)) n,
          ];
          final note = catalogSourceNote(catalog);
          return Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                child: TextField(
                  decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Language'),
                  onChanged: (v) => setState(() => _filter = v),
                ),
              ),
              if (note != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Text(note, style: Theme.of(context).textTheme.bodySmall),
                ),
              Expanded(
                child: ListView.builder(
                  itemCount: names.length,
                  itemBuilder: (context, i) {
                    final name = names[i];
                    final dicts = languages[name]!;
                    return ListTile(
                      title: Text(name),
                      trailing: Text('${dicts.length}'),
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => DictLanguageScreen(catalog: catalog, language: name, entries: dicts),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// Which dictionaries of a language are listed.
enum DictFilter { all, monolingual, bilingual }

class DictLanguageScreen extends StatefulWidget {
  const DictLanguageScreen({super.key, required this.catalog, required this.language, required this.entries});

  final DictCatalog catalog;
  final String language;
  final List<CatalogEntry> entries;

  @override
  State<DictLanguageScreen> createState() => _DictLanguageScreenState();
}

class _DictLanguageScreenState extends State<DictLanguageScreen> {
  DictFilter _filter = DictFilter.all;

  String _pair(CatalogEntry e) => e.monolingual
      ? widget.catalog.languageName(e.langIn)
      : '${widget.catalog.languageName(e.langIn)} - ${widget.catalog.languageName(e.langOut)}';

  Future<void> _download(CatalogEntry entry) async {
    final service = ServicesScope.of(context).dictionaries;
    final installed = service.downloader?.isInstalled(entry) ?? false;
    final go = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(entry.name),
        content: Text(
          [
            'Language: ${_pair(entry)}',
            if (entry.entries != null) 'Entries: ${entry.entries}',
            'License: ${entry.license.isEmpty ? 'not given' : entry.license}',
            if (installed) '\nThis dictionary is on the device. A new download replaces it.',
          ].join('\n'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(context).pop(true), child: const Text('Download')),
        ],
      ),
    );
    if (go != true || !mounted) return;
    final done = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _DownloadDialog(entry: entry, service: service),
    );
    if (!mounted) return;
    setState(() {});
    if (done == true) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Dictionary downloaded')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final downloader = ServicesScope.of(context).dictionaries.downloader;
    final list = [
      for (final e in widget.entries)
        if (_filter == DictFilter.all || (_filter == DictFilter.monolingual) == e.monolingual) e,
    ];
    return Scaffold(
      appBar: AppBar(title: Text(widget.language)),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            // Chips, not a segmented button: they take the width of their
            // text and wrap on a narrow screen.
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final (filter, label) in const [
                  (DictFilter.all, 'All'),
                  (DictFilter.monolingual, 'One language'),
                  (DictFilter.bilingual, 'Bilingual'),
                ])
                  ChoiceChip(
                    label: Text(label),
                    selected: _filter == filter,
                    onSelected: (_) => setState(() => _filter = filter),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: Text('Available dictionaries: ${list.length}', style: Theme.of(context).textTheme.bodySmall),
            ),
          ),
          Expanded(
            child: ListView.builder(
              itemCount: list.length,
              itemBuilder: (context, i) {
                final e = list[i];
                final installed = downloader?.isInstalled(e) ?? false;
                return ListTile(
                  title: Text(e.name),
                  subtitle: Text([_pair(e), if (e.entries != null) '${e.entries} entries'].join(', ')),
                  trailing: installed ? const Icon(Icons.download_done, semanticLabel: 'On the device') : null,
                  onTap: () => _download(e),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

enum _Stage { size, confirm, download, extract, failed }

/// Size request, confirmation, download with progress, extraction.
/// Closes with true when the dictionary is on the device.
class _DownloadDialog extends StatefulWidget {
  const _DownloadDialog({required this.entry, required this.service});

  final CatalogEntry entry;
  final DictionaryService service;

  @override
  State<_DownloadDialog> createState() => _DownloadDialogState();
}

class _DownloadDialogState extends State<_DownloadDialog> {
  _Stage _stage = _Stage.size;
  int? _size;
  int _received = 0;
  int? _total;
  String _error = '';
  final DownloadCancel _cancel = DownloadCancel();

  @override
  void initState() {
    super.initState();
    _askSize();
  }

  @override
  void dispose() {
    _cancel.cancel();
    super.dispose();
  }

  void _set(VoidCallback change) {
    if (mounted) setState(change);
  }

  Future<void> _askSize() async {
    try {
      final size = await widget.service.downloader?.fetchSize(widget.entry);
      _set(() {
        _size = size;
        _stage = _Stage.confirm;
      });
    } on DictDownloadException catch (e) {
      _set(() {
        _error = e.message;
        _stage = _Stage.failed;
      });
    }
  }

  Future<void> _run() async {
    setState(() {
      _stage = _Stage.download;
      _total = _size;
    });
    // The download stops when the device sleeps, so keep the screen on.
    // The state from before is put back at the end (the reader has its
    // own setting).
    var wasOn = false;
    try {
      wasOn = await WakelockPlus.enabled;
      await WakelockPlus.enable();
    } catch (_) {}
    var lastShown = 0;
    try {
      await widget.service.install(
        widget.entry,
        cancel: _cancel,
        onProgress: (received, total) {
          // A new frame for each 64 KB is enough.
          if (received - lastShown < 64 * 1024 && received != total) return;
          lastShown = received;
          _set(() {
            _received = received;
            _total = total ?? _total;
          });
        },
        onExtract: () => _set(() => _stage = _Stage.extract),
      );
      if (mounted) Navigator.of(context).pop(true);
    } on DictDownloadCancelled {
      if (mounted) Navigator.of(context).pop(false);
    } on DictDownloadException catch (e) {
      _set(() {
        _error = e.message;
        _stage = _Stage.failed;
      });
    } finally {
      if (!wasOn) {
        try {
          await WakelockPlus.disable();
        } catch (_) {}
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final busy = _stage == _Stage.download || _stage == _Stage.extract;
    final total = _total;
    return PopScope(
      canPop: !busy,
      child: AlertDialog(
        title: Text(widget.entry.name),
        content: switch (_stage) {
          _Stage.size => const Row(
            children: [
              SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
              SizedBox(width: 16),
              Expanded(child: Text('Asking the server for the size...')),
            ],
          ),
          _Stage.confirm => Text(
            _size == null
                ? 'The server did not give the size of the dictionary. Continue with the download?'
                : 'The size of the dictionary is ${formatBytes(_size!)}. Continue with the download?',
          ),
          _Stage.download => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              LinearProgressIndicator(value: total != null && total > 0 ? (_received / total).clamp(0, 1) : null),
              const SizedBox(height: 12),
              Text(
                total != null
                    ? 'Downloading: ${formatBytes(_received)} of ${formatBytes(total)}'
                    : 'Downloading: ${formatBytes(_received)}',
              ),
            ],
          ),
          _Stage.extract => const Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [LinearProgressIndicator(), SizedBox(height: 12), Text('Extracting...')],
          ),
          _Stage.failed => Text('Download failed.\n\n$_error'),
        },
        actions: switch (_stage) {
          _Stage.size => [TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Cancel'))],
          _Stage.confirm => [
            TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Cancel')),
            FilledButton(onPressed: _run, child: const Text('Download')),
          ],
          _Stage.download => [TextButton(onPressed: _cancel.cancel, child: const Text('Cancel'))],
          _Stage.extract => const [],
          _Stage.failed => [TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Close'))],
        },
      ),
    );
  }
}
