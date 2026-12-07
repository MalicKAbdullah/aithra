package dev.abdullah.aithra

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.net.Uri
import android.provider.DocumentsContract
import java.io.InputStream
import java.util.UUID

/** One file of a library folder, as the folder lists it. */
class LibraryEntry(
    val docId: String,
    val uri: String,
    val name: String,
    val mime: String?,
    val modified: Long,
    val size: Long,
)

/** Where a library folder's files come from; the seam that lets scanning be tested without a file provider. */
interface LibraryFiles {
    /** Calls [visitDirectory] with the files of each directory under [folder], the folder itself included. */
    fun walk(folder: String, visitDirectory: (List<LibraryEntry>) -> Unit)

    fun open(uri: String): InputStream
}

/** A folder the user picked, read through its persisted tree permission. */
class TreeFiles(private val context: Context) : LibraryFiles {
    override fun walk(folder: String, visitDirectory: (List<LibraryEntry>) -> Unit) {
        val tree = Uri.parse(folder)
        val pending = ArrayDeque(listOf(DocumentsContract.getTreeDocumentId(tree)))
        val columns = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE,
            DocumentsContract.Document.COLUMN_LAST_MODIFIED,
            DocumentsContract.Document.COLUMN_SIZE,
        )
        while (pending.isNotEmpty()) {
            val parent = pending.removeLast()
            val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, parent)
            val files = ArrayList<LibraryEntry>()
            val cursor = requireNotNull(context.contentResolver.query(children, columns, null, null, null)) {
                "The folder can no longer be read."
            }
            cursor.use { c ->
                while (c.moveToNext()) {
                    val id = c.getString(0)
                    val mime = c.getString(2)
                    if (mime == DocumentsContract.Document.MIME_TYPE_DIR) {
                        pending.addLast(id)
                    } else {
                        files += LibraryEntry(
                            docId = id,
                            uri = DocumentsContract.buildDocumentUriUsingTree(tree, id).toString(),
                            name = c.getString(1),
                            mime = mime,
                            modified = if (c.isNull(3)) 0 else c.getLong(3),
                            size = if (c.isNull(4)) -1 else c.getLong(4),
                        )
                    }
                }
            }
            visitDirectory(files)
        }
    }

    override fun open(uri: String): InputStream = requireNotNull(context.contentResolver.openInputStream(Uri.parse(uri))) {
        "The file can no longer be opened."
    }

    /** The folder's own name, for the Library list. */
    fun folderName(folder: String): String {
        val tree = Uri.parse(folder)
        val root = DocumentsContract.buildDocumentUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))
        context.contentResolver.query(root, arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) return it.getString(0)
        }
        return tree.lastPathSegment ?: folder
    }
}

/**
 * Folders of documents the user keeps outside the app, searched alongside
 * chat attachments. A library file is a `documents` row like an attached
 * one (conv_id NULL), so extraction, passages, vectors, the term index and
 * citations are the attachment pipeline's own; this store only tracks which
 * file each document came from and whether it is current. Names, locations
 * and failure reasons are sealed like everything else in ChatDb.
 *
 * A file moves pending -> indexed | failed | skipped. A scan finds files
 * that are new or changed (pending again, their old document kept until the
 * new one replaces it) and, once the whole folder has been listed, drops
 * files that are gone together with their documents.
 */
