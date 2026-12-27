package xyz.vmflow.screenshots

import io.ktor.client.engine.mock.MockEngine
import io.ktor.client.engine.mock.MockRequestHandleScope
import io.ktor.client.engine.mock.respond
import io.ktor.client.request.HttpRequestData
import io.ktor.client.request.HttpResponseData
import io.ktor.http.HttpHeaders
import io.ktor.http.HttpMethod
import io.ktor.http.HttpStatusCode
import io.ktor.http.headersOf
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import java.io.File
import java.time.Instant
import java.time.temporal.ChronoUnit

/**
 * Answers every request the app makes from the demo fixtures — the Android
 * port of iOS's `FixtureURLProtocol`, and it reads the very same files
 * (`ios/VMflow/Fixtures`), so both stores show the same demo company.
 * `app/src/test/fixtures` holds Android-only additions and wins on a name
 * clash.
 *
 * Routing, first match wins:
 *  1. auth token / user and `get-my-organization`
 *  2. `GET /rest/v1/<table>` → `<table>.json`, filtered by `eq`/`neq`/`is`/`in`/`or`
 *  3. any other PostgREST read, every write and every RPC → `[]`
 *  4. product images → the PNG of that name, else the placeholder
 *  5. everything else → 404
 *
 * `__NOW__`, `__NOW-2H__`, `__NOW-3D__`, `__NOW-15M__` in a fixture become a
 * timestamp relative to the moment of the request, so "today" is never empty.
 */
object FixtureEngine {
    private val dirs: List<File> = listOfNotNull(
        System.getProperty("vmflow.fixtures.android.dir"),
        System.getProperty("vmflow.fixtures.dir"),
    ).map(::File)

    private val json = Json { ignoreUnknownKeys = true }

    fun create(): MockEngine = MockEngine { request -> route(request) }

    /** Raw bytes of a fixture file, for the image loader as well. */
    fun file(name: String): ByteArray? = dirs.map { File(it, name) }.firstOrNull { it.isFile }?.readBytes()

    fun image(name: String): ByteArray? = file(name) ?: file("product-placeholder.png")

    private fun MockRequestHandleScope.route(request: HttpRequestData): HttpResponseData {
        val path = request.url.encodedPath
        val method = request.method
        if (System.getProperty("vmflow.fixtures.log") == "true") System.err.println("FIXTURE ${method.value} ${request.url.encodedPathAndQuery}")

        when {
            method == HttpMethod.Post && path == "/auth/v1/token" -> return jsonFile("auth_token")
            method == HttpMethod.Get && path == "/auth/v1/user" -> return jsonFile("auth_user")
            path == "/functions/v1/get-my-organization" -> return jsonFile("organization")
        }

        if (path.startsWith(REST)) {
            val resource = path.removePrefix(REST)
            if (resource.startsWith("rpc/") || method != HttpMethod.Get && method != HttpMethod.Head) {
                return rows(emptyList())
            }
            val table = loadTable(resource) ?: return rows(emptyList())
            // Paging matters: the app keeps asking for the next page until one comes back short.
            val offset = request.url.parameters["offset"]?.toIntOrNull() ?: 0
            val limit = request.url.parameters["limit"]?.toIntOrNull() ?: Int.MAX_VALUE
            val filtered = applyFilters(table, request).drop(offset).take(limit)
            if (request.headers[HttpHeaders.Accept] == "application/vnd.pgrst.object+json") {
                val first = filtered.firstOrNull()
                    ?: return respond("{}", HttpStatusCode.NotAcceptable, jsonHeaders())
                return respond(first.toString(), HttpStatusCode.OK, jsonHeaders())
            }
            return rows(filtered)
        }

        if (path.startsWith(STORAGE)) {
            val bytes = image(path.removePrefix(STORAGE).substringAfterLast('/'))
                ?: return respond("", HttpStatusCode.NotFound)
            return respond(bytes, HttpStatusCode.OK, headersOf(HttpHeaders.ContentType, "image/png"))
        }

        // The chat inbox, presence and the like: nothing to show on the store screenshots.
        if (path.startsWith("/functions/v1/")) return respond("{}", HttpStatusCode.OK, jsonHeaders())

        System.err.println("FixtureEngine MISS ${method.value} $path")
        return respond("""{"message":"fixture not found: $path"}""", HttpStatusCode.NotFound, jsonHeaders())
    }

    private fun MockRequestHandleScope.jsonFile(name: String): HttpResponseData {
        val text = file("$name.json")?.let { substituteNow(String(it)) }
            ?: return respond("{}", HttpStatusCode.NotFound, jsonHeaders())
        return respond(text, HttpStatusCode.OK, jsonHeaders())
    }

    private fun MockRequestHandleScope.rows(rows: List<JsonObject>): HttpResponseData {
        val range = if (rows.isEmpty()) "*/0" else "0-${rows.size - 1}/${rows.size}"
        return respond(
            JsonArray(rows).toString(),
            HttpStatusCode.OK,
            headersOf(
                HttpHeaders.ContentType to listOf("application/json"),
                HttpHeaders.ContentRange to listOf(range),
            ),
        )
    }

