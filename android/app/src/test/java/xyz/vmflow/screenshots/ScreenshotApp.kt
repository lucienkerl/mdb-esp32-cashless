package xyz.vmflow.screenshots

import coil.Coil
import coil.ImageLoader
import okhttp3.Interceptor
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import xyz.vmflow.VMflowApp
import xyz.vmflow.data.SupabaseEngineOverride

/**
 * The app as the store screenshots see it: every Supabase call and every
 * product image is answered from the demo fixtures, before anything in the
 * app gets to build a client.
 */
class ScreenshotApp : VMflowApp() {
    override fun onCreate() {
        SupabaseEngineOverride.engine = FixtureEngine.create()
        // Supabase keeps the session through multiplatform-settings, whose
        // App Startup initializer Robolectric does not run.
        Class.forName("com.russhwolf.settings.SettingsInitializer")
            .getMethod("create", android.content.Context::class.java)
            .invoke(Class.forName("com.russhwolf.settings.SettingsInitializer").getDeclaredConstructor().newInstance(), this)
        super.onCreate()
        val images = OkHttpClient.Builder().addInterceptor(Interceptor { chain ->
            val name = chain.request().url.pathSegments.lastOrNull().orEmpty()
            val bytes = FixtureEngine.image(name) ?: ByteArray(0)
            Response.Builder()
                .request(chain.request())
                .protocol(Protocol.HTTP_1_1)
                .code(if (bytes.isEmpty()) 404 else 200)
                .message("fixture")
                .body(bytes.toResponseBody("image/png".toMediaType()))
                .build()
        }).build()
        Coil.setImageLoader(ImageLoader.Builder(this).okHttpClient(images).crossfade(false).build())
    }
}
