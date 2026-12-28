package dev.abdullah.aithra

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper
import dev.abdullah.aithra.engine.Embedder
import dev.abdullah.aithra.engine.TextEmbedder
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * Encrypted chat store on Android's built-in SQLite.
 *
 * Every text column (titles, messages, summaries, drafts) and every image is
 * AES-256-GCM encrypted with the app's data key, in core_crypto's
 * `EncryptedPayload` layout (salt 32 | nonce 12 | ciphertext+tag), so Dart can
 * decrypt the same bytes. The key lives in core_storage (Android Keystore
 * backed) and is handed over by Dart on [open]; it is never written here.
 *
 * The chat-list search box matches word prefixes of titles and of message
 * text through blind indexes: each prefix is stored only as a keyed HMAC
 * (see [MessageTerms] for messages). Cross-chat recall is semantic: each
 * message's EmbeddingGemma vector is stored encrypted and compared by cosine
 * similarity at query time (see [indexVectors] and [recall]); without the
 * embedding model, recall is off. A private conversation is never embedded,
 * so it neither feeds recall nor is recalled into.
 *
 * A regenerated reply keeps its earlier versions in `message_versions`,
 * numbered by `ord` in the order they were written; the `messages` row holds
 * the version on show (its `version` is that version's ord).
 *
 * Editing a user message branches the chat: the message and everything
 * after it move to an archived branch (`branches`, with the moved rows
 * marked `arch = <branch id>`), and the edited message starts the live one
 * (`arch = 0`). Every read of the conversation sees only `arch = 0`; the
 * user message's `version` is its ord among its branches, like a reply's.
 */
class ChatDb(context: Context) : SQLiteOpenHelper(context, "aithra.db", null, 8) {
    private companion object {
        /** SQLite's limit on bound variables in one statement on older Android versions. */
        const val SQLITE_VARIABLES = 500

        /** Enough for two lines of preview after Markdown is stripped. */
        const val PREVIEW_CHARS = 240

        /** Characters of context kept on each side of a text match. */
        const val SNIPPET_BEFORE = 40
        const val SNIPPET_AFTER = 110
    }

    val documents = DocumentStore(this)
    val library = LibraryStore(this)

    private var key: SecretKeySpec? = null
    private var termKey: SecretKeySpec? = null
    private val random = SecureRandom()

    override fun onCreate(db: SQLiteDatabase) {
        db.execSQL(
            """CREATE TABLE conversations(
                id TEXT PRIMARY KEY, title BLOB NOT NULL, created INTEGER NOT NULL,
                updated INTEGER NOT NULL, pinned INTEGER NOT NULL DEFAULT 0,
                summary BLOB, summarized_upto INTEGER NOT NULL DEFAULT 0,
                draft BLOB, scroll REAL NOT NULL DEFAULT 0, message_count INTEGER NOT NULL DEFAULT 0)""",
        )
        db.execSQL(
            """CREATE TABLE messages(
                id INTEGER PRIMARY KEY AUTOINCREMENT, conv_id TEXT NOT NULL, seq INTEGER NOT NULL,
                role TEXT NOT NULL, content BLOB NOT NULL, images TEXT NOT NULL DEFAULT '',
                created INTEGER NOT NULL, stats TEXT, length INTEGER NOT NULL DEFAULT 0,
                tokens INTEGER, tokens_model TEXT)""",
        )
        db.execSQL("CREATE UNIQUE INDEX messages_conv_seq ON messages(conv_id, seq)")
        db.execSQL("CREATE TABLE media(id TEXT PRIMARY KEY, data BLOB NOT NULL, thumb BLOB NOT NULL)")
        createSearchTables(db)
        addFindPrivateAndVersions(db)
        DocumentStore.createTables(db)
        addDirectBranchesAndPassageTerms(db)
        createActions(db)
        addLibrary(db)
    }

    /**
     * Version 8: the tool calls a reply made, with their cards' state
     * (sealed JSON), by message and position. A reply's archived versions
     * keep their own calls in `version_actions`, keyed like the version in
     * `message_versions` (conversation, seq, ord, arch), so showing a version
     * shows its cards; the triggers keep that key in step with the version.
     */
    private fun createActions(db: SQLiteDatabase) {
        db.execSQL("CREATE TABLE actions(msg_id INTEGER NOT NULL, ord INTEGER NOT NULL, data BLOB NOT NULL, PRIMARY KEY(msg_id, ord))")
        db.execSQL(
            """CREATE TABLE version_actions(
                conv_id TEXT NOT NULL, seq INTEGER NOT NULL, ord INTEGER NOT NULL, arch INTEGER NOT NULL,
                idx INTEGER NOT NULL, data BLOB NOT NULL, PRIMARY KEY(conv_id, seq, ord, arch, idx))""",
        )
        db.execSQL(
            """CREATE TRIGGER version_actions_deleted AFTER DELETE ON message_versions BEGIN
                DELETE FROM version_actions WHERE conv_id = OLD.conv_id AND seq = OLD.seq AND ord = OLD.ord AND arch = OLD.arch;
            END""",
        )
        db.execSQL(
            """CREATE TRIGGER version_actions_moved AFTER UPDATE OF arch ON message_versions BEGIN
                UPDATE version_actions SET arch = NEW.arch
                WHERE conv_id = OLD.conv_id AND seq = OLD.seq AND ord = OLD.ord AND arch = OLD.arch;
            END""",
        )
    }

    /** Replaces the tool calls stored for [msgId] with [calls] (JSON). */
    fun putActions(msgId: Long, calls: List<String>) {
        writableDatabase.transaction {
            delete("actions", "msg_id = ?", arrayOf(msgId.toString()))
            calls.forEachIndexed { ord, json ->
                insertOrThrow("actions", null, ContentValues().apply {
                    put("msg_id", msgId)
                    put("ord", ord)
                    put("data", sealText(json))
                })
            }
        }
    }

    fun updateAction(msgId: Long, ord: Int, json: String) {
        writableDatabase.update("actions", ContentValues().apply { put("data", sealText(json)) }, "msg_id = ? AND ord = ?", arrayOf(msgId.toString(), ord.toString()))
    }

    /** Every tool call of [convId]'s live messages: `msgId`, `ord`, `data`. */
    fun actions(convId: String): List<Map<String, Any?>> = readableDatabase.rawQuery(
        "SELECT a.msg_id, a.ord, a.data FROM actions a JOIN messages m ON m.id = a.msg_id " +
            "WHERE m.conv_id = ? AND m.arch = 0 ORDER BY a.msg_id, a.ord",
        arrayOf(convId),
    ).use { c ->
        buildList { while (c.moveToNext()) add(mapOf("msgId" to c.getLong(0), "ord" to c.getInt(1), "data" to openText(c.getBlob(2)))) }
    }

    /** Every tool call of every conversation's live messages, newest message first: `data`, `created` (the message's, in ms), `convId`. */
    fun recentActions(): List<Map<String, Any?>> = readableDatabase.rawQuery(
        "SELECT a.data, m.created, m.conv_id FROM actions a JOIN messages m ON m.id = a.msg_id " +
            "WHERE m.arch = 0 ORDER BY m.created DESC, a.msg_id DESC, a.ord",
        null,
    ).use { c ->
        buildList { while (c.moveToNext()) add(mapOf("data" to openText(c.getBlob(0)), "created" to c.getLong(1), "convId" to c.getString(2))) }
    }

    /**
     * Version 8: library folders, and per chat whether its replies also
     * search the library (off for existing chats).
     */
    private fun addLibrary(db: SQLiteDatabase) {
        db.execSQL("ALTER TABLE conversations ADD COLUMN search_library INTEGER NOT NULL DEFAULT 0")
        LibraryStore.createTables(db)
    }

    /**
     * Version 4: the blind message-text index, private conversations and
     * regenerated reply versions. Existing messages are indexed here, which
     * needs the data key; [open] sets it before the database is opened.
     */
    private fun addFindPrivateAndVersions(db: SQLiteDatabase) {
        db.execSQL("ALTER TABLE conversations ADD COLUMN private INTEGER NOT NULL DEFAULT 0")
        db.execSQL("ALTER TABLE messages ADD COLUMN version INTEGER NOT NULL DEFAULT 0")
        db.execSQL("CREATE TABLE message_terms(hash INTEGER NOT NULL, msg_id INTEGER NOT NULL, conv_id TEXT NOT NULL)")
        db.execSQL("CREATE INDEX message_terms_hash ON message_terms(hash, conv_id)")
        db.execSQL("CREATE INDEX message_terms_msg ON message_terms(msg_id)")
        db.execSQL(
            """CREATE TABLE message_versions(
                conv_id TEXT NOT NULL, seq INTEGER NOT NULL, ord INTEGER NOT NULL,
                content BLOB NOT NULL, stats TEXT, created INTEGER NOT NULL)""",
        )
        db.execSQL("CREATE UNIQUE INDEX message_versions_key ON message_versions(conv_id, seq, ord)")
        db.rawQuery("SELECT id, conv_id, content FROM messages", null).use { c ->
            while (c.moveToNext()) indexMessage(db, c.getLong(0), c.getString(1), openText(c.getBlob(2)))
        }
    }

    /**
     * Version 6: Direct mode per chat, archived branches of edited messages,
     * and the blind term index over document passages (exact-term search).
     * Existing chats stay as they were: every message is on the live branch
     * and Direct mode is off.
     */
    private fun addDirectBranchesAndPassageTerms(db: SQLiteDatabase) {
        db.execSQL("ALTER TABLE conversations ADD COLUMN direct INTEGER NOT NULL DEFAULT 0")
        db.execSQL("ALTER TABLE messages ADD COLUMN arch INTEGER NOT NULL DEFAULT 0")
        db.execSQL("ALTER TABLE message_versions ADD COLUMN arch INTEGER NOT NULL DEFAULT 0")
        db.execSQL("DROP INDEX messages_conv_seq")
        db.execSQL("CREATE UNIQUE INDEX messages_conv_seq ON messages(conv_id, seq, arch)")
        db.execSQL("DROP INDEX message_versions_key")
        db.execSQL("CREATE UNIQUE INDEX message_versions_key ON message_versions(conv_id, seq, ord, arch)")
        db.execSQL(
            """CREATE TABLE branches(
                id INTEGER PRIMARY KEY AUTOINCREMENT, conv_id TEXT NOT NULL, seq INTEGER NOT NULL,
                ord INTEGER NOT NULL, docs TEXT NOT NULL DEFAULT '', owner INTEGER NOT NULL DEFAULT 0)""",
        )
        db.execSQL("CREATE INDEX branches_conv_seq ON branches(conv_id, seq)")
        documents.createPassageTerms(db)
        createRecallNull(db)
    }

    private fun createSearchTables(db: SQLiteDatabase) {
        db.execSQL("CREATE TABLE title_terms(hash INTEGER NOT NULL, conv_id TEXT NOT NULL)")
        db.execSQL("CREATE INDEX title_terms_hash ON title_terms(hash)")
        db.execSQL("CREATE INDEX title_terms_conv ON title_terms(conv_id)")
        // An empty vec marks a message with no text to embed (images only).
        db.execSQL("CREATE TABLE vectors(msg_id INTEGER PRIMARY KEY, conv_id TEXT NOT NULL, vec BLOB NOT NULL)")
        db.execSQL("CREATE INDEX vectors_conv ON vectors(conv_id)")
    }

    override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) {
        if (oldVersion < 3) {
            // The token count of each message under the model that counted
            // it, so prompts are planned on exact counts without recounting.
            db.execSQL("ALTER TABLE messages ADD COLUMN tokens INTEGER")
            db.execSQL("ALTER TABLE messages ADD COLUMN tokens_model TEXT")
        }
        if (oldVersion < 2) {
            // Version 1 kept a keyword index of message words; recall is now
            // semantic and the title index has its own table.
            db.execSQL("DROP TABLE IF EXISTS terms")
            createSearchTables(db)
            db.rawQuery("SELECT id, title FROM conversations", null).use { c ->
                while (c.moveToNext()) indexTitle(db, c.getString(0), openText(c.getBlob(1)))
            }
        }
        if (oldVersion < 4) addFindPrivateAndVersions(db)
        if (oldVersion < 5) DocumentStore.createTables(db)
        if (oldVersion < 6) addDirectBranchesAndPassageTerms(db)
        if (oldVersion == 6) {
            addBranchOwners(db)
            createRecallNull(db)
        }
        if (oldVersion < 8) {
            createActions(db)
            addLibrary(db)
        }
    }

    /** What unrelated messages score for each embedding model (see [Relatedness]). */
    private fun createRecallNull(db: SQLiteDatabase) {
        db.execSQL("CREATE TABLE IF NOT EXISTS recall_null(model TEXT PRIMARY KEY, center REAL NOT NULL, scale REAL NOT NULL, doc_center REAL NOT NULL, doc_scale REAL NOT NULL, n INTEGER NOT NULL)")
    }

    /**
     * Version 7: each branch records which history it hangs off (`owner`: 0
     * for the live chat, else the archived branch holding the messages
     * before it). A branch made earlier, at a later position, than another
     * that was archived after it (with an earlier position) hangs off that
     * one: its prefix moved into it. Rows from version 6 are given that
     * owner.
     */
    private fun addBranchOwners(db: SQLiteDatabase) {
        db.execSQL("ALTER TABLE branches ADD COLUMN owner INTEGER NOT NULL DEFAULT 0")
        db.execSQL(
            "UPDATE branches SET owner = COALESCE((SELECT y.id FROM branches y WHERE y.conv_id = branches.conv_id " +
                "AND y.id > branches.id AND y.seq < branches.seq ORDER BY y.id LIMIT 1), 0)",
        )
    }

    override fun onConfigure(db: SQLiteDatabase) {
        db.enableWriteAheadLogging()
    }

    fun open(dataKey: ByteArray) {
        key = SecretKeySpec(dataKey, "AES")
        val mac = Mac.getInstance("HmacSHA256").apply { init(SecretKeySpec(dataKey, "HmacSHA256")) }
        termKey = SecretKeySpec(mac.doFinal("aithra-terms".toByteArray()), "HmacSHA256")
        documents.sweepAbandoned(System.currentTimeMillis())
    }

    // -- Crypto ---------------------------------------------------------------

    private fun seal(plain: ByteArray): ByteArray {
        val salt = ByteArray(32).also(random::nextBytes)
        val nonce = ByteArray(12).also(random::nextBytes)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key!!, GCMParameterSpec(128, nonce))
        return salt + nonce + cipher.doFinal(plain)
    }

    private fun unseal(sealed: ByteArray): ByteArray {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key!!, GCMParameterSpec(128, sealed, 32, 12))
        return cipher.doFinal(sealed, 44, sealed.size - 44)
    }

    internal fun sealText(text: String) = seal(text.toByteArray(Charsets.UTF_8))
    internal fun openText(bytes: ByteArray) = String(unseal(bytes), Charsets.UTF_8)

    // -- Blind keyword index ----------------------------------------------------

    // One Mac per thread: indexing a long message hashes dozens of terms,
    // and the db and embed threads both reach this.
    private val termMac = ThreadLocal.withInitial { Mac.getInstance("HmacSHA256").apply { init(termKey!!) } }

    internal fun termHash(term: String): Long =
        ByteBuffer.wrap(termMac.get()!!.doFinal(term.toByteArray(Charsets.UTF_8)), 0, 8).long

    /** Replaces message [msgId]'s entries in the text index. */
    private fun indexMessage(db: SQLiteDatabase, msgId: Long, convId: String, text: String) {
        db.delete("message_terms", "msg_id = ?", arrayOf(msgId.toString()))
        val stmt = db.compileStatement("INSERT INTO message_terms(hash, msg_id, conv_id) VALUES(?,?,?)")
        for (term in MessageTerms.indexTerms(text)) {
            stmt.bindLong(1, termHash(term))
            stmt.bindLong(2, msgId)
            stmt.bindString(3, convId)
            stmt.executeInsert()
        }
    }

    private fun indexTitle(db: SQLiteDatabase, convId: String, title: String) {
        db.delete("title_terms", "conv_id = ?", arrayOf(convId))
        val stmt = db.compileStatement("INSERT INTO title_terms(hash, conv_id) VALUES(?,?)")
        for (prefix in TitleTerms.words(title).flatMap(TitleTerms::prefixes).toSet()) {
            stmt.bindLong(1, termHash(prefix))
            stmt.bindString(2, convId)
            stmt.executeInsert()
        }
    }

    // -- Conversations ----------------------------------------------------------

    private fun conversationRow(c: android.database.Cursor): Map<String, Any?> = mapOf(
        "id" to c.getString(0),
        "title" to openText(c.getBlob(1)),
        "created" to c.getLong(2),
        "updated" to c.getLong(3),
        "pinned" to (c.getInt(4) == 1),
        "summary" to if (c.isNull(5)) null else openText(c.getBlob(5)),
        "summarizedUpto" to c.getInt(6),
        "draft" to if (c.isNull(7)) null else openText(c.getBlob(7)),
        "scroll" to c.getDouble(8),
        "messageCount" to c.getInt(9),
        "preview" to if (c.isNull(10)) null else openText(c.getBlob(10)).take(PREVIEW_CHARS),
        "previewRole" to c.getString(11),
        "private" to (c.getInt(12) == 1),
        "direct" to (c.getInt(13) == 1),
        "searchLibrary" to (c.getInt(14) == 1),
    )

    // The latest message rides along for the list preview; the
    // (conv_id, seq) index makes each lookup a single index seek.
    private val conversationColumns =
        "id, title, created, updated, pinned, summary, summarized_upto, draft, scroll, message_count, " +
            "(SELECT content FROM messages m WHERE m.conv_id = conversations.id AND m.arch = 0 ORDER BY m.seq DESC LIMIT 1), " +
            "(SELECT role FROM messages m WHERE m.conv_id = conversations.id AND m.arch = 0 ORDER BY m.seq DESC LIMIT 1), " +
            "private, direct, search_library"

    /** Pinned first, then most recently updated. */
    fun listConversations(offset: Int, limit: Int): List<Map<String, Any?>> =
        readableDatabase.rawQuery(
            "SELECT $conversationColumns FROM conversations ORDER BY pinned DESC, updated DESC LIMIT ? OFFSET ?",
            arrayOf(limit.toString(), offset.toString()),
        ).use { c -> buildList { while (c.moveToNext()) add(conversationRow(c)) } }

    fun getConversation(id: String): Map<String, Any?>? =
        readableDatabase.rawQuery("SELECT $conversationColumns FROM conversations WHERE id = ?", arrayOf(id))
            .use { c -> if (c.moveToFirst()) conversationRow(c) else null }

    fun createConversation(id: String, title: String, now: Long, private: Boolean, direct: Boolean, searchLibrary: Boolean = false) {
        writableDatabase.transaction {
            insertOrThrow("conversations", null, ContentValues().apply {
                put("id", id)
                put("title", sealText(title))
                put("created", now)
                put("updated", now)
                put("private", if (private) 1 else 0)
                put("direct", if (direct) 1 else 0)
                put("search_library", if (searchLibrary) 1 else 0)
            })
            indexTitle(this, id, title)
        }
    }

    fun updateConversation(id: String, fields: Map<String, Any?>) {
        writableDatabase.transaction {
            val values = ContentValues()
            fields["title"]?.let {
                values.put("title", sealText(it as String))
                indexTitle(this, id, it)
            }
            fields["pinned"]?.let { values.put("pinned", if (it as Boolean) 1 else 0) }
            fields["updated"]?.let { values.put("updated", (it as Number).toLong()) }
            if (fields.containsKey("summary")) {
                val s = fields["summary"] as String?
                if (s == null) values.putNull("summary") else values.put("summary", sealText(s))
            }
            fields["summarizedUpto"]?.let { values.put("summarized_upto", it as Int) }
            if (fields.containsKey("draft")) {
                val d = fields["draft"] as String?
                if (d.isNullOrEmpty()) values.putNull("draft") else values.put("draft", sealText(d))
            }
            fields["scroll"]?.let { values.put("scroll", (it as Number).toDouble()) }
            fields["direct"]?.let { values.put("direct", if (it as Boolean) 1 else 0) }
            fields["searchLibrary"]?.let { values.put("search_library", if (it as Boolean) 1 else 0) }
            fields["private"]?.let {
                values.put("private", if (it as Boolean) 1 else 0)
                // Recall reads only stored vectors, so a chat made private
                // stops being recalled the moment they are gone.
                if (it) delete("vectors", "conv_id = ?", arrayOf(id))
            }
            if (values.size() > 0) update("conversations", values, "id = ?", arrayOf(id))
        }
        if (fields["private"] == true) dropVectorCache()
    }

    fun deleteConversation(id: String) {
        writableDatabase.transaction {
            val imageIds = rawQuery("SELECT images FROM messages WHERE conv_id = ?", arrayOf(id)).use { c ->
                buildList { while (c.moveToNext()) addAll(c.getString(0).split(',').filter { it.isNotEmpty() }) }
            }
            imageIds.forEach { delete("media", "id = ?", arrayOf(it)) }
            DocumentStore.deleteIn(this, DocumentStore.idsOfConversation(this, id))
            delete("title_terms", "conv_id = ?", arrayOf(id))
            delete("vectors", "conv_id = ?", arrayOf(id))
            execSQL("DELETE FROM message_terms WHERE msg_id IN (SELECT id FROM messages WHERE conv_id = ?)", arrayOf(id))
            execSQL("DELETE FROM actions WHERE msg_id IN (SELECT id FROM messages WHERE conv_id = ?)", arrayOf(id))
            delete("message_versions", "conv_id = ?", arrayOf(id))
            delete("branches", "conv_id = ?", arrayOf(id))
            delete("messages", "conv_id = ?", arrayOf(id))
            delete("conversations", "id = ?", arrayOf(id))
        }
        dropVectorCache()
    }

    // -- Messages ---------------------------------------------------------------

    private fun messageRow(c: android.database.Cursor): Map<String, Any?> = mapOf(
        "id" to c.getLong(0),
        "seq" to c.getInt(1),
        "role" to c.getString(2),
        "content" to openText(c.getBlob(3)),
        "images" to c.getString(4).split(',').filter { it.isNotEmpty() },
        "created" to c.getLong(5),
        "stats" to c.getString(6),
        "tokens" to if (c.isNull(7)) null else c.getInt(7),
        "tokensModel" to c.getString(8),
        "version" to c.getInt(9),
        "versionCount" to c.getInt(10) + 1,
    )

    private val messageColumns =
        "id, seq, role, content, images, created, stats, tokens, tokens_model, version, " +
            "(CASE WHEN role = 'user' " +
            "THEN (SELECT COUNT(*) FROM branches b WHERE b.conv_id = messages.conv_id AND b.seq = messages.seq AND b.owner = 0) " +
            "ELSE (SELECT COUNT(*) FROM message_versions v WHERE v.conv_id = messages.conv_id AND v.seq = messages.seq AND v.arch = 0) END)"

    /** The newest [limit] messages with seq < [beforeSeq], newest first. */
    fun messages(convId: String, beforeSeq: Int, limit: Int): List<Map<String, Any?>> =
        readableDatabase.rawQuery(
            "SELECT $messageColumns FROM messages WHERE conv_id = ? AND arch = 0 AND seq < ? ORDER BY seq DESC LIMIT ?",
            arrayOf(convId, beforeSeq.toString(), limit.toString()),
        ).use { c -> buildList { while (c.moveToNext()) add(messageRow(c)) } }

    /** Messages with seq in [fromSeq, toSeq), oldest first. */
    fun messageRange(convId: String, fromSeq: Int, toSeq: Int): List<Map<String, Any?>> =
        readableDatabase.rawQuery(
            "SELECT $messageColumns FROM messages WHERE conv_id = ? AND arch = 0 AND seq >= ? AND seq < ? ORDER BY seq ASC",
            arrayOf(convId, fromSeq.toString(), toSeq.toString()),
        ).use { c -> buildList { while (c.moveToNext()) add(messageRow(c)) } }

    /** Appends a message at the end of the conversation; returns its id, seq, version and versionCount. */

    fun addMessage(convId: String, role: String, content: String, images: List<String>, stats: String?, now: Long): Map<String, Any?> {
        var result: Map<String, Any?> = emptyMap()
        writableDatabase.transaction {
            val seq = rawQuery("SELECT COALESCE(MAX(seq), -1) + 1 FROM messages WHERE conv_id = ? AND arch = 0", arrayOf(convId))
                .use { c -> c.moveToFirst(); c.getInt(0) }
            // A regenerated reply follows the versions archived at its seq;
            // a message from the user there (the regenerate failed and the
            // user moved on) replaces that reply, versions and all.
            if (role != "model") {
                delete("message_versions", "conv_id = ? AND seq = ? AND arch = 0", arrayOf(convId, seq.toString()))
            }
            // A user message follows the branches archived at its seq (an
            // edit), a reply the versions archived there (a regenerate).
            val (version, versionCount) = rawQuery(
                if (role == "user") {
                    "SELECT COALESCE(MAX(ord), -1) + 1, COUNT(*) + 1 FROM branches WHERE conv_id = ? AND seq = ? AND owner = 0"
                } else {
                    "SELECT COALESCE(MAX(ord), -1) + 1, COUNT(*) + 1 FROM message_versions WHERE conv_id = ? AND seq = ? AND arch = 0"
                },
                arrayOf(convId, seq.toString()),
            ).use { c -> c.moveToFirst(); c.getInt(0) to c.getInt(1) }
            val id = insertOrThrow("messages", null, ContentValues().apply {
                put("conv_id", convId)
                put("seq", seq)
                put("role", role)
                put("content", sealText(content))
                put("images", images.joinToString(","))
                put("created", now)
                put("stats", stats)
                put("version", version)
            })
            indexMessage(this, id, convId, content)
            execSQL(
                "UPDATE conversations SET updated = ?, message_count = message_count + 1 WHERE id = ?",
                arrayOf<Any>(now, convId),
            )
            result = mapOf("id" to id, "seq" to seq, "version" to version, "versionCount" to versionCount)
        }
        return result
    }

    /** Replaces what is kept about how message [id] was written, and nothing else. */
    fun setStats(id: Long, stats: String) {
        writableDatabase.update("messages", ContentValues().apply { put("stats", stats) }, "id = ?", arrayOf(id.toString()))
    }

    fun updateMessage(id: Long, content: String, stats: String?) {
        writableDatabase.transaction {
            // The text changed, so its vector is stale; the indexer redoes it.
            delete("vectors", "msg_id = ?", arrayOf(id.toString()))
            update("messages", ContentValues().apply {
                put("content", sealText(content))
                put("stats", stats)
                putNull("tokens")
                putNull("tokens_model")
            }, "id = ?", arrayOf(id.toString()))
            val convId = rawQuery("SELECT conv_id FROM messages WHERE id = ?", arrayOf(id.toString()))
                .use { c -> c.moveToFirst(); c.getString(0) }
            indexMessage(this, id, convId, content)
        }
        dropVectorCache()
    }

    /** Stores token counts (message id → count) made by [model]'s tokenizer. */
    fun setTokens(counts: Map<Long, Int>, model: String) {
        writableDatabase.transaction {
            val stmt = compileStatement("UPDATE messages SET tokens = ?, tokens_model = ? WHERE id = ?")
            for ((id, n) in counts) {
                stmt.bindLong(1, n.toLong())
                stmt.bindString(2, model)
                stmt.bindLong(3, id)
                stmt.executeUpdateDelete()
            }
        }
    }

    /**
     * Deletes every message with seq >= [fromSeq] (edit and regenerate) and
     * their images and documents, except [keepImages] and [keepDocs], which
     * an edited message carries over. With [archive] (regenerate) the reply at [fromSeq] is kept as an
     * earlier version, and the next message added there follows it; without,
     * the versions at [fromSeq] go too, since a different message takes
     * that place.
     */
    fun truncate(convId: String, fromSeq: Int, keepImages: Set<String>, keepDocs: Set<String>, archive: Boolean) {
        writableDatabase.transaction {
            DocumentStore.deleteIn(this, DocumentStore.idsFromSeq(this, convId, fromSeq, keepDocs))
            if (archive) {
                execSQL(
                    "INSERT INTO message_versions(conv_id, seq, ord, content, stats, created) " +
                        "SELECT conv_id, seq, version, content, stats, created FROM messages WHERE conv_id = ? AND seq = ? AND arch = 0",
                    arrayOf<Any>(convId, fromSeq),
                )
                execSQL(
                    "INSERT INTO version_actions(conv_id, seq, ord, arch, idx, data) " +
                        "SELECT m.conv_id, m.seq, m.version, 0, a.ord, a.data FROM actions a JOIN messages m ON m.id = a.msg_id " +
                        "WHERE m.conv_id = ? AND m.seq = ? AND m.arch = 0",
                    arrayOf<Any>(convId, fromSeq),
                )
            }
            delete(
                "message_versions",
                "conv_id = ? AND seq >= ? AND arch = 0",
                arrayOf(convId, (if (archive) fromSeq + 1 else fromSeq).toString()),
            )
            val ids = rawQuery("SELECT id, images FROM messages WHERE conv_id = ? AND seq >= ? AND arch = 0", arrayOf(convId, fromSeq.toString()))
                .use { c -> buildList { while (c.moveToNext()) add(c.getLong(0) to c.getString(1)) } }
            for ((id, images) in ids) {
                delete("vectors", "msg_id = ?", arrayOf(id.toString()))
                delete("citations", "msg_id = ?", arrayOf(id.toString()))
                delete("actions", "msg_id = ?", arrayOf(id.toString()))
                delete("message_terms", "msg_id = ?", arrayOf(id.toString()))
                images.split(',').filter { it.isNotEmpty() && it !in keepImages }
                    .forEach { delete("media", "id = ?", arrayOf(it)) }
            }
            delete("messages", "conv_id = ? AND seq >= ? AND arch = 0", arrayOf(convId, fromSeq.toString()))
            execSQL(
                "UPDATE conversations SET message_count = (SELECT COUNT(*) FROM messages WHERE conv_id = ? AND arch = 0), summarized_upto = MIN(summarized_upto, ?) WHERE id = ?",
                arrayOf<Any>(convId, fromSeq, convId),
            )
        }
        dropVectorCache()
    }

    /**
     * Every version of the message at [seq], in the order they were written:
     * `ord`, `content`, `stats`, `created`, and `current` for the one on
     * show.
     */
    fun messageVersions(convId: String, seq: Int): List<Map<String, Any?>> {
        val db = readableDatabase
        val (current, role) = db.rawQuery(
            "SELECT version, content, stats, created, role FROM messages WHERE conv_id = ? AND seq = ? AND arch = 0",
            arrayOf(convId, seq.toString()),
        ).use { c -> if (c.moveToFirst()) versionRow(c, current = true) to c.getString(4) else return emptyList() }
        val archived = if (role == "user") {
            // A branch's message at its root seq is the version it archived.
            db.rawQuery(
                "SELECT b.ord, m.content, m.stats, m.created FROM branches b " +
                    "JOIN messages m ON m.arch = b.id AND m.seq = b.seq WHERE b.conv_id = ? AND b.seq = ? AND b.owner = 0",
                arrayOf(convId, seq.toString()),
            )
        } else {
            db.rawQuery(
                "SELECT ord, content, stats, created FROM message_versions WHERE conv_id = ? AND seq = ? AND arch = 0",
                arrayOf(convId, seq.toString()),
            )
        }.use { c -> buildList { while (c.moveToNext()) add(versionRow(c, current = false)) } }
        return (archived + current).sortedBy { it["ord"] as Int }
    }

    private fun versionRow(c: android.database.Cursor, current: Boolean) = mapOf(
        "ord" to c.getInt(0),
        "content" to openText(c.getBlob(1)),
        "stats" to c.getString(2),
        "created" to c.getLong(3),
        "current" to current,
    )

    /**
     * Shows version [ord] of the message at [seq]. A reply's version trades
     * places with the one on show, which is archived under its own ord; a
     * user message's version brings its whole branch back (see [branchFrom]).
     */
    fun selectVersion(convId: String, seq: Int, ord: Int) {
        writableDatabase.transaction {
            val (msgId, shown, role) = rawQuery(
                "SELECT id, version, role FROM messages WHERE conv_id = ? AND seq = ? AND arch = 0",
                arrayOf(convId, seq.toString()),
            ).use { c -> check(c.moveToFirst()) { "No message at $seq" }; Triple(c.getLong(0), c.getInt(1), c.getString(2)) }
            if (shown == ord) return@transaction
            if (role == "user") {
                selectBranch(this, convId, seq, msgId, shown, ord)
                return@transaction
            }
            val (content, stats, created) = rawQuery(
                "SELECT content, stats, created FROM message_versions WHERE conv_id = ? AND seq = ? AND ord = ? AND arch = 0",
                arrayOf(convId, seq.toString(), ord.toString()),
            ).use { c ->
                check(c.moveToFirst()) { "No version $ord at $seq" }
                Triple(c.getBlob(0), c.getString(1), c.getLong(2))
            }
            execSQL(
                "INSERT INTO message_versions(conv_id, seq, ord, content, stats, created) " +
                    "SELECT conv_id, seq, version, content, stats, created FROM messages WHERE id = ?",
                arrayOf<Any>(msgId),
            )
            execSQL(
                "INSERT INTO version_actions(conv_id, seq, ord, arch, idx, data) " +
                    "SELECT ?, ?, ?, 0, ord, data FROM actions WHERE msg_id = ?",
                arrayOf<Any>(convId, seq, shown, msgId),
            )
            delete("actions", "msg_id = ?", arrayOf(msgId.toString()))
            execSQL(
                "INSERT INTO actions(msg_id, ord, data) SELECT ?, idx, data FROM version_actions " +
                    "WHERE conv_id = ? AND seq = ? AND ord = ? AND arch = 0",
                arrayOf<Any>(msgId, convId, seq, ord),
            )
            delete("message_versions", "conv_id = ? AND seq = ? AND ord = ? AND arch = 0", arrayOf(convId, seq.toString(), ord.toString()))
            update("messages", ContentValues().apply {
                put("content", content)
                put("stats", stats)
                put("created", created)
                put("version", ord)
                putNull("tokens")
                putNull("tokens_model")
            }, "id = ?", arrayOf(msgId.toString()))
            delete("vectors", "msg_id = ?", arrayOf(msgId.toString()))
            indexMessage(this, msgId, convId, openText(content))
        }
        dropVectorCache()
    }

    /**
     * Moves the live message at [seq] and everything after it into a new
     * archived branch, so the user message can be rewritten without losing
     * what followed. The archived messages leave the search and recall
     * indexes; the documents attached to the first message are remembered
     * with the branch.
     */
    fun branchFrom(convId: String, seq: Int) {
        writableDatabase.transaction {
            val (rootId, version) = rawQuery(
                "SELECT id, version FROM messages WHERE conv_id = ? AND seq = ? AND arch = 0 AND role = 'user'",
                arrayOf(convId, seq.toString()),
            ).use { c -> check(c.moveToFirst()) { "No user message at $seq" }; c.getLong(0) to c.getInt(1) }
            archiveLive(this, convId, seq, rootId, version)
        }
        dropVectorCache()
    }

    /** Archives the live tail from [seq] as a branch of ord [ord]; returns the branch id. */
    private fun archiveLive(db: SQLiteDatabase, convId: String, seq: Int, rootId: Long, ord: Int): Long {
        val docs = db.rawQuery("SELECT id FROM documents WHERE msg_id = ?", arrayOf(rootId.toString()))
            .use { c -> buildList { while (c.moveToNext()) add(c.getString(0)) } }
        val branchId = db.insertOrThrow("branches", null, ContentValues().apply {
            put("conv_id", convId)
            put("seq", seq)
            put("ord", ord)
            put("docs", docs.joinToString(","))
        })
        // Branches archived at later positions hung off the prefix that now
        // moves into this one, so they belong to it, not to the live chat.
        db.execSQL(
            "UPDATE branches SET owner = ? WHERE conv_id = ? AND owner = 0 AND seq > ? AND id != ?",
            arrayOf<Any>(branchId, convId, seq, branchId),
        )
        db.execSQL(
            "DELETE FROM vectors WHERE msg_id IN (SELECT id FROM messages WHERE conv_id = ? AND seq >= ? AND arch = 0)",
            arrayOf<Any>(convId, seq),
        )
        db.execSQL(
            "DELETE FROM message_terms WHERE msg_id IN (SELECT id FROM messages WHERE conv_id = ? AND seq >= ? AND arch = 0)",
            arrayOf<Any>(convId, seq),
        )
        db.execSQL("UPDATE messages SET arch = ? WHERE conv_id = ? AND seq >= ? AND arch = 0", arrayOf<Any>(branchId, convId, seq))
        db.execSQL(
            "UPDATE message_versions SET arch = ? WHERE conv_id = ? AND seq >= ? AND arch = 0",
            arrayOf<Any>(branchId, convId, seq),
        )
        settleAfterBranchChange(db, convId, seq)
        return branchId
    }

    /** Brings branch [ord] at [seq] back to life; the live one is archived in its place. */
    private fun selectBranch(db: SQLiteDatabase, convId: String, seq: Int, liveRootId: Long, liveOrd: Int, ord: Int) {
        val (target, docs) = db.rawQuery(
            "SELECT id, docs FROM branches WHERE conv_id = ? AND seq = ? AND ord = ? AND owner = 0",
            arrayOf(convId, seq.toString(), ord.toString()),
        ).use { c -> check(c.moveToFirst()) { "No version $ord at $seq" }; c.getLong(0) to c.getString(1) }
        archiveLive(db, convId, seq, liveRootId, liveOrd)
        db.execSQL("UPDATE messages SET arch = 0 WHERE conv_id = ? AND arch = ?", arrayOf<Any>(convId, target))
        db.execSQL("UPDATE message_versions SET arch = 0 WHERE conv_id = ? AND arch = ?", arrayOf<Any>(convId, target))
        db.delete("branches", "id = ?", arrayOf(target.toString()))
        // The branches that hung off the restored history are live siblings again.
        db.execSQL("UPDATE branches SET owner = 0 WHERE conv_id = ? AND owner = ?", arrayOf<Any>(convId, target))
        val restored = db.rawQuery(
            "SELECT id, conv_id, content FROM messages WHERE conv_id = ? AND seq >= ? AND arch = 0",
            arrayOf(convId, seq.toString()),
        ).use { c -> buildList { while (c.moveToNext()) add(Triple(c.getLong(0), c.getString(1), openText(c.getBlob(2)))) } }
        for ((id, conv, text) in restored) indexMessage(db, id, conv, text)
        val rootId = restored.first().first
        for (docId in docs.split(',').filter { it.isNotEmpty() }) {
            db.execSQL("UPDATE documents SET msg_id = ? WHERE id = ?", arrayOf<Any>(rootId, docId))
        }
        settleAfterBranchChange(db, convId, seq)
    }

    /**
     * The live message count, and the summary: one that folded messages
     * from [seq] on describes a branch that is no longer shown, so it goes.
     */
    private fun settleAfterBranchChange(db: SQLiteDatabase, convId: String, seq: Int) {
        db.execSQL(
            "UPDATE conversations SET message_count = (SELECT COUNT(*) FROM messages WHERE conv_id = ? AND arch = 0), " +
                "summary = CASE WHEN summarized_upto > ? THEN NULL ELSE summary END, " +
                "summarized_upto = CASE WHEN summarized_upto > ? THEN 0 ELSE summarized_upto END WHERE id = ?",
            arrayOf<Any>(convId, seq, seq, convId),
        )
    }

    // -- Media ------------------------------------------------------------------

    fun putImage(id: String, jpeg: ByteArray, thumb: ByteArray) = putImageIn(writableDatabase, id, jpeg, thumb)

    internal fun putImageIn(db: SQLiteDatabase, id: String, jpeg: ByteArray, thumb: ByteArray) {
        db.insertOrThrow("media", null, ContentValues().apply {
            put("id", id)
            put("data", seal(jpeg))
            put("thumb", seal(thumb))
        })
    }

    fun image(id: String, thumb: Boolean): ByteArray? =
        readableDatabase.rawQuery("SELECT ${if (thumb) "thumb" else "data"} FROM media WHERE id = ?", arrayOf(id))
            .use { c -> if (c.moveToFirst()) unseal(c.getBlob(0)) else null }

    // -- Search & recall --------------------------------------------------------

    /** Conversations whose title has a word starting with each word of [query]. */
    fun search(query: String, limit: Int): List<Map<String, Any?>> {
        val words = TitleTerms.words(query).distinct()
        if (words.isEmpty()) return emptyList()
        val db = readableDatabase
        var matches: Set<String>? = null
        for (w in words) {
            val ids = db.rawQuery(
                "SELECT DISTINCT conv_id FROM title_terms WHERE hash = ?",
                arrayOf(termHash(TitleTerms.clipPrefix(w)).toString()),
            ).use { c -> buildSet { while (c.moveToNext()) add(c.getString(0)) } }
            matches = matches?.intersect(ids) ?: ids
            if (matches.isEmpty()) return emptyList()
        }
        val placeholders = matches!!.joinToString(",") { "?" }
        return db.rawQuery(
            "SELECT $conversationColumns FROM conversations WHERE id IN ($placeholders) ORDER BY pinned DESC, updated DESC LIMIT $limit",
            matches.toTypedArray(),
        ).use { c -> buildList { while (c.moveToNext()) add(conversationRow(c)) } }
    }

    /**
     * Messages that [MessageTerms.match] [query], newest chat first and
     * newest message first within a chat, as (conversation id, seq, text,
     * match). Only messages the index lists under every query word's prefix
     * are decrypted.
     */
    private fun textMatches(query: String, convId: String?): Sequence<TextMatch> = sequence {
        val words = MessageTerms.words(query)
        if (words.isEmpty()) return@sequence
        val hashes = words.map { termHash(MessageTerms.lookupTerm(it)) }.distinct()
        val inConv = if (convId == null) "" else " AND conv_id = ?"
        val args = hashes.map(Long::toString) + listOfNotNull(convId)
        readableDatabase.rawQuery(
            "SELECT m.conv_id, m.seq, m.content FROM messages m JOIN conversations c ON c.id = m.conv_id " +
                "WHERE m.id IN (SELECT msg_id FROM message_terms WHERE hash IN (${hashes.joinToString(",") { "?" }})$inConv " +
                "GROUP BY msg_id HAVING COUNT(DISTINCT hash) = ${hashes.size}) " +
                "ORDER BY c.updated DESC, m.conv_id, m.seq DESC",
            args.toTypedArray(),
        ).use { c ->
            while (c.moveToNext()) {
                val text = openText(c.getBlob(2))
                val at = MessageTerms.match(text, words) ?: continue
                yield(TextMatch(c.getString(0), c.getInt(1), text, at))
            }
        }
    }

    private class TextMatch(val convId: String, val seq: Int, val text: String, val at: IntRange)

    /**
     * Conversations (as [listConversations] rows) with a message matching
     * [query] (every query word starts a word of it, ignoring case), most
     * recently updated first, each with its newest matching message cut
     * around the match as `snippet` and that message's `seq`.
     */
    fun searchText(query: String, limit: Int): List<Map<String, Any?>> {
        val found = LinkedHashMap<String, TextMatch>()
        for (m in textMatches(query, null)) {
            if (m.convId in found) continue
            found[m.convId] = m
            if (found.size == limit) break
        }
        // Every id came from the join in textMatches, on this same db thread.
        return found.values.map { m ->
            getConversation(m.convId)!! + mapOf("snippet" to snippet(m.text, m.at.first, m.at.count()), "seq" to m.seq)
        }
    }

    /** Seqs of [convId]'s messages matching [query], newest first. */
    fun findInChat(convId: String, query: String): List<Int> =
        textMatches(query, convId).map { it.seq }.toList()

    private fun snippet(text: String, at: Int, length: Int): String {
        val start = maxOf(0, at - SNIPPET_BEFORE)
        val end = minOf(text.length, at + length + SNIPPET_AFTER)
        val body = text.substring(start, end).replace(Regex("\\s+"), " ").trim()
        return (if (start > 0) "…" else "") + body + (if (end < text.length) "…" else "")
    }

    internal fun packVector(v: FloatArray): ByteArray {
        val buf = ByteBuffer.allocate(v.size * 4).order(ByteOrder.LITTLE_ENDIAN)
        v.forEach { buf.putFloat(it) }
        return seal(buf.array())
    }

    internal fun unpackVector(sealed: ByteArray): FloatArray {
        val buf = ByteBuffer.wrap(unseal(sealed)).order(ByteOrder.LITTLE_ENDIAN)
        return FloatArray(buf.remaining() / 4) { buf.getFloat() }
    }

    private class Vec(val msgId: Long, val convId: String, val v: FloatArray)

    /** Decrypted vectors, loaded on the first recall and kept while unchanged. */
    private var vectorCache: MutableList<Vec>? = null

    @Synchronized
    private fun dropVectorCache() {
        vectorCache = null
    }

    @Synchronized
    private fun vectors(): List<Vec> = vectorCache ?: readableDatabase
        .rawQuery("SELECT msg_id, conv_id, vec FROM vectors", null)
        .use { c ->
            buildList {
                while (c.moveToNext()) {
                    val blob = c.getBlob(2)
                    if (blob.isNotEmpty()) add(Vec(c.getLong(0), c.getString(1), unpackVector(blob)))
                }
            }
        }
        .toMutableList()
        .also { vectorCache = it }

    @Synchronized
    private fun cacheVector(v: Vec) {
        vectorCache?.add(v)
    }

    /**
     * Embeds up to [limit] messages that have no vector yet, newest first;
     * returns how many it stored (0 once everything is indexed).
     */
    fun indexVectors(embedder: TextEmbedder, modelPath: String, limit: Int): Int {
        val pending = readableDatabase.rawQuery(
            "SELECT m.id, m.conv_id, m.content FROM messages m LEFT JOIN vectors v ON v.msg_id = m.id " +
                "JOIN conversations c ON c.id = m.conv_id " +
                "WHERE v.msg_id IS NULL AND m.arch = 0 AND c.private = 0 ORDER BY m.id DESC LIMIT ?",
            arrayOf(limit.toString()),
        ).use { c ->
            buildList { while (c.moveToNext()) add(Triple(c.getLong(0), c.getString(1), openText(c.getBlob(2)).trim())) }
        }
        if (pending.isEmpty()) return 0
        val texts = pending.filter { it.third.isNotEmpty() }
        val vecs = embedder.embed(modelPath, texts.map { Embedder.document(it.third) })
        val byId = texts.map { it.first }.zip(vecs).toMap()
        var stored = pending
        writableDatabase.transaction {
            // A chat made private while its messages were being embedded
            // must not get their vectors.
            val private = rawQuery("SELECT id FROM conversations WHERE private = 1", null)
                .use { c -> buildSet { while (c.moveToNext()) add(c.getString(0)) } }
            stored = pending.filter { it.second !in private }
            for ((id, conv, _) in stored) {
                val v = byId[id]
                insertWithOnConflict("vectors", null, ContentValues().apply {
                    put("msg_id", id)
                    put("conv_id", conv)
                    put("vec", if (v == null) ByteArray(0) else packVector(v))
                }, SQLiteDatabase.CONFLICT_REPLACE)
            }
        }
        for ((id, conv, _) in stored) byId[id]?.let { cacheVector(Vec(id, conv, it)) }
        return pending.size
    }

    /**
     * Past messages related to [query] that the prompt of [convId] does not
     * carry, most similar first: its own before [foldedUpto] and, with
     * [others], those of other conversations. Related are those whose
     * similarity is beyond what unrelated messages reach (see
     * [Relatedness]). The embedding model reads as much of a message as its
     * own context holds.
     */
    fun recall(
        embedder: TextEmbedder,
        modelPath: String,
        query: String,
        convId: String,
        foldedUpto: Int,
        others: Boolean,
    ): List<Map<String, Any?>> {
        if (query.isBlank()) return emptyList()
        val q = embedder.embedQuery(modelPath, query.trim())
        val folded = readableDatabase.rawQuery(
            "SELECT id FROM messages WHERE conv_id = ? AND arch = 0 AND seq < ?",
            arrayOf(convId, foldedUpto.toString()),
        ).use { c -> buildSet { while (c.moveToNext()) add(c.getLong(0)) } }
        return rankAndLoad(embedder, modelPath, q) { if (it.convId == convId) it.msgId in folded else others }
    }

    /** Messages related to [query], best first, one per conversation. */
    fun searchMessages(embedder: TextEmbedder, modelPath: String, query: String): List<Map<String, Any?>> {
        if (query.isBlank()) return emptyList()
        val q = embedder.embedQuery(modelPath, query.trim())
        return rankAndLoad(embedder, modelPath, q) { true }.distinctBy { it["convId"] }
    }

    /** How many messages have a vector, of all messages. */
    fun vectorStatus(): Map<String, Any?> = readableDatabase.rawQuery(
        "SELECT (SELECT COUNT(*) FROM vectors), " +
            "(SELECT COUNT(*) FROM messages m JOIN conversations c ON c.id = m.conv_id WHERE m.arch = 0 AND c.private = 0)",
        null,
    ).use { c ->
        c.moveToFirst()
        mapOf("indexed" to c.getInt(0), "total" to c.getInt(1))
    }

    private fun modelKey(modelPath: String) = java.io.File(modelPath).name

    /**
     * What unrelated messages score against queries, for [modelPath]'s
     * embedding model: sampled from this store's own messages (each used as
     * a query against the vectors of other chats) and kept until the store
     * has doubled, since the sample size and the threshold grow with it.
     */
    private fun nullFit(embedder: TextEmbedder, modelPath: String, all: List<Vec>): Calibration? {
        if (all.size < 2) return null
        val key = modelKey(modelPath)
        val stored = readableDatabase.rawQuery(
            "SELECT center, scale, doc_center, doc_scale, n FROM recall_null WHERE model = ?", arrayOf(key),
        ).use { c ->
            if (c.moveToFirst()) Calibration(Relatedness.NullFit(c.getDouble(0), c.getDouble(1)), Relatedness.NullFit(c.getDouble(2), c.getDouble(3)), c.getInt(4)) else null
        }
        if (stored != null && all.size < stored.n * 2) return stored
        val fit = sampleNull(embedder, modelPath, all) ?: return stored
        writableDatabase.execSQL(
            "INSERT OR REPLACE INTO recall_null(model, center, scale, doc_center, doc_scale, n) VALUES(?,?,?,?,?,?)",
            arrayOf<Any>(key, fit.query.center, fit.query.scale, fit.doc.center, fit.doc.scale, fit.n),
        )
        return fit
    }

    /** What unrelated pairs score: a query against a message, and a message against a message. */
    class Calibration(val query: Relatedness.NullFit, val doc: Relatedness.NullFit, val n: Int)

    /**
     * The calibration of [modelPath]'s embedding model for this store, or
     * null while there are too few messages to tell what unrelated looks
     * like. Runs on the embedding thread.
     */
    fun relatedness(embedder: TextEmbedder, modelPath: String): Map<String, Any?>? {
        val fit = nullFit(embedder, modelPath, vectors()) ?: return null
        return mapOf(
            "center" to fit.query.center, "scale" to fit.query.scale,
            "docCenter" to fit.doc.center, "docScale" to fit.doc.scale, "n" to fit.n,
        )
    }

    private fun sampleNull(embedder: TextEmbedder, modelPath: String, all: List<Vec>): Calibration? {
        val q = Relatedness.sampleSize(all.size).coerceAtMost(all.size)
        val step = all.size.toDouble() / q
        val picked = (0 until q).map { all[(it * step).toInt()] }
        val texts = messageTexts(picked.map { it.msgId })
        val usable = picked.filter { texts[it.msgId]?.isNotBlank() == true }
        if (usable.isEmpty()) return null
        val queries = embedder.embed(modelPath, usable.map { Embedder.query(texts.getValue(it.msgId).trim()) })
        var count = 0
        var docCount = 0
        val sims = FloatArray(usable.size * all.size)
        val docSims = FloatArray(usable.size * all.size)
        // Messages of one chat tend to share its subject, so unrelated pairs
        // are taken across chats; a first chat has only its own to go by.
        val oneChat = all.all { it.convId == all[0].convId }
        for ((i, s) in usable.withIndex()) {
            for (other in all) {
                val sameSubject = if (oneChat) other.msgId == s.msgId else other.convId == s.convId
                if (sameSubject || other.v.size != queries[i].size) continue
                sims[count++] = dot(queries[i], other.v)
                docSims[docCount++] = dot(s.v, other.v)
            }
        }
        return if (count == 0) null else Calibration(Relatedness.fit(sims.copyOf(count)), Relatedness.fit(docSims.copyOf(docCount)), all.size)
    }

    /** Decrypted text of the messages [ids], in as few queries as the SQLite variable limit allows. */
    private fun messageTexts(ids: List<Long>): Map<Long, String> {
        val out = HashMap<Long, String>(ids.size)
        for (chunk in ids.chunked(SQLITE_VARIABLES)) {
            readableDatabase.rawQuery(
                "SELECT id, content FROM messages WHERE id IN (${chunk.joinToString(",") { "?" }})",
                chunk.map { it.toString() }.toTypedArray(),
            ).use { c -> while (c.moveToNext()) out[c.getLong(0)] = openText(c.getBlob(1)) }
        }
        return out
    }

    /**
     * The stored messages related to [q]: those whose similarity exceeds the
     * threshold for this many candidates (see [Relatedness]), best first. A
     * query that resembles nothing finds nothing; until enough messages
     * exist to tell what unrelated looks like, nothing is related.
     */
    private fun rankAndLoad(embedder: TextEmbedder, modelPath: String, q: FloatArray, among: (Vec) -> Boolean): List<Map<String, Any?>> {
        val all = vectors()
        val fit = nullFit(embedder, modelPath, all) ?: return emptyList()
        val candidates = all.filter { it.v.size == q.size && among(it) }
        if (candidates.isEmpty()) return emptyList()
        val threshold = Relatedness.threshold(fit.query, candidates.size)
        val top = candidates.map { it to dot(q, it.v) }.filter { it.second > threshold }.sortedByDescending { it.second }
        if (top.isEmpty()) return emptyList()
        val rows = HashMap<Long, Map<String, Any?>>(top.size)
        for (chunk in top.chunked(SQLITE_VARIABLES)) {
            readableDatabase.rawQuery(
                "SELECT id, conv_id, role, content, created FROM messages WHERE id IN (${chunk.joinToString(",") { "?" }})",
                chunk.map { it.first.msgId.toString() }.toTypedArray(),
            ).use { c ->
                while (c.moveToNext()) {
                    rows[c.getLong(0)] = mapOf(
                        "convId" to c.getString(1),
                        "role" to c.getString(2),
                        "content" to openText(c.getBlob(3)),
                        "created" to c.getLong(4),
                    )
                }
            }
        }
        return top.mapNotNull { (vec, score) -> rows[vec.msgId]?.plus("score" to score.toDouble()) }
    }

    private fun dot(a: FloatArray, b: FloatArray): Float {
        var s = 0f
        for (i in a.indices) s += a[i] * b[i]
        return s
    }

    /**
     * Fills the store with synthetic messages and random unit vectors and
     * times paging, title search and a full recall scan (Settings →
     * Performance). No model is needed.
     */
    fun selfTest(messages: Int): Map<String, Any?> {
        val conv = "selftest-" + System.nanoTime()
        val random = java.util.Random(7)
        val t0 = System.nanoTime()
        createConversation(conv, "Self test harbour lights", System.currentTimeMillis(), private = false, direct = false)
        writableDatabase.transaction {
            for (i in 0 until messages) {
                val id = (addMessage(conv, if (i % 2 == 0) "user" else "model",
                    "Message $i about lighthouses, tides and the harbour at dusk number ${i % 97}", emptyList(), null, i.toLong())["id"] as Long)
                val v = FloatArray(Embedder.DIMS) { random.nextGaussian().toFloat() }
                val n = Math.sqrt(v.sumOf { (it * it).toDouble() }).toFloat()
                for (k in v.indices) v[k] /= n
                insertOrThrow("vectors", null, ContentValues().apply {
                    put("msg_id", id)
                    put("conv_id", conv)
                    put("vec", packVector(v))
                })
            }
        }
        dropVectorCache()
        val insertMs = (System.nanoTime() - t0) / 1e6
        val t1 = System.nanoTime()
        messages(conv, Int.MAX_VALUE, 40)
        val pageMs = (System.nanoTime() - t1) / 1e6
        val t2 = System.nanoTime()
        search("harb", 20)
        val searchMs = (System.nanoTime() - t2) / 1e6
        // A miss across all chats, and a find that matches (and so
        // decrypts) every message of one chat, the slowest a find can be.
        val t4 = System.nanoTime()
        searchText("no message says this", 20)
        val textSearchMs = (System.nanoTime() - t4) / 1e6
        val t5 = System.nanoTime()
        findInChat(conv, "harbour")
        val findMs = (System.nanoTime() - t5) / 1e6
        val q = FloatArray(Embedder.DIMS) { if (it == 0) 1f else 0f }
        val t3 = System.nanoTime()
        vectors().maxOfOrNull { if (it.v.size == q.size) dot(q, it.v) else 0f }
        val recallMs = (System.nanoTime() - t3) / 1e6
        deleteConversation(conv)
        return mapOf(
            "messages" to messages, "insertMs" to insertMs, "pageMs" to pageMs, "searchMs" to searchMs,
            "textSearchMs" to textSearchMs, "findMs" to findMs, "recallMs" to recallMs,
        )
    }
}

internal inline fun SQLiteDatabase.transaction(block: SQLiteDatabase.() -> Unit) {
    beginTransaction()
    try {
        block()
        setTransactionSuccessful()
    } finally {
        endTransaction()
    }
}

/** Title words for the search box: letters and digits, lower-cased. */
object TitleTerms {
    private val split = Regex("[^\\p{L}\\p{N}]+")

    fun words(text: String): List<String> =
        text.lowercase().split(split).filter { it.length >= 2 }

    /** Prefixes of 2..10 characters, so titles match while the user types. */
    fun prefixes(word: String): List<String> =
        (2..minOf(word.length, 10)).map { word.substring(0, it) }

    fun clipPrefix(word: String) = if (word.length > 10) word.substring(0, 10) else word
}