class LibraryStore(private val chat: ChatDb) {
    companion object {
        const val PENDING = "pending"
        const val INDEXED = "indexed"
        const val FAILED = "failed"

        /** Files the attachment pipeline does not read. */
        const val SKIPPED = "skipped"

        /** Bytes read from an unrecognised file to tell text from binary. */
        private const val SNIFF_BYTES = 8192

        /**
         * Bytes held at once per byte of a text file while it is read: the
         * file's bytes, the decoded text and the copies of it that make up
         * the passages, the latter two in UTF-16 (at most one char per byte).
         */
        private const val TEXT_PEAK_PER_BYTE = 1 + 2 * Char.SIZE_BYTES

        /** Heap not in use: what the runtime may still grow into. */
        private fun heapAvailable(): Long {
            val runtime = Runtime.getRuntime()
            return runtime.maxMemory() - (runtime.totalMemory() - runtime.freeMemory())
        }

        fun createTables(db: SQLiteDatabase) {
            db.execSQL(
                """CREATE TABLE library_folders(
                    id TEXT PRIMARY KEY, uri BLOB NOT NULL, name BLOB NOT NULL, added INTEGER NOT NULL,
                    scanned INTEGER, scan_gen INTEGER NOT NULL DEFAULT 0, error BLOB)""",
            )
            // `key` is the blind hash of the provider's document id, so a
            // scan finds each file's row without opening the sealed ones.
            db.execSQL(
                """CREATE TABLE library_files(
                    folder_id TEXT NOT NULL, key INTEGER NOT NULL, uri BLOB NOT NULL, name BLOB NOT NULL,
                    mime TEXT, modified INTEGER NOT NULL, size INTEGER NOT NULL, state TEXT NOT NULL,
                    error BLOB, doc_id TEXT, gen INTEGER NOT NULL, PRIMARY KEY(folder_id, key))""",
            )
            db.execSQL("CREATE INDEX library_files_state ON library_files(state)")
            db.execSQL("CREATE INDEX library_files_doc ON library_files(doc_id)")
        }

        /** Ids of the documents indexed from [folderId], for deleting with the folder. */
        private fun documentsOf(db: SQLiteDatabase, folderId: String, where: String = "", vararg args: String): List<String> =
            db.rawQuery(
                "SELECT doc_id FROM library_files WHERE folder_id = ? AND doc_id IS NOT NULL$where",
                arrayOf(folderId, *args),
            ).use { c -> buildList { while (c.moveToNext()) add(c.getString(0)) } }
    }

    private val readable get() = chat.readableDatabase
    private val writable get() = chat.writableDatabase

    /** What one scan changed. */
    data class Scan(val added: Int, val changed: Int, val removed: Int)

    /** A file waiting to be indexed. */
    class Pending(val folderId: String, val key: Long, val entry: LibraryEntry)

    /**
     * Adds [uri] as a library folder named [name]; a folder already in the
     * library is returned as it is.
     */
    fun addFolder(uri: String, name: String, now: Long): String {
        readable.rawQuery("SELECT id, uri FROM library_folders", null).use { c ->
            while (c.moveToNext()) if (chat.openText(c.getBlob(1)) == uri) return c.getString(0)
        }
        val id = UUID.randomUUID().toString()
        writable.insertOrThrow("library_folders", null, ContentValues().apply {
            put("id", id)
            put("uri", chat.sealText(uri))
            put("name", chat.sealText(name))
            put("added", now)
        })
        return id
    }

    /** Removes a folder, its files and their documents (passages, vectors, term index, citations). */
    fun removeFolder(id: String) = writable.transaction {
        DocumentStore.deleteIn(this, documentsOf(this, id))
        delete("library_files", "folder_id = ?", arrayOf(id))
        delete("library_folders", "id = ?", arrayOf(id))
        chat.documents.changed()
    }

    fun folderUri(id: String): String? =
        readable.rawQuery("SELECT uri FROM library_folders WHERE id = ?", arrayOf(id))
            .use { c -> if (c.moveToFirst()) chat.openText(c.getBlob(0)) else null }

