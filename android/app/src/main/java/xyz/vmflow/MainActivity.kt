package xyz.vmflow

import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.core.splashscreen.SplashScreen.Companion.installSplashScreen
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.isImeVisible
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.adaptive.currentWindowAdaptiveInfo
import androidx.compose.material3.adaptive.navigationsuite.NavigationSuiteScaffold
import androidx.compose.material3.adaptive.navigationsuite.NavigationSuiteScaffoldDefaults
import androidx.compose.material3.adaptive.navigationsuite.NavigationSuiteType
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.navigation.compose.currentBackStackEntryAsState
import androidx.navigation.compose.rememberNavController
import xyz.vmflow.data.AccountGuard
import xyz.vmflow.data.AuthRepository
import xyz.vmflow.data.AuthState
import xyz.vmflow.push.PushNavigator
import xyz.vmflow.push.PushTarget
import xyz.vmflow.ui.navigation.TopLevelDestination
import xyz.vmflow.ui.navigation.navigateToTopLevel
import xyz.vmflow.ui.theme.VMflowTheme
import kotlinx.coroutines.flow.first

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        installSplashScreen()
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        // Not again after a rotation, nor when reopened from the recent apps.
        val fromRecents = intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0
        if (savedInstanceState == null && !fromRecents) openTarget(intent)
        setContent {
            VMflowTheme {
                Surface(
                    modifier = Modifier.fillMaxSize(),
                    color = MaterialTheme.colorScheme.background
                ) {
                    VMflowAppRoot()
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        openTarget(intent)
    }

    /** A tapped notification puts the push's data into the extras. */
    private fun openTarget(intent: Intent) {
        // Extras come from outside; reading broken ones may throw.
        runCatching { PushTarget.from { intent.getStringExtra(it) } }.getOrNull()?.let(PushNavigator::open)
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun VMflowAppRoot() {
    val navController = rememberNavController()
    var startDestination by remember { mutableStateOf<String?>(null) }

    LaunchedEffect(Unit) {
        val authState = AuthRepository.authState.first { it !is AuthState.Loading }
        startDestination = when (authState) {
            is AuthState.Authenticated -> Routes.DASHBOARD
            else -> Routes.LOGIN
        }
    }

    val start = startDestination ?: return

    val backStackEntry by navController.currentBackStackEntryAsState()
    val currentRoute = backStackEntry?.destination?.route
    // The bar is a persistent anchor, not a per-screen detail overlay: it
    // stays visible on every destination except login/register (and while
    // the start destination is still being resolved, i.e. no route yet).
    // Previously this was `TopLevelDestination.fromRoute(route) == null`,
    // which also hid it on `machines/{id}` — the exact same screen kept the
    // bar when reached from the Machines tab (route stays `machines`) but
    // lost it when reached from the Dashboard (route becomes
    // `machines/{id}`), confirmed as the same bug on a device.
    val isAuthRoute = currentRoute == null || currentRoute == Routes.LOGIN || currentRoute == Routes.REGISTER
    val selectedDestination = TopLevelDestination.fromRouteRoot(currentRoute)
    // A chat needs the room above the keyboard more than the tabs.
    val typing = currentRoute == Routes.INBOX && WindowInsets.isImeVisible

    val account by AccountGuard.account.collectAsState()
    val target by PushNavigator.pending.collectAsState()
    LaunchedEffect(target, account, isAuthRoute) {
        val next = target
        if (next == null || account == null || isAuthRoute) return@LaunchedEffect
        when (next) {
            PushTarget.Dashboard -> navController.navigateToTopLevel(TopLevelDestination.DASHBOARD)
            PushTarget.Warehouse -> navController.navigateToTopLevel(TopLevelDestination.WAREHOUSE)
            PushTarget.Deals -> navController.navigate(Routes.DEALS) { launchSingleTop = true }
            is PushTarget.Machine -> navController.navigate(Routes.machineDetail(next.id)) { launchSingleTop = true }
            PushTarget.Inbox, is PushTarget.Conversation ->
                navController.navigate(Routes.INBOX) { launchSingleTop = true }
        }
        PushNavigator.routed(next)
    }
    // Signed out from outside, e.g. the session was revoked: nothing of it stays on screen.
    LaunchedEffect(Unit) {
        AccountGuard.account.first { it != null }
        AccountGuard.account.collect {
            val route = navController.currentDestination?.route
            if (it == null && route != Routes.LOGIN && route != Routes.REGISTER) {
                navController.navigate(Routes.LOGIN) { popUpTo(0) { inclusive = true } }
            }
        }
    }

    // An open chat on a phone hides the tabs, as on iOS and the web (a rail on a wide screen stays).
    val chatOpen by xyz.vmflow.ui.inbox.chat.ChatChrome.open.collectAsState()
    val adaptive = NavigationSuiteScaffoldDefaults.calculateFromAdaptiveInfo(currentWindowAdaptiveInfo())
    NavigationSuiteScaffold(
        layoutType = if (isAuthRoute || typing || (chatOpen && currentRoute == Routes.INBOX && adaptive == NavigationSuiteType.NavigationBar)) {
            NavigationSuiteType.None
        } else {
            adaptive
        },
        navigationSuiteItems = {
            TopLevelDestination.entries.forEach { destination ->
                val selected = destination == selectedDestination
                item(
                    selected = selected,
                    onClick = { navController.navigateToTopLevel(destination) },
                    icon = {
                        Icon(
                            imageVector = if (selected) {
                                destination.selectedIcon
                            } else {
                                destination.unselectedIcon
                            },
                            contentDescription = null,
                        )
                    },
                    label = { Text(stringResource(destination.labelRes)) },
                )
            }
        },
    ) {
        VMflowNavHost(
            navController = navController,
            startDestination = start
        )
    }
}
