// Library folders: the folders that the library scans and the download
// folder. Folders come from the system folder picker (see folder_access.dart).
import 'dart:io';

import 'package:flutter/material.dart';

import '../app_services.dart';
import 'book_formats.dart';
import 'folder_access.dart';
import 'library_settings.dart';

/// Android 11 and later: the system picker does not give the whole shared
/// storage or the Download folder.
const String kAndroidPickerNote =
    'Android does not let apps use the whole internal storage or the Download folder. '
    'Pick a folder inside them.';

/// Shows the system folder picker. Returns null when the owner cancels.
/// [again] is a folder that lost its access (Android starts there).
Future<LibraryFolder?> pickLibraryFolder(BuildContext context, {LibraryFolder? again}) async {
  final services = ServicesScope.of(context);
  try {
    return await services.storage.pick(again: again);
  } on Exception catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('The folder cannot be used: $e')));
    }
    return null;
  }
}

class FoldersScreen extends StatelessWidget {
  const FoldersScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final services = ServicesScope.of(context);
    return ValueListenableBuilder<LibrarySettings>(
      valueListenable: services.library,
      builder: (context, s, _) {
        Future<void> save(LibrarySettings n) async {
          await services.updateLibrary(n);
          services.scanLibrary().ignore();
        }

        Future<void> add() async {
          final f = await pickLibraryFolder(context);
          if (f == null) return;
          final list = [for (final o in s.folders) o == f ? f : o];
          await save(s.copyWith(folders: list.contains(f) ? list : [...list, f]));
        }

        Future<void> again(LibraryFolder old) async {
          final f = await pickLibraryFolder(context, again: old);
          if (f == null) return;
          final list = <LibraryFolder>[];
          for (final o in s.folders) {
            final n = o == old ? f : o;
            if (!list.contains(n)) list.add(n);
          }
          final download = s.downloadFolder == old.location ? f.location : s.downloadFolder;
          await save(s.copyWith(folders: list, downloadFolder: () => download));
        }

        Future<void> remove(LibraryFolder f) async {
          await save(
            s.copyWith(
              folders: [...s.folders]..remove(f),
              downloadFolder: () => s.downloadFolder == f.location ? null : s.downloadFolder,
            ),
          );
          await services.releaseFolder(f);
        }

        final download = s.effectiveDownloadFolder;
        final downloadLabel = [
          for (final f in s.folders)
            if (f.location == download) f.label,
        ].firstOrNull;
        return Scaffold(
          appBar: AppBar(title: const Text('Library folders')),
          floatingActionButton: FloatingActionButton.extended(
            icon: const Icon(Icons.create_new_folder_outlined),
            label: const Text('Add folder'),
            onPressed: add,
          ),
          body: ListView(
            padding: const EdgeInsets.only(bottom: 96),
            children: [
              ListTile(
                title: const Text('Scanned folders'),
                subtitle: Text(
                  'Book files in these folders and their subfolders show in the library. '
                  'Books open in place; the app does not copy them into the library.'
                  '${Platform.isAndroid ? '\n$kAndroidPickerNote' : ''}',
                ),
              ),
              for (final f in s.folders) _FolderTile(folder: f, onAgain: () => again(f), onRemove: () => remove(f)),
              if (s.folders.isEmpty) const ListTile(title: Text('No folders.')),
              SwitchListTile(
                secondary: const Icon(Icons.description_outlined),
                title: const Text('Also show text and office documents'),
                subtitle: Text(
                  'Off: the folders show book formats only (${formatLabels(FormatGroup.book)}). '
                  'On: also ${formatLabels(FormatGroup.document)}. '
                  'A document that you open or download yourself always shows.',
                ),
                value: s.scanDocuments,
                onChanged: (v) => save(s.copyWith(scanDocuments: v)),
              ),
              const Divider(),
              ListTile(
                leading: const Icon(Icons.download),
                title: const Text('Download folder'),
                subtitle: Text(downloadLabel ?? 'App storage (add a folder to choose one)'),
                onTap: s.folders.isEmpty
                    ? null
                    : () async {
                        final picked = await _chooseDownloadFolder(context, s, download);
                        if (picked == null) return;
                        await services.updateLibrary(s.copyWith(downloadFolder: () => picked.location));
                      },
              ),
            ],
          ),
        );
      },
    );
  }
}

class _FolderTile extends StatelessWidget {
  const _FolderTile({required this.folder, required this.onAgain, required this.onRemove});

  final LibraryFolder folder;
  final VoidCallback onAgain;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final open = ServicesScope.of(context).storage.isOpen(folder);
    return ListTile(
      leading: Icon(open ? Icons.folder : Icons.folder_off),
      title: Text(folder.label),
      subtitle: open ? null : const Text('No access. Tap to pick this folder again.'),
      onTap: open ? null : onAgain,
      trailing: IconButton(icon: const Icon(Icons.remove_circle_outline), tooltip: 'Remove', onPressed: onRemove),
    );
  }
}

/// Lets the owner choose one of the library folders for downloads.
Future<LibraryFolder?> _chooseDownloadFolder(BuildContext context, LibrarySettings s, String? current) {
  return showDialog<LibraryFolder>(
    context: context,
    builder: (context) => SimpleDialog(
      title: const Text('Download folder'),
      children: [
        for (final f in s.folders)
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, f),
            child: Row(
              children: [
                Icon(f.location == current ? Icons.radio_button_checked : Icons.radio_button_unchecked),
                const SizedBox(width: 12),
                Expanded(child: Text(f.label)),
              ],
            ),
          ),
      ],
    ),
  );
}