    /**
     * Lists [folderId] and brings its file rows up to date: new files and
     * files whose last-modified time or size changed become pending; with
     * [retryFailed], failed files do too. Files not seen are removed only
     * after the whole listing succeeded, so a folder that cannot be read
     * loses nothing.
     */
    fun scan(folderId: String, files: LibraryFiles, now: Long, retryFailed: Boolean): Scan {
        val uri = requireNotNull(folderUri(folderId)) { "No such library folder" }
        val gen = readable.rawQuery("SELECT scan_gen FROM library_folders WHERE id = ?", arrayOf(folderId))
            .use { c -> c.moveToFirst(); c.getLong(0) } + 1
        writable.execSQL("UPDATE library_folders SET scan_gen = ? WHERE id = ?", arrayOf<Any>(gen, folderId))
        var added = 0
        var changed = 0
        try {
            files.walk(uri) { directory ->
                writable.transaction {
                    for (e in directory) {
                        val key = chat.termHash(e.docId)
                        val known = rawQuery(
                            "SELECT modified, size, state FROM library_files WHERE folder_id = ? AND key = ?",
                            arrayOf(folderId, key.toString()),
                        ).use { c -> if (c.moveToFirst()) Triple(c.getLong(0), c.getLong(1), c.getString(2)) else null }
                        when {
                            known == null -> {
                                insertOrThrow("library_files", null, ContentValues().apply {
                                    put("folder_id", folderId)
                                    put("key", key)
                                    put("uri", chat.sealText(e.uri))
                                    put("name", chat.sealText(e.name))
                                    put("mime", e.mime)
                                    put("modified", e.modified)
                                    put("size", e.size)
                                    put("state", PENDING)
                                    put("gen", gen)
                                })
                                added++
                            }
                            known.first != e.modified || known.second != e.size -> {
                                update("library_files", ContentValues().apply {
                                    put("uri", chat.sealText(e.uri))
                                    put("name", chat.sealText(e.name))
                                    put("mime", e.mime)
                                    put("modified", e.modified)
                                    put("size", e.size)
                                    put("state", PENDING)
                                    putNull("error")
                                    put("gen", gen)
                                }, "folder_id = ? AND key = ?", arrayOf(folderId, key.toString()))
                                changed++
                            }
                            else -> update("library_files", ContentValues().apply {
                                put("gen", gen)
                                if (retryFailed && known.third == FAILED) {
                                    put("state", PENDING)
                                    putNull("error")
                                }
                            }, "folder_id = ? AND key = ?", arrayOf(folderId, key.toString()))
                        }
                    }
                }
            }
        } catch (e: Exception) {
            writable.update("library_folders", ContentValues().apply {
                put("error", chat.sealText(e.message ?: e.javaClass.simpleName))
            }, "id = ?", arrayOf(folderId))
            throw e
        }
        var removed = 0
        writable.transaction {
            val gone = documentsOf(this, folderId, " AND gen < ?", gen.toString())
            removed = rawQuery(
                "SELECT COUNT(*) FROM library_files WHERE folder_id = ? AND gen < ?", arrayOf(folderId, gen.toString()),
            ).use { c -> c.moveToFirst(); c.getInt(0) }
            DocumentStore.deleteIn(this, gone)
            delete("library_files", "folder_id = ? AND gen < ?", arrayOf(folderId, gen.toString()))
            update("library_folders", ContentValues().apply {
                put("scanned", now)
                putNull("error")
            }, "id = ?", arrayOf(folderId))
            chat.documents.changed()
        }
        return Scan(added, changed, removed)
    }

    /** The next file waiting to be indexed, in the order it was found; null when none is. */
    fun nextPending(): Pending? =
        readable.rawQuery(
            "SELECT folder_id, key, uri, name, mime, modified, size FROM library_files WHERE state = ? ORDER BY rowid LIMIT 1",
            arrayOf(PENDING),
        ).use { c ->
            if (!c.moveToFirst()) return null
            Pending(
                c.getString(0), c.getLong(1),
                LibraryEntry("", chat.openText(c.getBlob(2)), chat.openText(c.getBlob(3)), c.getString(4), c.getLong(5), c.getLong(6)),
            )
        }

    private class Superseded : RuntimeException()

