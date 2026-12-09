package dev.abdullah.aithra

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * What Aithra itself set: its alarms, timers and reminders, by kind. Clock
 * apps do not expose their alarms to other apps, so this is the only record.
 *
 * The file is AES-256-GCM encrypted with a Keystore key that never leaves
 * the device. It has its own key, not the app's Flutter-held data key,
 * because it must be readable with no UI running: the boot receiver
 * reschedules reminders before the app is ever opened.
 *
 * Every access takes one lock, and a write goes to a temp file that is then
 * renamed over the ledger, so a crash leaves the old or the new file whole.
 */
class ActionLedger private constructor(context: Context) {
    private val file = File(context.noBackupFilesDir, "ledger.bin")
    private val lock = Any()

    /** Runs [block] on the stored ledger and saves it when [block] says it changed it. */
    private fun <T> edit(block: (LedgerBook) -> Pair<T, Boolean>): T = synchronized(lock) {
        val book = load()
        val (result, changed) = block(book)
        if (changed) save(book)
        result
    }

    fun add(kind: String, item: Map<String, Any?>): String = edit { it.add(kind, item) to true }

    fun insert(kind: String, item: Map<String, Any?>) = edit { it.insert(kind, item) to true }

    fun list(kind: String, now: Long): List<Map<String, Any?>> = edit { book ->
        val pruned = book.prune(kind, now)
        book.items(kind) to pruned
    }

    fun remove(kind: String, id: String): Map<String, Any?>? = edit { book ->
        val removed = book.remove(kind, id)
        removed to (removed != null)
    }

    fun replace(kind: String, id: String, item: Map<String, Any?>): Map<String, Any?>? = edit { book ->
        val previous = book.replace(kind, id, item)
        previous to (previous != null)
    }

    private fun load(): LedgerBook {
        if (!file.exists()) return LedgerBook()
        val bytes = file.readBytes()
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(TAG_BITS, bytes, 0, IV_BYTES))
        val json = String(cipher.doFinal(bytes, IV_BYTES, bytes.size - IV_BYTES), Charsets.UTF_8)
        @Suppress("UNCHECKED_CAST")
        return LedgerBook.fromPlain(plain(JSONObject(json)) as Map<String, Any?>)
    }

    private fun save(book: LedgerBook) {
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, key())
        val sealed = cipher.doFinal(JSONObject(book.toPlain()).toString().toByteArray(Charsets.UTF_8))
        val temp = File(file.parentFile, "ledger.tmp")
        temp.writeBytes(cipher.iv + sealed)
        Files.move(temp.toPath(), file.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
    }

    // https://developer.android.com/privacy-and-security/keystore
    private fun key(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey(ALIAS, null) as SecretKey?)?.let { return it }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").apply {
            init(
                KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .setKeySize(256)
                    .build(),
            )
        }.generateKey()
    }

    companion object {
        private const val ALIAS = "aithra_ledger"
        private const val TRANSFORMATION = "AES/GCM/NoPadding"
        private const val IV_BYTES = 12
        private const val TAG_BITS = 128

        @Volatile private var instance: ActionLedger? = null

        fun of(context: Context): ActionLedger = instance ?: synchronized(this) {
            instance ?: ActionLedger(context.applicationContext).also { instance = it }
        }

        /** org.json values as plain maps, lists and scalars. */
        private fun plain(value: Any?): Any? = when (value) {
            JSONObject.NULL -> null
            is JSONObject -> value.keys().asSequence().associateWithTo(LinkedHashMap()) { plain(value.get(it)) }
            is JSONArray -> (0 until value.length()).map { plain(value.get(it)) }
            else -> value
        }
    }
}
