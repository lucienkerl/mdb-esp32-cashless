package xyz.vmflow.screenshots

import android.graphics.Bitmap
import android.graphics.Canvas
import androidx.annotation.StringRes
import androidx.compose.ui.test.hasScrollToNodeAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import kotlinx.coroutines.runBlocking
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.RuleChain
import org.junit.rules.TestRule
import org.junit.runner.Description
import org.junit.runner.RunWith
import org.junit.runners.model.Statement
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import xyz.vmflow.MainActivity
import xyz.vmflow.R
import xyz.vmflow.data.AuthRepository
import java.io.File

/** Signs the demo user in against the fixtures before the activity starts. */
private class SignIn : TestRule {
    override fun apply(base: Statement, description: Description) = object : Statement() {
        override fun evaluate() {
            assumeTrue("store screenshots run only with -Pscreenshots", System.getProperty("vmflow.screenshots") == "true")
            runBlocking { AuthRepository.signIn("demo@vmflow.app", "fixture").getOrThrow() }
            base.evaluate()
        }
    }
}

/**
 * Google Play phone screenshots, rendered from the real app under
 * Robolectric with demo data (see [FixtureEngine]). 360 × 720 dp at xxhdpi
 * gives 1080 × 2160 px, the 2:1 limit Play accepts for phones.
 *
 *   ./gradlew :app:testDebugUnitTest --tests '*StoreScreenshots*' -Pscreenshots
 *
 * writes fastlane/metadata/android/<locale>/images/phoneScreenshots/<name>.png.
 */
@RunWith(RobolectricTestRunner::class)
@Config(application = ScreenshotApp::class, sdk = [35])
@GraphicsMode(GraphicsMode.Mode.NATIVE)
abstract class StoreScreenshotsBase(private val locale: String) {
    private val compose = createAndroidComposeRule<MainActivity>()

    @get:Rule
    val rules: RuleChain = RuleChain.outerRule(SignIn()).around(compose)

    private fun settle(seconds: Int = 3) {
        repeat(seconds * 10) {
            compose.mainClock.advanceTimeBy(100)
            Thread.sleep(100)
        }
        compose.waitForIdle()
    }

    private fun shot(name: String) {
        settle()
        val dir = File(System.getProperty("vmflow.screenshots.dir"), "$locale/images/phoneScreenshots").apply { mkdirs() }
        // Drawn in software rather than captureToImage(), which waits for a
        // hardware PixelCopy that Robolectric never delivers.
        val view = compose.activity.window.decorView
        val bitmap = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
        compose.runOnUiThread { view.draw(Canvas(bitmap)) }
        File(dir, "$name.png").outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
        println("Wrote ${File(dir, "$name.png")} ${bitmap.width}x${bitmap.height}")
    }

    private fun tap(@StringRes label: Int) {
        compose.onAllNodesWithText(compose.activity.getString(label))[0].performClick()
    }

    /** Waits for [text] on screen: data arrives over several requests. */
    private fun await(text: String) {
        runCatching {
            compose.waitUntil(timeoutMillis = 30_000) {
                compose.onAllNodesWithText(text, substring = true).fetchSemanticsNodes().isNotEmpty()
            }
        }.onFailure { System.err.println("SCREENSHOT never saw '$text'") }
    }

    @Test
    fun capture() {
        shot("1_dashboard")
        tap(R.string.nav_machines)
        await("Automat Hauptbahnhof")
        shot("2_machines")
        // The list is lazy: the card has to be scrolled into view to exist.
        compose.onAllNodes(hasScrollToNodeAction())[0].performScrollToNode(hasText("Snackomat West"))
        compose.onAllNodesWithText("Snackomat West")[0].performClick()
        await("Firmware")
        tap(R.string.machine_detail_tab_trays)
        await("Cola Zero")
        shot("3_machine")
        tap(R.string.nav_refill)
        // The tour opens on the product review; past it is the packing list.
        await(compose.activity.getString(R.string.refill_review_skip_all))
        tap(R.string.refill_review_skip_all)
        settle(1)
        val next = compose.activity.getString(R.string.refill_review_continue)
        if (compose.onAllNodesWithText(next).fetchSemanticsNodes().isNotEmpty()) tap(R.string.refill_review_continue)
        await("Chips Paprika")
        shot("4_refill")
        tap(R.string.nav_warehouse)
        shot("5_warehouse")
        tap(R.string.nav_products)
        shot("6_products")
    }
}

@Config(qualifiers = "de-rDE-w360dp-h720dp-xxhdpi")
class StoreScreenshotsDe : StoreScreenshotsBase("de-DE")

@Config(qualifiers = "en-rUS-w360dp-h720dp-xxhdpi")
class StoreScreenshotsEn : StoreScreenshotsBase("en-US")
