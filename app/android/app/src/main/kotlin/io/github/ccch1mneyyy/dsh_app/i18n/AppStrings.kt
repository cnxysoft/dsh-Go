package io.github.ccch1mneyyy.dsh_app.i18n

import android.content.Context
import android.content.res.Configuration
import androidx.annotation.PluralsRes
import androidx.annotation.StringRes
import io.github.ccch1mneyyy.dsh_app.BuildConfig
import java.util.Locale

/**
 * Native text in the language the app shows (设置 → 语言), not the system's.
 *
 * The Flutter side stores the choice in SharedPreferences as `app_language`
 * (`system` / `zh` / `en`, lib/state/locale_state.dart); here it is
 * `flutter.app_language` in `FlutterSharedPreferences`. `values/` holds
 * English, `values-zh/` Chinese, so "follow the system" is plain resource
 * resolution: any Chinese system language gets Chinese, everything else
 * English, the same rule as AppLocale.resolve in Dart.
 */
object AppStrings {
    /** The app's name as the phone shows it (`android:label` in AndroidManifest.xml), in every
     *  language: notification titles and their fallbacks. */
    val APP_NAME: String = BuildConfig.APP_NAME

    private const val PREFS = "FlutterSharedPreferences"
    private const val KEY = "flutter.app_language"
    private val BRAND_REGEX = Regex("""DSH Go(?!\+)""")

    @Volatile private var cache: Pair<String, Context>? = null

    /** Replaces hardcoded upstream "DSH Go" labels with [appName] (e.g. "DSH Go+" on fork builds). */
    internal fun brand(text: String, appName: String = APP_NAME): String {
        if (appName == "DSH Go" || !text.contains("DSH Go")) return text
        return BRAND_REGEX.replace(text) { appName }
    }

    /** Brands the resource template before formatting so dynamic [args] (e.g. a sibling app name) stay intact. */
    internal fun format(
        locale: Locale,
        template: String,
        args: Array<out Any>,
        appName: String = APP_NAME,
    ): String {
        val branded = brand(template, appName)
        return if (args.isEmpty()) branded else String.format(locale, branded, *args)
    }

    /** `zh`, `en`, or null to follow the system. */
    fun language(ctx: Context): String? =
        (ctx.applicationContext ?: ctx)
            .getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .getString(KEY, null)
            ?.takeIf { it == "zh" || it == "en" }

    /** True when native text comes out in English. */
    fun isEnglish(ctx: Context): Boolean =
        context(ctx).resources.configuration.locales[0].language != "zh"

    /** A context whose resources are in the app language. */
    fun context(ctx: Context): Context {
        val app = ctx.applicationContext ?: ctx
        val lang = language(app) ?: return app
        cache?.let { (l, c) -> if (l == lang) return c }
        val locale = if (lang == "zh") Locale.SIMPLIFIED_CHINESE else Locale.ENGLISH
        val config = Configuration(app.resources.configuration).apply { setLocale(locale) }
        return app.createConfigurationContext(config).also { cache = lang to it }
    }

    fun get(ctx: Context, @StringRes id: Int): String = brand(context(ctx).getString(id))

    fun get(ctx: Context, @StringRes id: Int, vararg args: Any): String {
        val c = context(ctx)
        return format(c.resources.configuration.locales[0], c.getString(id), args)
    }

    /** Resolves [id] using an explicit [localeOverride] ("zh" | "en") when given, else [get]. */
    fun getForLocale(ctx: Context, localeOverride: String?, @StringRes id: Int): String {
        val lang = localeOverride?.takeIf { it == "zh" || it == "en" } ?: return get(ctx, id)
        val app = ctx.applicationContext ?: ctx
        val locale = if (lang == "zh") Locale.SIMPLIFIED_CHINESE else Locale.ENGLISH
        val config = Configuration(app.resources.configuration).apply { setLocale(locale) }
        return brand(app.createConfigurationContext(config).getString(id))
    }

    fun plural(ctx: Context, @PluralsRes id: Int, count: Int, vararg args: Any): String {
        val c = context(ctx)
        return format(c.resources.configuration.locales[0], c.resources.getQuantityString(id, count), args)
    }
}
