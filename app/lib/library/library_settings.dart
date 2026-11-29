// Library settings: scanned folders, download folder, view and sort.
import 'dart:convert';

import 'folder_access.dart';

enum LibraryView {
  card('Cards'),
  list('List'),
  cover('Covers');

  const LibraryView(this.label);

  final String label;
}

enum LibrarySort {
  recent('Recently read'),
  title('Title'),
  author('Author'),
  added('Recently added'),
  progress('Progress');

  const LibrarySort(this.label);

  final String label;
}

class LibrarySettings {
  const LibrarySettings({
    this.folders = const [],
    this.downloadFolder,
    this.scanDocuments = false,
    this.view = LibraryView.card,
    this.sort = LibrarySort.recent,
  });

  final List<LibraryFolder> folders;

  /// Location of the folder for OPDS downloads (one of [folders]). Null:
  /// the first library folder, or the app's own folder when there is none.
  final String? downloadFolder;

  /// The scan of the folders also takes text and office documents (TXT,
  /// HTML, RTF, DOC and so on). Off: it takes book formats only, because a
  /// folder such as Download holds many documents that are not books.
  final bool scanDocuments;
  final LibraryView view;
  final LibrarySort sort;

  String? get effectiveDownloadFolder => downloadFolder ?? (folders.isNotEmpty ? folders.first.location : null);

  LibrarySettings copyWith({
    List<LibraryFolder>? folders,
    String? Function()? downloadFolder,
    bool? scanDocuments,
    LibraryView? view,
    LibrarySort? sort,
  }) => LibrarySettings(
    folders: folders ?? this.folders,
    downloadFolder: downloadFolder != null ? downloadFolder() : this.downloadFolder,
    scanDocuments: scanDocuments ?? this.scanDocuments,
    view: view ?? this.view,
    sort: sort ?? this.sort,
  );

  String encode() => jsonEncode({
    'folders': [for (final f in folders) f.toJson()],
    'downloadFolder': downloadFolder,
    'scanDocuments': scanDocuments,
    'view': view.name,
    'sort': sort.name,
  });

  static LibrarySettings decode(String? text) {
    if (text == null) return const LibrarySettings();
    try {
      final j = jsonDecode(text) as Map<String, dynamic>;
      return LibrarySettings(
        folders: LibraryFolder.listFromJson(j['folders']),
        downloadFolder: j['downloadFolder'] as String?,
        scanDocuments: j['scanDocuments'] == true,
        view: LibraryView.values.firstWhere((v) => v.name == j['view'], orElse: () => LibraryView.card),
        sort: LibrarySort.values.firstWhere((s) => s.name == j['sort'], orElse: () => LibrarySort.recent),
      );
    } catch (_) {
      return const LibrarySettings();
    }
  }
}