    /**
     * Reads [file] through the attachment pipeline and stores it as a
     * library document, replacing the one from an earlier version of the
     * file. Returns the new document (see DocumentStore.document), or null
     * when the file was changed or removed by a scan meanwhile (it is
     * pending again, or gone). A file that cannot be read is marked failed
     * with the reason; one that is not a PDF, Word or text file is skipped.
     */
    fun index(context: Context, files: LibraryFiles, file: Pending, now: Long): Map<String, Any?>? {
        val e = file.entry
        // Whatever goes wrong with this one file, including running out of
        // memory on it, is the file's failure: it must leave the pending
        // state or the indexer would meet it again forever.
        val doc = try {
            extract(context, files, e)
        } catch (ex: Throwable) {
            mark(file, FAILED, reason(ex))
            return null
        } ?: run {
            mark(file, SKIPPED, "Not a PDF, Word or text file.")
            return null
        }
        return try {
            chat.documents.put(doc, now) { db, id ->
                val old = db.rawQuery(
                    "SELECT doc_id FROM library_files WHERE folder_id = ? AND key = ?", arrayOf(file.folderId, file.key.toString()),
                ).use { c -> if (c.moveToFirst()) c.getString(0) else null }
                val updated = db.update("library_files", ContentValues().apply {
                    put("state", INDEXED)
                    put("doc_id", id)
                    putNull("error")
                }, "folder_id = ? AND key = ? AND modified = ? AND size = ?",
                    arrayOf(file.folderId, file.key.toString(), e.modified.toString(), e.size.toString()))
                if (updated == 0) throw Superseded()
                if (old != null) DocumentStore.deleteIn(db, listOf(old))
            }
        } catch (_: Superseded) {
            null
        } catch (ex: Throwable) {
            mark(file, FAILED, reason(ex))
            null
        }
    }

    private fun reason(ex: Throwable) =
        if (ex is OutOfMemoryError) "Not enough memory to read this file." else ex.message ?: ex.javaClass.simpleName

    private fun mark(file: Pending, state: String, reason: String) {
        writable.update("library_files", ContentValues().apply {
            put("state", state)
            put("error", chat.sealText(reason))
        }, "folder_id = ? AND key = ? AND modified = ? AND size = ?",
            arrayOf(file.folderId, file.key.toString(), file.entry.modified.toString(), file.entry.size.toString()))
    }

    /**
     * The file as the attachment pipeline reads it, or null when it is not
     * a type it reads. A file that is neither PDF nor Word is read only if
     * its start is text, and only if the phone has the memory to hold it.
     */
    private fun extract(context: Context, files: LibraryFiles, e: LibraryEntry): ExtractedDocument? {
        val ext = e.name.substringAfterLast('.', "").lowercase()
        val structured = e.mime == Documents.PDF || ext == "pdf" || e.mime == Documents.DOCX || ext == "docx"
        if (!structured) {
            val head = files.open(e.uri).use { input ->
                val buffer = ByteArray(SNIFF_BYTES)
                var n = 0
                while (n < buffer.size) {
                    val r = input.read(buffer, n, buffer.size - n)
                    if (r < 0) break
                    n += r
                }
                buffer.copyOf(n)
            }
            if (TextDecoding.decode(head) == null) return null
            require(e.size * TEXT_PEAK_PER_BYTE <= heapAvailable()) {
                "Too large to read on this phone (${e.size / (1 shl 20)} MB)."
            }
        }
        return Documents.extract(context, e.name, e.mime, { _, _ -> }) { files.open(e.uri) }
    }

