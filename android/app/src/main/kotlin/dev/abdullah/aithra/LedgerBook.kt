package dev.abdullah.aithra

/**
 * The ledger's content without storage: items by kind, plus the counter that
 * numbers them. Ids are a kind's first letter and a number that only grows
 * (persisted with the items), so an id is never reused after its item goes.
 * Not thread-safe; [ActionLedger] holds the lock.
 */
class LedgerBook(
    private val kinds: LinkedHashMap<String, MutableList<Map<String, Any?>>> = linkedMapOf(),
    private var counter: Long = 0,
) {
    fun add(kind: String, item: Map<String, Any?>): String {
        require(kind.isNotEmpty() && !kind.startsWith("_")) { "Bad ledger kind \"$kind\"." }
        counter += 1
        val id = "${kind[0]}$counter"
        insert(kind, item + ("id" to id))
        return id
    }

    /** Appends an item that already carries its id. */
    fun insert(kind: String, item: Map<String, Any?>) {
        kinds.getOrPut(kind) { mutableListOf() }.add(item)
    }

    /** Drops items whose `expires` (epoch ms) is before [now]; true when any went. */
    fun prune(kind: String, now: Long): Boolean =
        kinds[kind]?.removeAll { (it["expires"] as Number?)?.toLong()?.let { at -> at < now } == true } ?: false

    fun items(kind: String): List<Map<String, Any?>> = kinds[kind]?.toList() ?: emptyList()

    fun remove(kind: String, id: String): Map<String, Any?>? {
        val list = kinds[kind] ?: return null
        val at = list.indexOfFirst { it["id"] == id }
        return if (at < 0) null else list.removeAt(at)
    }

    /** Swaps the item with this id for [item] (which keeps the id); returns the old one, or null when absent. */
    fun replace(kind: String, id: String, item: Map<String, Any?>): Map<String, Any?>? {
        val list = kinds[kind] ?: return null
        val at = list.indexOfFirst { it["id"] == id }
        if (at < 0) return null
        val previous = list[at]
        list[at] = item + ("id" to id)
        return previous
    }

    fun toPlain(): Map<String, Any?> = LinkedHashMap<String, Any?>().apply {
        putAll(kinds)
        put(COUNTER, counter)
    }

    companion object {
        private const val COUNTER = "_next"

        @Suppress("UNCHECKED_CAST")
        fun fromPlain(plain: Map<String, Any?>): LedgerBook {
            val kinds = linkedMapOf<String, MutableList<Map<String, Any?>>>()
            for ((key, value) in plain) {
                if (key != COUNTER) kinds[key] = (value as List<Map<String, Any?>>).toMutableList()
            }
            return LedgerBook(kinds, (plain[COUNTER] as Number).toLong())
        }
    }
}
