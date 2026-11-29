import Flutter
import UIKit
import UniformTypeIdentifiers

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let folders = FolderAccess()

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    // Storage calls from the Dart side (lib/app_services.dart,
    // lib/library/folder_access.dart).
    let storage = FlutterMethodChannel(
      name: "epub_reader/storage",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    storage.setMethodCallHandler { [folders = self.folders] call, result in
      switch call.method {
      case "excludeFromBackup":
        // Downloaded dictionaries can be downloaded again, so they are
        // kept out of the iCloud and computer backups.
        guard let path = call.arguments as? String else {
          result(FlutterError(code: "argument", message: "path expected", details: nil))
          return
        }
        var url = URL(fileURLWithPath: path, isDirectory: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        do {
          try url.setResourceValues(values)
          result(nil)
        } catch {
          result(FlutterError(code: "io", message: error.localizedDescription, details: nil))
        }
      default:
        folders.handle(call, result: result)
      }
    }
  }
}

/// Folders from the system folder picker. A picked folder is a
/// security-scoped URL; a bookmark opens it again after a restart. While a
/// folder is open the app reads its files by path. Reads, writes and
/// deletes go through NSFileCoordinator, so that a file provider (iCloud
/// Drive, Nextcloud and others) downloads a file before it is read and
/// takes a file that the app wrote.
final class FolderAccess: NSObject, UIDocumentPickerDelegate {
  /// Open folders: path -> URL whose access was started.
  private var open: [String: URL] = [:]
  private var pending: FlutterResult?
  private let queue = DispatchQueue(label: "folder-access", qos: .userInitiated, attributes: .concurrent)

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "pickFolder":
      pick(result)
    case "openFolders":
      result(openFolders(args["bookmarks"] as? [String] ?? []))
    case "releaseFolder":
      if let path = args["location"] as? String, let url = open.removeValue(forKey: path) {
        url.stopAccessingSecurityScopedResource()
      }
      result(nil)
    case "prepareFolders":
      let roots = (args["locations"] as? [String] ?? []).compactMap { open[$0] }
      let suffixes = args["suffixes"] as? [String] ?? []
      background(result) {
        for root in roots { FolderAccess.prepare(root, suffixes: suffixes) }
        return nil
      }
    case "materialize":
      guard let path = args["location"] as? String else { return Self.argumentError(result) }
      background(result) {
        try FolderAccess.materialize(URL(fileURLWithPath: path))
        return nil
      }
    case "saveFile":
      guard let folder = args["folder"] as? String, let name = args["name"] as? String,
        let source = args["source"] as? String
      else { return Self.argumentError(result) }
      let ext = args["extension"] as? String
      background(result) { try FolderAccess.save(folder: folder, name: name, extension: ext, source: source) }
    case "delete":
      guard let path = args["location"] as? String else { return Self.argumentError(result) }
      background(result) {
        try FolderAccess.delete(URL(fileURLWithPath: path))
        return true
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private static func argumentError(_ result: FlutterResult) {
    result(FlutterError(code: "argument", message: "arguments expected", details: nil))
  }

  /// Runs [work] off the main thread and answers on it.
  private func background(_ result: @escaping FlutterResult, _ work: @escaping () throws -> Any?) {
    queue.async {
      do {
        let value = try work()
        DispatchQueue.main.async { result(value) }
      } catch {
        DispatchQueue.main.async {
          result(FlutterError(code: "io", message: error.localizedDescription, details: nil))
        }
      }
    }
  }

  // MARK: Picking

  private func pick(_ result: @escaping FlutterResult) {
    guard pending == nil else {
      result(FlutterError(code: "busy", message: "The folder picker is open.", details: nil))
      return
    }
    guard let top = Self.topViewController() else {
      result(FlutterError(code: "picker", message: "No window for the folder picker.", details: nil))
      return
    }
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
    picker.delegate = self
    picker.allowsMultipleSelection = false
    pending = result
    top.present(picker, animated: true)
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard let result = pending else { return }
    pending = nil
    guard let url = urls.first else {
      result(nil)
      return
    }
    guard url.startAccessingSecurityScopedResource() else {
      result(FlutterError(code: "access", message: "The folder cannot be opened.", details: nil))
      return
    }
    do {
      let bookmark = try url.bookmarkData(
        options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
      keepOpen(url)
      result(["location": url.path, "label": Self.label(url), "bookmark": bookmark.base64EncodedString()])
    } catch {
      url.stopAccessingSecurityScopedResource()
      result(FlutterError(code: "bookmark", message: error.localizedDescription, details: nil))
    }
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    pending?(nil)
    pending = nil
  }

  /// Opens the folders of [bookmarks]. For each: its path, label and
  /// bookmark (a new one when the old one is stale), or null.
  private func openFolders(_ bookmarks: [String]) -> [Any] {
    return bookmarks.map { b -> Any in
      guard let data = Data(base64Encoded: b) else { return NSNull() }
      var stale = false
      guard
        let url = try? URL(
          resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale),
        url.startAccessingSecurityScopedResource()
      else { return NSNull() }
      var bookmark = b
      if stale,
        let fresh = try? url.bookmarkData(
          options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
      {
        bookmark = fresh.base64EncodedString()
      }
      keepOpen(url)
      return ["location": url.path, "label": Self.label(url), "bookmark": bookmark]
    }
  }

  /// Keeps one started access for each folder (the library and the
  /// dictionaries can use the same folder).
  private func keepOpen(_ url: URL) {
    if open[url.path] != nil {
      url.stopAccessingSecurityScopedResource()
    } else {
      open[url.path] = url
    }
  }

  private static func topViewController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let windows = scenes.flatMap { $0.windows }
    var top = (windows.first { $0.isKeyWindow } ?? windows.first)?.rootViewController
    while let presented = top?.presentedViewController { top = presented }
    return top
  }

  /// "iCloud Drive/Books", or the folder name.
  private static func label(_ url: URL) -> String {
    let path = url.path
    if let r = path.range(of: "/Mobile Documents/com~apple~CloudDocs") {
      return "iCloud Drive" + path[r.upperBound...]
    }
    return (try? url.resourceValues(forKeys: [.localizedNameKey]).localizedName) ?? url.lastPathComponent
  }

  // MARK: Files

  /// Lists [root] through the file coordinator (a file provider fills in
  /// the folder) and downloads the files whose names end with one of
  /// [suffixes] that are only in the cloud.
  private static func prepare(_ root: URL, suffixes: [String]) {
    var files: [URL] = []
    var error: NSError?
    NSFileCoordinator().coordinate(readingItemAt: root, options: [], error: &error) { url in
      let keys: [URLResourceKey] = [.isDirectoryKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
      guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys) else { return }
      for case let f as URL in e {
        var name = f.lastPathComponent
        var target = f
        if name.hasPrefix(".") {
          // iCloud Drive shows a file that is not downloaded as ".name.icloud".
          guard name.hasSuffix(".icloud"), name.count > 8 else {
            if (try? f.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { e.skipDescendants() }
            continue
          }
          name = String(name.dropFirst().dropLast(7))
          target = f.deletingLastPathComponent().appendingPathComponent(name)
        }
        let lower = name.lowercased()
        guard suffixes.contains(where: { lower.hasSuffix($0) }) else { continue }
        if target != f {
          files.append(target)
          continue
        }
        let v = try? f.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
        if v?.isUbiquitousItem == true && v?.ubiquitousItemDownloadingStatus != .current { files.append(f) }
      }
    }
    for f in files { try? materialize(f) }
  }

  /// Makes the file at [url] local: a file provider downloads it if it is
  /// only in the cloud.
  private static func materialize(_ url: URL) throws {
    try? FileManager.default.startDownloadingUbiquitousItem(at: url)
    var error: NSError?
    NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { _ in }
    if let error = error { throw error }
  }

  /// Copies [source] into [folder] as [name]; a name that is taken gets a
  /// number before [extension] (the book format, which can have two parts).
  /// Returns the path of the new file.
  private static func save(folder: String, name: String, extension ext: String?, source: String) throws -> String {
    let fm = FileManager.default
    let dir = URL(fileURLWithPath: folder, isDirectory: true)
    let suffix: String
    if let ext = ext, name.lowercased().hasSuffix(ext) {
      suffix = String(name.suffix(ext.count))
    } else if let dot = name.lastIndex(of: "."), dot != name.startIndex {
      suffix = String(name[dot...])
    } else {
      suffix = ""
    }
    let stem = String(name.dropLast(suffix.count))
    var target = dir.appendingPathComponent(name)
    var i = 2
    while fm.fileExists(atPath: target.path) {
      target = dir.appendingPathComponent("\(stem) (\(i))\(suffix)")
      i += 1
    }
    var error: NSError?
    var failure: Error?
    NSFileCoordinator().coordinate(writingItemAt: target, options: .forReplacing, error: &error) { url in
      do {
        try fm.copyItem(at: URL(fileURLWithPath: source), to: url)
      } catch {
        failure = error
      }
    }
    if let e = error ?? failure { throw e }
    return target.path
  }

  private static func delete(_ url: URL) throws {
    var error: NSError?
    var failure: Error?
    NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &error) { u in
      do {
        try FileManager.default.removeItem(at: u)
      } catch let e as NSError where e.domain == NSCocoaErrorDomain && e.code == NSFileNoSuchFileError {
        // Gone already.
      } catch {
        failure = error
      }
    }
    if let e = error ?? failure { throw e }
  }
}
