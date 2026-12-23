package bshv.mangaloader.app

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.Bundle
import android.view.View
import android.widget.RemoteViews
import java.io.File

data class ContinueWidgetData(
    val hasData: Boolean,
    val slug: String,
    val volume: String,
    val number: String,
    val title: String,
    val chapter: String,
    val coverPath: String,
)

/// SharedPreferences bridge between the Flutter sync service and the widget
/// provider, so the launcher can render after reboot without a running engine.
object ContinueReadingWidgetStore {
    private const val PREFS_NAME = "continue_reading_widget"
    private const val KEY_HAS_DATA = "has_data"
    private const val KEY_SLUG = "slug"
    private const val KEY_VOLUME = "volume"
    private const val KEY_NUMBER = "number"
    private const val KEY_TITLE = "title"
    private const val KEY_CHAPTER = "chapter"
    private const val KEY_COVER_PATH = "cover_path"

    private fun preferences(context: Context): SharedPreferences =
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    fun read(context: Context): ContinueWidgetData {
        val prefs = preferences(context)
        return ContinueWidgetData(
            hasData = prefs.getBoolean(KEY_HAS_DATA, false),
            slug = prefs.getString(KEY_SLUG, "") ?: "",
            volume = prefs.getString(KEY_VOLUME, "") ?: "",
            number = prefs.getString(KEY_NUMBER, "") ?: "",
            title = prefs.getString(KEY_TITLE, "") ?: "",
            chapter = prefs.getString(KEY_CHAPTER, "") ?: "",
            coverPath = prefs.getString(KEY_COVER_PATH, "") ?: "",
        )
    }

    fun save(context: Context, args: Map<*, *>?) {
        val editor = preferences(context).edit()
        editor.putBoolean(KEY_HAS_DATA, args?.get("hasData") as? Boolean ?: false)
        editor.putString(KEY_SLUG, args?.get("slug") as? String ?: "")
        editor.putString(KEY_VOLUME, args?.get("volume") as? String ?: "")
        editor.putString(KEY_NUMBER, args?.get("number") as? String ?: "")
        editor.putString(KEY_TITLE, args?.get("title") as? String ?: "")
        editor.putString(KEY_CHAPTER, args?.get("chapter") as? String ?: "")
        editor.putString(KEY_COVER_PATH, args?.get("coverPath") as? String ?: "")
        editor.apply()
    }

    fun target(context: Context): HashMap<String, String>? {
        val data = read(context)
        if (!data.hasData || data.slug.isEmpty() || data.volume.isEmpty() || data.number.isEmpty()) {
            return null
        }
        val target = HashMap<String, String>()
        target["slug"] = data.slug
        target["volume"] = data.volume
        target["number"] = data.number
        return target
    }
}

class ContinueReadingWidgetProvider : AppWidgetProvider() {
    override fun onUpdate(context: Context, appWidgetManager: AppWidgetManager, appWidgetIds: IntArray) {
        for (appWidgetId in appWidgetIds) {
            appWidgetManager.updateAppWidget(appWidgetId, render(context, appWidgetId))
        }
    }

    override fun onAppWidgetOptionsChanged(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetId: Int,
        newOptions: Bundle,
    ) {
        super.onAppWidgetOptionsChanged(context, appWidgetManager, appWidgetId, newOptions)
        appWidgetManager.updateAppWidget(appWidgetId, render(context, appWidgetId))
    }

    companion object {
        private const val MAX_COVER_EDGE = 480

        fun updateAll(context: Context) {
            val manager = AppWidgetManager.getInstance(context) ?: return
            val ids = manager.getAppWidgetIds(
                ComponentName(context, ContinueReadingWidgetProvider::class.java)
            )
            for (appWidgetId in ids) {
                manager.updateAppWidget(appWidgetId, render(context, appWidgetId))
            }
        }

        private fun render(context: Context, appWidgetId: Int): RemoteViews {
            val views = RemoteViews(context.packageName, R.layout.widget_continue_reading)
            val data = ContinueReadingWidgetStore.read(context)
            val hasData = data.hasData && data.title.isNotEmpty()

            if (hasData) {
                views.setTextViewText(R.id.widget_continue_title, data.title)
                if (data.chapter.isEmpty()) {
                    views.setViewVisibility(R.id.widget_continue_chapter, View.GONE)
                } else {
                    views.setViewVisibility(R.id.widget_continue_chapter, View.VISIBLE)
                    views.setTextViewText(R.id.widget_continue_chapter, data.chapter)
                }
                val bitmap = loadCover(data.coverPath)
                if (bitmap != null) {
                    views.setViewVisibility(R.id.widget_continue_cover, View.VISIBLE)
                    views.setImageViewBitmap(R.id.widget_continue_cover, bitmap)
                    views.setViewVisibility(R.id.widget_continue_placeholder, View.GONE)
                } else {
                    views.setViewVisibility(R.id.widget_continue_cover, View.GONE)
                    views.setViewVisibility(R.id.widget_continue_placeholder, View.VISIBLE)
                }
            } else {
                views.setTextViewText(
                    R.id.widget_continue_title,
                    context.getString(R.string.widget_continue_empty_title)
                )
                views.setTextViewText(
                    R.id.widget_continue_chapter,
                    context.getString(R.string.widget_continue_empty_subtitle)
                )
                views.setViewVisibility(R.id.widget_continue_chapter, View.VISIBLE)
                views.setViewVisibility(R.id.widget_continue_cover, View.GONE)
                views.setViewVisibility(R.id.widget_continue_placeholder, View.VISIBLE)
            }

            val openIntent = Intent(context, MainActivity::class.java).apply {
                action = MainActivity.ACTION_OPEN_CONTINUE_READING
                addFlags(
                    Intent.FLAG_ACTIVITY_NEW_TASK or
                        Intent.FLAG_ACTIVITY_SINGLE_TOP or
                        Intent.FLAG_ACTIVITY_CLEAR_TOP
                )
            }
            val pendingIntent = PendingIntent.getActivity(
                context,
                appWidgetId,
                openIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            views.setOnClickPendingIntent(R.id.widget_continue_root, pendingIntent)
            return views
        }

        private fun loadCover(path: String): Bitmap? {
            if (path.isEmpty()) return null
            val file = File(path)
            if (!file.exists()) return null
            return try {
                val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeFile(path, bounds)
                if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
                var sample = 1
                while (bounds.outWidth / sample > MAX_COVER_EDGE ||
                    bounds.outHeight / sample > MAX_COVER_EDGE
                ) {
                    sample *= 2
                }
                val options = BitmapFactory.Options().apply { inSampleSize = sample }
                BitmapFactory.decodeFile(path, options)
            } catch (_: Exception) {
                null
            }
        }
    }
}
