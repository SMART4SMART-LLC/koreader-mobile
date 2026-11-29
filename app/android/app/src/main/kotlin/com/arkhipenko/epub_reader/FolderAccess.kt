package com.arkhipenko.epub_reader

// Folders from the system folder picker (Storage Access Framework), for
// lib/library/folder_access.dart. A file in a picked folder (a document
// tree) has the location "<tree URI>/<subfolder>/<file name>", made of
// display names. The app has no path access to these files: this class
// lists, copies, writes and deletes them.

import android.app.Activity
import android.content.Intent
import android.database.Cursor
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.storage.StorageManager
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import android.webkit.MimeTypeMap
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors

class FolderAccess(private val activity: Activity) : MethodChannel.MethodCallHandler {
    private val resolver get() = activity.contentResolver
    private val io = Executors.newFixedThreadPool(3)
    private val main = Handler(Looper.getMainLooper())
    private var pending: MethodChannel.Result? = null

    /** Location -> document URI, from the listings. */
    private val documents = ConcurrentHashMap<String, Uri>()

    private class Row(val id: String, val name: String, val dir: Boolean, val size: Long, val modified: Long)

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method == "pickFolder") {
            pick(call.argument<String>("initial"), result)
            return
        }
        background(result) {
            when (call.method) {
                "releaseFolder" -> release(call.text("location"))
                "checkFolders" -> call.texts("locations").map { check(it) }
                "listTree" -> list(call.text("location"), call.texts("suffixes"))
                "stat" -> stat(call.text("location"))
                "copyToFile" -> copy(call.text("location"), File(call.text("path")))
                "delete" -> delete(call.text("location"))
                "saveFile" -> save(call.text("folder"), call.text("name"), call.argument<String>("extension"), File(call.text("source")))
                "mirrorTree" -> mirror(call.text("location"), File(call.text("path")), call.texts("suffixes"), call.texts("dirs"))
                else -> throw NotImplementedError(call.method)
            }
        }
    }

    private fun MethodCall.text(name: String): String =
        argument<String>(name) ?: throw IllegalArgumentException("$name expected")

    private fun MethodCall.texts(name: String): List<String> = argument<List<String>>(name) ?: emptyList()

    /** Runs [work] off the main thread and answers on it. */
    private fun background(result: MethodChannel.Result, work: () -> Any?) {
        io.execute {
            try {
                val value = work()
                main.post { result.success(if (value == Unit) null else value) }
            } catch (e: NotImplementedError) {
                main.post { result.notImplemented() }
            } catch (e: Exception) {
                main.post { result.error("io", e.message ?: e.javaClass.simpleName, null) }
            }
        }
    }

    // --- Picking -----------------------------------------------------------

    private fun pick(initial: String?, result: MethodChannel.Result) {
        if (pending != null) {
            result.error("busy", "The folder picker is open.", null)
            return
        }
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).addFlags(
            Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or Intent.FLAG_GRANT_PREFIX_URI_PERMISSION,
        )
        if (initial != null) intent.putExtra(DocumentsContract.EXTRA_INITIAL_URI, Uri.parse(initial))
        pending = result
        try {
            activity.startActivityForResult(intent, REQUEST_PICK)
        } catch (e: Exception) {
            pending = null
            result.error("picker", e.message ?: "No folder picker on this device.", null)
        }
    }

    /** Takes the picker's answer. Returns false for another request. */
    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_PICK) return false
        val result = pending ?: return true
        pending = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            result.success(null)
            return true
        }
        val flags = data.flags and (Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
        background(result) {
            // The access stays after a restart of the app.
            resolver.takePersistableUriPermission(uri, flags)
            mapOf("location" to uri.toString(), "label" to label(uri))
        }
        return true
    }

    private fun release(location: String) {
        val uri = Uri.parse(location)
        for (p in resolver.persistedUriPermissions) {
            if (p.uri == uri) {
                var flags = 0
                if (p.isReadPermission) flags = flags or Intent.FLAG_GRANT_READ_URI_PERMISSION
                if (p.isWritePermission) flags = flags or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                resolver.releasePersistableUriPermission(uri, flags)
            }
        }
        documents.keys.removeAll { it == location || it.startsWith("$location/") }
    }

    /** True when the app still holds the access to the tree [location]. */
    private fun check(location: String): Boolean {
        if (treeOf(location) != location) return false
        val uri = Uri.parse(location)
        return resolver.persistedUriPermissions.any { it.uri == uri && it.isReadPermission }
    }

    /** "Internal storage/Books", "SD card/Books", "Nextcloud: Books". */
    private fun label(tree: Uri): String {
        val id = DocumentsContract.getTreeDocumentId(tree)
        if (tree.authority == EXTERNAL_STORAGE) {
            val volume = id.substringBefore(':')
            val path = id.substringAfter(':', "")
            val root = if (volume == "primary") {
                "Internal storage"
            } else {
                val sm = activity.getSystemService(StorageManager::class.java)
                sm?.storageVolumes?.firstOrNull { it.uuid == volume }?.getDescription(activity) ?: "SD card"
            }
            return if (path.isEmpty()) root else "$root/$path"
        }
        val pm = activity.packageManager
        val app = tree.authority?.let { pm.resolveContentProvider(it, 0)?.loadLabel(pm)?.toString() }
        val name = try {
            query(DocumentsContract.buildDocumentUriUsingTree(tree, id), arrayOf(Document.COLUMN_DISPLAY_NAME)) { c ->
                if (c.moveToFirst()) c.getString(0) else null
            }
        } catch (e: Exception) {
            null
        }
        return listOfNotNull(app, name).distinct().joinToString(": ").ifEmpty { tree.toString() }
    }

    // --- Files -------------------------------------------------------------

    private fun list(location: String, suffixes: List<String>): List<Map<String, Any>> {
        val out = ArrayList<Map<String, Any>>()
        walk(location) { rel, row ->
            val name = row.name.lowercase()
            if (suffixes.any { name.endsWith(it) }) {
                out.add(mapOf("location" to "$location/$rel", "size" to row.size, "modified" to row.modified))
            }
        }
        return out
    }

    /**
     * Calls [onFile] with the path in the tree and the row of each file of
     * the tree [location]. Hidden files, KOReader sidecar folders and
     * Android app data are left out. A tree that is gone has no files; a
     * tree that cannot be read throws.
     */
    private fun walk(location: String, onFile: (String, Row) -> Unit) {
        val tree = Uri.parse(treeOf(location) ?: throw FileNotFoundException(location))
        val stack = ArrayDeque<Pair<String, String>>()
        stack.add(DocumentsContract.getTreeDocumentId(tree) to "")
        var root = true
        while (stack.isNotEmpty()) {
            val (id, rel) = stack.removeLast()
            val rows = try {
                children(tree, id)
            } catch (e: FileNotFoundException) {
                if (root) return
                continue
            } catch (e: Exception) {
                if (root) throw e
                continue
            }
            root = false
            val folder = rel.substringAfterLast('/')
            for (row in rows) {
                if (row.name.startsWith(".")) continue
                val path = if (rel.isEmpty()) row.name else "$rel/${row.name}"
                if (row.dir) {
                    if (row.name.endsWith(".sdr") || (folder == "Android" && (row.name == "data" || row.name == "obb"))) continue
                    stack.add(row.id to path)
                } else {
                    documents["$location/$path"] = DocumentsContract.buildDocumentUriUsingTree(tree, row.id)
                    onFile(path, row)
                }
            }
        }
    }

    private fun children(tree: Uri, parent: String): List<Row> =
        query(DocumentsContract.buildChildDocumentsUriUsingTree(tree, parent), COLUMNS) { c ->
            val rows = ArrayList<Row>()
            while (c.moveToNext()) {
                val name = c.getString(1) ?: continue
                rows.add(Row(c.getString(0), name, c.getString(2) == Document.MIME_TYPE_DIR, c.longOr(3), c.longOr(4)))
            }
            rows
        }

    private fun stat(location: String): Map<String, Any>? = try {
        onDocument(location) { uri ->
            query(uri, COLUMNS) { c ->
                if (!c.moveToFirst() || c.getString(2) == Document.MIME_TYPE_DIR) {
                    null
                } else {
                    mapOf("size" to c.longOr(3), "modified" to c.longOr(4))
                }
            }
        }
    } catch (e: FileNotFoundException) {
        null
    }

    private fun copy(location: String, dest: File) {
        dest.parentFile?.mkdirs()
        val part = File(dest.path + ".part")
        try {
            onDocument(location) { uri ->
                (resolver.openInputStream(uri) ?: throw FileNotFoundException(location)).use { input ->
                    part.outputStream().use { input.copyTo(it, BUFFER) }
                }
            }
            if (!part.renameTo(dest)) throw IOException("Cannot write ${dest.path}")
        } finally {
            part.delete()
        }
    }

    private fun delete(location: String): Boolean {
        try {
            onDocument(location) { uri -> DocumentsContract.deleteDocument(resolver, uri) }
        } catch (e: FileNotFoundException) {
            // Gone already.
        }
        documents.remove(location)
        return true
    }

    /**
     * Writes [source] into the folder [folder] as [name]. A name that is
     * taken gets a number before [extension] (the book format, which can
     * have two parts). Returns the location of the new file.
     */
    private fun save(folder: String, name: String, extension: String?, source: File): String {
        val treeLocation = treeOf(folder) ?: throw FileNotFoundException(folder)
        val tree = Uri.parse(treeLocation)
        val parentId = if (folder == treeLocation) {
            DocumentsContract.getTreeDocumentId(tree)
        } else {
            DocumentsContract.getDocumentId(resolve(folder))
        }
        val taken = children(tree, parentId).map { it.name }.toSet()
        val unique = uniqueName(name, extension, taken)
        val ext = unique.substringAfterLast('.', "").lowercase()
        val mime = MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext) ?: "application/octet-stream"
        val parent = DocumentsContract.buildDocumentUriUsingTree(tree, parentId)
        val doc = DocumentsContract.createDocument(resolver, parent, mime, unique)
            ?: throw IOException("The folder did not take the file.")
        try {
            (resolver.openOutputStream(doc, "w") ?: throw IOException("The folder did not take the file.")).use { out ->
                source.inputStream().use { it.copyTo(out, BUFFER) }
            }
        } catch (e: Exception) {
            try {
                DocumentsContract.deleteDocument(resolver, doc)
            } catch (ignored: Exception) {
                // The error of the write is the one to report.
            }
            throw e
        }
        // The provider can change the name (for example add a number).
        val shown = query(doc, arrayOf(Document.COLUMN_DISPLAY_NAME)) { c -> if (c.moveToFirst()) c.getString(0) else null }
        val location = "$folder/${shown ?: unique}"
        documents[location] = doc
        return location
    }

    /**
     * Copies the files of the tree [location] that end with one of
     * [suffixes], and all files in subfolders named in [dirs], into [dest].
     * Files that did not change are not copied again; files that are gone
     * from the tree are deleted from [dest].
     */
    private fun mirror(location: String, dest: File, suffixes: List<String>, dirs: List<String>) {
        val want = HashSet<String>()
        walk(location) { rel, row ->
            val name = row.name.lowercase()
            val inDir = rel.split('/').dropLast(1).any { it in dirs }
            if (!inDir && suffixes.none { name.endsWith(it) }) return@walk
            want.add(rel)
            val target = File(dest, rel)
            if (target.isFile && target.length() == row.size && target.lastModified() == row.modified) return@walk
            copy("$location/$rel", target)
            target.setLastModified(row.modified)
        }
        dest.walkBottomUp().forEach { f ->
            if (f == dest) return@forEach
            if (f.isFile && f.relativeTo(dest).invariantSeparatorsPath !in want) f.delete()
            if (f.isDirectory && f.list()?.isEmpty() == true) f.delete()
        }
    }

    // --- Locations ---------------------------------------------------------

    /** Runs [block] on the document of [location]; a stale cached URI is resolved again once. */
    private fun <T> onDocument(location: String, block: (Uri) -> T): T {
        val cached = documents[location]
        if (cached != null) {
            try {
                return block(cached)
            } catch (e: FileNotFoundException) {
                documents.remove(location)
            } catch (e: IllegalArgumentException) {
                documents.remove(location)
            }
        }
        return block(resolve(location))
    }

    /** The document URI of [location], found by display names. */
    private fun resolve(location: String): Uri {
        documents[location]?.let { return it }
        val treeLocation = treeOf(location) ?: throw FileNotFoundException(location)
        val tree = Uri.parse(treeLocation)
        var id = DocumentsContract.getTreeDocumentId(tree)
        val rest = location.substring(treeLocation.length).trim('/')
        if (rest.isNotEmpty()) {
            for (name in rest.split('/')) {
                id = children(tree, id).firstOrNull { it.name == name }?.id ?: throw FileNotFoundException(location)
            }
        }
        return DocumentsContract.buildDocumentUriUsingTree(tree, id).also { documents[location] = it }
    }

    private fun <T> query(uri: Uri, columns: Array<String>, read: (Cursor) -> T): T {
        // A document provider answers null for a document that is not there.
        val c = resolver.query(uri, columns, null, null, null) ?: throw FileNotFoundException(uri.toString())
        return c.use(read)
    }

    private fun Cursor.longOr(i: Int): Long = if (isNull(i)) 0L else getLong(i)

    companion object {
        private const val REQUEST_PICK = 0x5f01
        private const val EXTERNAL_STORAGE = "com.android.externalstorage.documents"
        private const val BUFFER = 64 * 1024
        private val COLUMNS = arrayOf(
            Document.COLUMN_DOCUMENT_ID,
            Document.COLUMN_DISPLAY_NAME,
            Document.COLUMN_MIME_TYPE,
            Document.COLUMN_SIZE,
            Document.COLUMN_LAST_MODIFIED,
        )

        /** The tree URI part of [location] (content://authority/tree/id), or null. */
        fun treeOf(location: String): String? {
            if (!location.startsWith("content://")) return null
            val p = location.split('/')
            if (p.size < 5 || p[3] != "tree") return null
            return p.take(5).joinToString("/")
        }

        /** [name], or "stem (2).ext", "stem (3).ext" ... when [taken] has it. */
        fun uniqueName(name: String, extension: String?, taken: Set<String>): String {
            if (name !in taken) return name
            val ext = when {
                extension != null && name.lowercase().endsWith(extension) -> name.substring(name.length - extension.length)
                name.lastIndexOf('.') > 0 -> name.substring(name.lastIndexOf('.'))
                else -> ""
            }
            val stem = name.substring(0, name.length - ext.length)
            var i = 2
            while ("$stem ($i)$ext" in taken) i++
            return "$stem ($i)$ext"
        }
    }
}
