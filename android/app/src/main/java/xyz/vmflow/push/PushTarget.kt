package xyz.vmflow.push

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/** Where a tap on a notification leads. */
sealed interface PushTarget {
    data object Dashboard : PushTarget
    data object Inbox : PushTarget
    data object Deals : PushTarget
    data object Warehouse : PushTarget
    data class Machine(val id: String) : PushTarget
    data class Conversation(val id: String) : PushTarget

    companion object {
        private val UUID = Regex("[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")

        fun uuid(value: String?): String? = value?.lowercase()?.takeIf { UUID.matches(it) }

        /**
         * [data] is the push's `data` block as intent extras. Any app can start
         * our launcher activity with extras of its own, so nothing but known
         * types and well-formed ids gets through; RLS decides the rest.
         */
        fun from(data: (String) -> String?): PushTarget? = when (data("type")) {
            "whatsapp" -> uuid(data("conversation_id"))?.let(::Conversation) ?: Inbox
            "inbox" -> Inbox
            "new_deals" -> Deals
            // Without a machine it is the warehouse that ran low.
            "low_stock" -> uuid(data("machine_id"))?.let(::Machine) ?: Warehouse
            "machine_offline", "machine_online", "ota_failed" -> uuid(data("machine_id"))?.let(::Machine) ?: Dashboard
            "sale" -> Dashboard
            else -> null
        }
    }
}

/** Holds a tapped target until the app is signed in and its navigation is up. */
object PushNavigator {
    private val _pending = MutableStateFlow<PushTarget?>(null)
    val pending: StateFlow<PushTarget?> = _pending.asStateFlow()

    private val _inbox = MutableStateFlow<PushTarget?>(null)

    /** What the inbox screen has to show next: a [PushTarget.Conversation] or the reports ([PushTarget.Inbox]). */
    val inbox: StateFlow<PushTarget?> = _inbox.asStateFlow()

    fun open(target: PushTarget) {
        _pending.value = target
    }

    fun routed(target: PushTarget) {
        if (target is PushTarget.Conversation || target == PushTarget.Inbox) _inbox.value = target
        _pending.compareAndSet(target, null)
    }

    fun inboxShown(target: PushTarget) {
        _inbox.compareAndSet(target, null)
    }

    fun clear() {
        _pending.value = null
        _inbox.value = null
    }
}
