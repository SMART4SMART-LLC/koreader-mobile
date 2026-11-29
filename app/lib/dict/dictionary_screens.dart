// Dictionary lookup sheet and dictionary settings.
import 'dart:io';

import 'package:flutter/material.dart';

import '../app_services.dart';
import '../library/folder_access.dart';
import '../library/folders_screen.dart';
import 'dict_download_screens.dart';
import 'dictionary_service.dart';
import 'html_article.dart';
import 'stardict.dart';

Future<void> showDictionary(BuildContext context, String word) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.55,
      maxChildSize: 0.95,
      builder: (context, scroll) => _DictionarySheet(word: word, scroll: scroll),
    ),
  );
}

class _DictionarySheet extends StatefulWidget {
  const _DictionarySheet({required this.word, required this.scroll});

  final String word;
  final ScrollController scroll;

  @override
  State<_DictionarySheet> createState() => _DictionarySheetState();
}

class _DictionarySheetState extends State<_DictionarySheet> {
  late final _query = TextEditingController(text: lookupVariants(widget.word).firstOrNull ?? widget.word.trim());
  Future<List<DictResult>>? _results;

  /// The words before the entry links that the user followed.
  final List<String> _back = [];

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _results ??= _lookup();
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<List<DictResult>> _lookup() => ServicesScope.of(context).dictionaries.lookup(_query.text);

  /// A link to another entry: looks the word up in this panel.
  void _follow(String word) {
    setState(() {
      _back.add(_query.text);
      _query.text = word;
      _results = _lookup();
    });
    if (widget.scroll.hasClients) widget.scroll.jumpTo(0);
  }

  void _goBack() {
    if (_back.isEmpty) return;
    setState(() {
      _query.text = _back.removeLast();
      _results = _lookup();
    });
  }

  void _showAddress(String href) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text('Link to $href')));
  }

  @override
  Widget build(BuildContext context) {
    final service = ServicesScope.of(context).dictionaries;
    final text = Theme.of(context).textTheme;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: TextField(
            controller: _query,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              prefixIcon: _back.isEmpty
                  ? const Icon(Icons.search)
                  : IconButton(icon: const Icon(Icons.arrow_back), tooltip: 'Back', onPressed: _goBack),
              suffixIcon: IconButton(
                icon: const Icon(Icons.settings_outlined),
                tooltip: 'Dictionaries',
                onPressed: () =>
                    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const DictionariesScreen())),
              ),
            ),
            onSubmitted: (_) => setState(() {
              _back.clear();
              _results = _lookup();
            }),
          ),
        ),
        Expanded(
          child: FutureBuilder<List<DictResult>>(
            future: _results,
            builder: (context, snap) {
              if (snap.connectionState != ConnectionState.done) {
                return const Center(child: CircularProgressIndicator());
              }
              final list = snap.data ?? const <DictResult>[];
              if (list.isEmpty) {
                final none = service.dictionaries.value.isEmpty;
                return ListView(
                  controller: widget.scroll,
                  padding: const EdgeInsets.all(24),
                  children: [
                    Text(
                      none
                          ? 'No dictionaries.\n\nDownload a dictionary, or put StarDict dictionaries (.ifo, .idx, '
                                '.dict or .dict.dz files) in a folder on the device and add that folder in '
                                'Dictionaries (the settings button above).'
                          : 'No entry for "${_query.text.trim()}".',
                    ),
                    if (none && service.catalog != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 16),
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: FilledButton.tonalIcon(
                            icon: const Icon(Icons.download),
                            label: const Text('Download dictionaries'),
                            onPressed: () =>
                                Navigator.of(context)
                                    .push(MaterialPageRoute<void>(builder: (_) => const DictDownloadScreen())),
                          ),
                        ),
                      ),
                  ],
                );
              }
              // One selection area for all results: the text of formatted
              // articles and of plain articles can be selected.
              return SelectionArea(
                child: ListView.separated(
                  controller: widget.scroll,
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                  itemCount: list.length,
                  separatorBuilder: (_, _) => const Divider(height: 24),
                  itemBuilder: (context, i) {
                    final r = list[i];
                    final html = r.html;
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          r.dictionary,
                          style: text.labelMedium?.copyWith(color: Theme.of(context).colorScheme.primary),
                        ),
                        const SizedBox(height: 4),
                        Text(r.word, style: text.titleMedium),
                        const SizedBox(height: 4),
                        if (html != null && html.length <= kMaxHtmlArticleChars)
                          HtmlArticle(
                            html: html,
                            fallbackText: r.text,
                            css: r.css,
                            resDir: r.resDir,
                            onEntryLink: _follow,
                            onOtherLink: _showAddress,
                          )
                        else
                          Text(r.text),
                      ],
                    );
                  },
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class DictionariesScreen extends StatefulWidget {
  const DictionariesScreen({super.key});

  @override
  State<DictionariesScreen> createState() => _DictionariesScreenState();
}

class _DictionariesScreenState extends State<DictionariesScreen> {
  bool _refreshing = false;

