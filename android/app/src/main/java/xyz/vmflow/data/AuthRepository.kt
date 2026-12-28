package xyz.vmflow.data

import io.github.jan.supabase.auth.auth
import io.github.jan.supabase.auth.providers.builtin.Email
import io.github.jan.supabase.auth.status.SessionStatus
import io.github.jan.supabase.functions.functions
import io.github.jan.supabase.exceptions.RestException
import io.ktor.client.call.body
import io.ktor.client.request.setBody
import io.ktor.http.ContentType
import io.ktor.http.contentType
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.flatMapLatest
import kotlinx.coroutines.flow.map
import kotlinx.serialization.json.Json
import xyz.vmflow.models.Organization
import xyz.vmflow.models.OrganizationResponse
import xyz.vmflow.push.PushRepository

/** Outcome of [AuthRepository.deleteAccount], the same three cases as iOS. */
sealed class DeleteAccountOutcome {
    data class Deleted(val companyDeleted: Boolean) : DeleteAccountOutcome()
    /** The caller is the company's only admin: the company name has to be typed to confirm. */
    data object CompanyNameRequired : DeleteAccountOutcome()
    data class Failed(val message: String?) : DeleteAccountOutcome()
}

sealed class AuthState {
    data object Loading : AuthState()
    data object NotAuthenticated : AuthState()
    data class Authenticated(val userId: String) : AuthState()
}

object AuthRepository {
    private val auth get() = SupabaseService.client.auth

    @OptIn(ExperimentalCoroutinesApi::class)
    val authState: Flow<AuthState> = SupabaseService.clientFlow
        .flatMapLatest { it.auth.sessionStatus }
        .map { status ->
        when (status) {
            is SessionStatus.Authenticated -> AuthState.Authenticated(
                status.session.user?.id ?: ""
            )
            is SessionStatus.NotAuthenticated -> AuthState.NotAuthenticated
            is SessionStatus.Initializing -> AuthState.Loading
            // A failed refresh (expired token, unreachable backend) must not
            // fall into Loading: MainActivity awaits `first { it !is Loading }`,
            // so landing here forever would strand the user on a blank screen
            // with no spinner and no way forward. Treat it as signed out so
            // the login screen shows and the flow can restart.
            is SessionStatus.RefreshFailure -> AuthState.NotAuthenticated
            else -> AuthState.Loading
        }
    }

    val isLoggedIn: Boolean
        get() = auth.currentSessionOrNull() != null

    val currentUserId: String?
        get() = auth.currentUserOrNull()?.id

    suspend fun signIn(email: String, password: String): Result<Unit> {
        return try {
            auth.signInWith(Email) {
                this.email = email
                this.password = password
            }
            Result.success(Unit)
        } catch (e: Exception) {
            Result.failure(e)
        }
    }

    suspend fun signUp(email: String, password: String): Result<Unit> {
        return try {
            auth.signUpWith(Email) {
                this.email = email
                this.password = password
            }
            Result.success(Unit)
        } catch (e: Exception) {
            Result.failure(e)
        }
    }

    suspend fun signOut() {
        PushRepository.unregister()
        try {
            auth.signOut()
        } catch (_: Exception) {
            // Offline: at least this phone must forget the session.
            runCatching { auth.clearSession() }
        }
    }

    /**
     * Deletes the signed-in account through the `delete-account` edge function
     * (Google Play and App Store both require in-app deletion). The server
     * alone decides whether the company goes too: for its only admin it
     * answers `company_name_mismatch` until [confirmCompanyName] matches, and
     * the dialog then asks for the name — the app never decides that itself.
     * On success this phone forgets the session.
     */
    suspend fun deleteAccount(confirmCompanyName: String?): DeleteAccountOutcome {
        // While still signed in, so the server can drop this phone's push registration.
        runCatching { PushRepository.unregister() }
        val response = try {
            SupabaseService.client.functions.invoke("delete-account") {
                contentType(ContentType.Application.Json)
                setBody(buildJsonObject {
                    confirmCompanyName?.let { put("confirm_company_name", it) }
                }.toString())
            }
        } catch (e: RestException) {
            return if ((e.error + " " + e.message).contains("company_name_mismatch")) {
                DeleteAccountOutcome.CompanyNameRequired
            } else {
                val reason = runCatching { Json.parseToJsonElement(e.error).jsonObject["error"]?.jsonPrimitive?.content }.getOrNull()
                DeleteAccountOutcome.Failed(reason ?: "HTTP ${e.statusCode}")
            }
        } catch (e: Exception) {
            return DeleteAccountOutcome.Failed(e.message)
        }
        val companyDeleted = runCatching {
            Json.parseToJsonElement(response.body<String>()).jsonObject["company_deleted"]?.jsonPrimitive?.boolean
        }.getOrNull() ?: false
        // The account is gone on the server; a sign-out call would only fail.
        runCatching { auth.clearSession() }
        return DeleteAccountOutcome.Deleted(companyDeleted)
    }

    suspend fun fetchOrganization(): Result<OrganizationResponse> {
        return try {
            val response = SupabaseService.client.functions.invoke("get-my-organization")
            val body = response.body<String>()
            val orgResponse = Json.decodeFromString<OrganizationResponse>(body)
            Result.success(orgResponse)
        } catch (e: Exception) {
            Result.failure(e)
        }
    }
}
