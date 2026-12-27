package xyz.vmflow.models

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

enum class InboxKind { PROBLEM, FEEDBACK, WISH }
enum class InboxStatus(val value: String) { NEW("new"), REVIEWED("reviewed"), DISMISSED("dismissed") }
enum class InboxSource(val table: String) { FEEDBACK("machine_feedback"), WISHES("product_wishes") }

/**
 * One customer submission from the public machine page. Two tables share it:
 * `machine_feedback` (problem, feedback) and `product_wishes` (wish).
 */
data class InboxItem(
    val id: String,
    val source: InboxSource,
    val kind: InboxKind,
    val message: String,
    val email: String?,
    val status: InboxStatus,
    val createdAt: String,
    val machineId: String?,
    val machineName: String?,
) {
    val isOpen: Boolean get() = status == InboxStatus.NEW
    val key: String get() = "${source.table}:$id"
}

@Serializable
data class InboxMachineName(val name: String? = null)

/** Row of either table; [type] only exists in `machine_feedback`. */
@Serializable
data class InboxRow(
    val id: String,
    val type: String? = null,
    val message: String? = null,
    @SerialName("wish_text") val wishText: String? = null,
    val email: String? = null,
    val status: String,
    @SerialName("created_at") val createdAt: String,
    @SerialName("machine_id") val machineId: String? = null,
    val vendingMachine: InboxMachineName? = null,
) {
    /** Null for a kind or status this app version does not know. */
    fun toItem(source: InboxSource): InboxItem? {
        val kind = when {
            source == InboxSource.WISHES -> InboxKind.WISH
            type == "problem" -> InboxKind.PROBLEM
            type == "feedback" -> InboxKind.FEEDBACK
            else -> return null
        }
        return InboxItem(
            id = id,
            source = source,
            kind = kind,
            message = (if (source == InboxSource.WISHES) wishText else message).orEmpty(),
            email = email?.ifBlank { null },
            status = InboxStatus.entries.find { it.value == status } ?: return null,
            createdAt = createdAt,
            machineId = machineId,
            machineName = vendingMachine?.name,
        )
    }
}