    private fun jsonHeaders() = headersOf(HttpHeaders.ContentType, "application/json")

    private fun loadTable(name: String): List<JsonObject>? {
        if (name.startsWith("whatsapp_")) return null
        val text = file("$name.json")?.let { substituteNow(String(it)) } ?: return null
        return (json.parseToJsonElement(text) as? JsonArray)?.map { enrich(it.jsonObject) }
    }

    /**
     * iOS's fixtures embed only the columns iOS selects (`products: {name,
     * image_path}`); Android's models also want the id and the rest. Fill an
     * embedded row up from its own table, keeping what the fixture set.
     */
    private val embeds = listOf(
        Triple("products", "product_id", "products"),
        Triple("warehouses", "warehouse_id", "warehouses"),
    )

    private fun enrich(row: JsonObject): JsonObject {
        var result = row
        for ((key, fk, table) in embeds) {
            val nested = row[key] as? JsonObject ?: continue
            val id = stringify(row[fk]) ?: continue
            val full = rawTable(table)?.firstOrNull { stringify(it["id"]) == id } ?: continue
            result = JsonObject(result + (key to JsonObject(full + nested)))
        }
        return result
    }

    private fun rawTable(name: String): List<JsonObject>? =
        file("$name.json")?.let { substituteNow(String(it)) }
            ?.let { (json.parseToJsonElement(it) as? JsonArray)?.map { row -> row.jsonObject } }

    private val nowToken = Regex("__NOW(?:-(\\d+)([MHD]))?__")

    internal fun substituteNow(text: String, now: Instant = Instant.now()): String =
        nowToken.replace(text) { m ->
            val amount = m.groupValues[1].toLongOrNull() ?: 0
            val unit = when (m.groupValues[2]) {
                "D" -> ChronoUnit.DAYS
                "H" -> ChronoUnit.HOURS
                "M" -> ChronoUnit.MINUTES
                else -> ChronoUnit.SECONDS
            }
            now.minus(amount, unit).truncatedTo(ChronoUnit.MILLIS).toString()
        }

    private val ignored = setOf("select", "order", "limit", "offset", "columns", "on_conflict")

    private fun applyFilters(rows: List<JsonObject>, request: HttpRequestData): List<JsonObject> {
        var result = rows
        request.url.parameters.forEach { name, values ->
            if (name in ignored || name.contains('.')) return@forEach
            values.forEach { value ->
                result = if (name == "or") {
                    val conditions = value.removePrefix("(").removeSuffix(")").split(',')
                    result.filter { row -> conditions.any { matchesCondition(row, it) } }
                } else {
                    result.filter { matches(it, name, value) }
                }
            }
        }
        return result
    }

    private fun matchesCondition(row: JsonObject, condition: String): Boolean {
        val parts = condition.split('.', limit = 3)
        if (parts.size != 3) return false
        return matches(row, parts[0], "${parts[1]}.${parts[2]}")
    }

    /** `opValue` is `op.value`, e.g. `eq.false`, `in.(a,b)`, `is.null`, `gte.2026-12-27T00:00:00Z`. */
    private fun matches(row: JsonObject, column: String, opValue: String): Boolean {
        if ('.' !in opValue) return true
        val op = opValue.substringBefore('.')
        val value = opValue.substringAfter('.')
        val cell = stringify(row[column])
        return when (op) {
            "eq" -> cell == value
            "neq" -> cell != value
            "is" -> if (value == "null") cell == null else cell != null
            "in" -> cell != null && cell in value.removePrefix("(").removeSuffix(")").split(',').map { it.trim('"') }
            "gt", "gte", "lt", "lte" -> {
                val c = compare(cell ?: return false, value) ?: return true
                when (op) {
                    "gt" -> c > 0
                    "gte" -> c >= 0
                    "lt" -> c < 0
                    else -> c <= 0
                }
            }
            else -> true
        }
    }

    /** Numbers as numbers, timestamps as instants; null when neither fits. */
    private fun compare(a: String, b: String): Int? {
        val x = a.toDoubleOrNull()
        val y = b.toDoubleOrNull()
        if (x != null && y != null) return x.compareTo(y)
        val i = instant(a) ?: return null
        val j = instant(b) ?: return null
        return i.compareTo(j)
    }

    private fun instant(text: String): Instant? =
        runCatching { java.time.OffsetDateTime.parse(text).toInstant() }.getOrNull()
            ?: runCatching { java.time.LocalDate.parse(text).atStartOfDay(java.time.ZoneOffset.UTC).toInstant() }.getOrNull()

    private fun stringify(element: JsonElement?): String? = when (element) {
        null, JsonNull -> null
        is JsonPrimitive -> element.content
        else -> element.toString()
    }

    private const val REST = "/rest/v1/"
    private const val STORAGE = "/storage/v1/object/public/product-images/"
}