  Future<void> _refresh() async {
    setState(() => _refreshing = true);
    await ServicesScope.of(context).dictionaries.refresh();
    if (mounted) setState(() => _refreshing = false);
  }

  Future<void> _delete(StarDictInfo d) async {
    final service = ServicesScope.of(context).dictionaries;
    final go = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete dictionary'),
        content: Text('"${d.name}" will be removed from the device. You can download it again.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(context).pop(true), child: const Text('Delete')),
        ],
      ),
    );
    if (go != true) return;
    try {
      await service.deleteDownloaded(d);
    } on FileSystemException {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('The dictionary could not be deleted.')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final service = ServicesScope.of(context).dictionaries;
    return ValueListenableBuilder<DictSettings>(
      valueListenable: service.settings,
      builder: (context, s, _) => ValueListenableBuilder<List<StarDictInfo>>(
        valueListenable: service.dictionaries,
        builder: (context, dicts, _) => Scaffold(
          appBar: AppBar(
            title: const Text('Dictionaries'),
            actions: [
              IconButton(
                icon: _refreshing
                    ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.refresh),
                tooltip: 'Refresh',
                onPressed: _refreshing ? null : _refresh,
              ),
            ],
          ),
          body: CustomScrollView(
            slivers: [
              if (service.catalog != null)
                SliverToBoxAdapter(
                  child: ListTile(
                    leading: const Icon(Icons.download),
                    title: const Text('Download dictionaries'),
                    subtitle: const Text('Dictionaries from the KOReader list, sorted by language.'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () =>
                        Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const DictDownloadScreen())),
                  ),
                ),
              if (service.catalog != null) const SliverToBoxAdapter(child: Divider()),
              const SliverToBoxAdapter(
                child: ListTile(
                  title: Text('Folders'),
                  subtitle: Text('StarDict dictionaries in these folders and their subfolders are used.'),
                ),
              ),
              SliverList.list(
                children: [
                  for (final f in s.folders)
                    ListTile(
                      leading: Icon(service.isOpen(f) ? Icons.folder : Icons.folder_off),
                      title: Text(f.label),
                      subtitle: service.isOpen(f) ? null : const Text('No access. Tap to pick this folder again.'),
                      onTap: service.isOpen(f)
                          ? null
                          : () async {
                              final n = await pickLibraryFolder(context, again: f);
                              if (n == null) return;
                              final list = <LibraryFolder>[];
                              for (final o in s.folders) {
                                final x = o == f ? n : o;
                                if (!list.contains(x)) list.add(x);
                              }
                              await service.updateSettings(s.copyWith(folders: list));
                              await _refresh();
                            },
                      trailing: IconButton(
                        icon: const Icon(Icons.remove_circle_outline),
                        tooltip: 'Remove',
                        onPressed: () async {
                          await service.updateSettings(s.copyWith(folders: [...s.folders]..remove(f)));
                          if (context.mounted) await ServicesScope.of(context).releaseFolder(f);
                          await _refresh();
                        },
                      ),
                    ),
                  ListTile(
                    leading: const Icon(Icons.create_new_folder_outlined),
                    title: const Text('Add folder'),
                    onTap: () async {
                      final f = await pickLibraryFolder(context);
                      if (f == null) return;
                      final list = [for (final o in s.folders) o == f ? f : o];
                      await service.updateSettings(s.copyWith(folders: list.contains(f) ? list : [...list, f]));
                      await _refresh();
                    },
                  ),
                  const Divider(),
                  ListTile(
                    title: const Text('Dictionaries'),
                    subtitle: Text(dicts.isEmpty ? 'None found.' : 'Drag to change the order of the results.'),
                  ),
                ],
              ),
              SliverReorderableList(
                itemCount: dicts.length,
                onReorderItem: (from, to) {
                  final list = [...dicts];
                  final item = list.removeAt(from);
                  list.insert(to, item);
                  service.dictionaries.value = list;
                  service.updateSettings(s.copyWith(order: [for (final d in list) service.keyOf(d)]));
                },
                itemBuilder: (context, i) {
                  final d = dicts[i];
                  final key = service.keyOf(d);
                  final downloaded = service.isDownloaded(d);
                  return Material(
                    key: ValueKey(d.ifoPath),
                    child: ListTile(
                      leading: ReorderableDragStartListener(index: i, child: const Icon(Icons.drag_handle)),
                      title: Text(d.name),
                      subtitle: Text(downloaded ? '${d.wordCount} words, downloaded' : '${d.wordCount} words'),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (downloaded)
                            IconButton(
                              icon: const Icon(Icons.delete_outline),
                              tooltip: 'Delete',
                              onPressed: () => _delete(d),
                            ),
                          Switch.adaptive(
                            value: !s.disabled.contains(key),
                            onChanged: (on) {
                              final disabled = {...s.disabled};
                              on ? disabled.remove(key) : disabled.add(key);
                              service.updateSettings(s.copyWith(disabled: disabled));
                            },
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}