    /** Library folders with their file counts by state. */
    fun folders(): List<Map<String, Any?>> =
        readable.rawQuery(
            "SELECT id, name, added, scanned, error, " +
                "(SELECT COUNT(*) FROM library_files f WHERE f.folder_id = library_folders.id), " +
                "(SELECT COUNT(*) FROM library_files f WHERE f.folder_id = library_folders.id AND f.state = '$INDEXED'), " +
                "(SELECT COUNT(*) FROM library_files f WHERE f.folder_id = library_folders.id AND f.state = '$PENDING'), " +
                "(SELECT COUNT(*) FROM library_files f WHERE f.folder_id = library_folders.id AND f.state = '$FAILED'), " +
                "(SELECT COUNT(*) FROM library_files f WHERE f.folder_id = library_folders.id AND f.state = '$SKIPPED'), " +
                "(SELECT COUNT(DISTINCT f.doc_id) FROM library_files f JOIN doc_chunks k ON k.doc_id = f.doc_id " +
                "WHERE f.folder_id = library_folders.id AND k.vec IS NULL) " +
                "FROM library_folders ORDER BY added",
            null,
        ).use { c ->
            buildList {
                while (c.moveToNext()) add(mapOf(
                    "id" to c.getString(0),
                    "name" to chat.openText(c.getBlob(1)),
                    "added" to c.getLong(2),
                    "scanned" to if (c.isNull(3)) null else c.getLong(3),
                    "error" to if (c.isNull(4)) null else chat.openText(c.getBlob(4)),
                    "files" to c.getInt(5),
                    "indexed" to c.getInt(6),
                    "pending" to c.getInt(7),
                    "failed" to c.getInt(8),
                    "skipped" to c.getInt(9),
                    "unembedded" to c.getInt(10),
                ))
            }
        }

    /** One page of [folderId]'s files in the order they were found, those in [state] when given. */
    fun filesPage(folderId: String, state: String?, offset: Int, limit: Int): List<Map<String, Any?>> =
        readable.rawQuery(
            "SELECT name, state, error, size, modified FROM library_files WHERE folder_id = ?" +
                (if (state == null) "" else " AND state = ?") + " ORDER BY rowid LIMIT ? OFFSET ?",
            listOfNotNull(folderId, state, limit.toString(), offset.toString()).toTypedArray(),
        ).use { c ->
            buildList {
                while (c.moveToNext()) add(mapOf(
                    "name" to chat.openText(c.getBlob(0)),
                    "state" to c.getString(1),
                    "error" to if (c.isNull(2)) null else chat.openText(c.getBlob(2)),
                    "size" to c.getLong(3),
                    "modified" to c.getLong(4),
                ))
            }
        }

    /**
     * The next library document after [cursor] (a library_files rowid) that
     * still has scanned pages to read or, with [withPassages], passages to
     * embed: `cursor` and the document (see DocumentStore.document). Null at
     * the end. A cursor lets the caller move past documents it cannot
     * finish (no vision model, no embedding model) instead of meeting them
     * again.
     */
    fun nextUnprepared(cursor: Long, withPassages: Boolean): Map<String, Any?>? =
        readable.rawQuery(
            "SELECT rowid, doc_id FROM library_files WHERE rowid > ? AND doc_id IS NOT NULL AND (" +
                "EXISTS (SELECT 1 FROM doc_pages p WHERE p.doc_id = library_files.doc_id AND p.text IS NULL AND p.image IS NOT NULL)" +
                (if (withPassages) " OR EXISTS (SELECT 1 FROM doc_chunks k WHERE k.doc_id = library_files.doc_id AND k.vec IS NULL)" else "") +
                ") ORDER BY rowid LIMIT 1",
            arrayOf(cursor.toString()),
        ).use { c ->
            if (!c.moveToFirst()) return null
            val doc = chat.documents.document(c.getString(1)) ?: return null
            mapOf("cursor" to c.getLong(0), "document" to doc)
        }

    /** The stored location and type of library document [docId], to open it; null for any other. */
    fun locate(docId: String): Pair<String, String?>? =
        readable.rawQuery("SELECT uri, mime FROM library_files WHERE doc_id = ?", arrayOf(docId))
            .use { c -> if (c.moveToFirst()) chat.openText(c.getBlob(0)) to c.getString(1) else null }
}
