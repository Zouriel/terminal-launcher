package com.zouriel.terminal_launcher

import android.content.Context
import android.graphics.Paint
import android.graphics.Typeface
import android.os.Build
import android.text.Spannable
import android.text.SpannableString
import android.text.Spanned
import android.text.TextPaint
import android.text.style.LineHeightSpan
import android.text.style.MetricAffectingSpan
import android.widget.TextView
import kotlin.math.roundToInt

/** A font's regular and bold faces. */
data class FontFace(val regular: Typeface, val bold: Typeface) {
    fun of(bold: Boolean) = if (bold) this.bold else regular
}

/**
 * The launcher's fonts for the cards drawn over other apps, loaded from the
 * Flutter assets in the APK so they are the very files home draws with:
 * [code] is home's `uiText.code` (JetBrains Mono, from zouriel_ui), [body] is
 * `uiText.body` (the font picked in settings, JetBrains Mono by default).
 */
object LauncherFonts {
    private const val UI = "flutter_assets/packages/zouriel_ui/fonts/"
    private const val APP = "flutter_assets/assets/fonts/"
    private val cache = HashMap<String, Typeface>()

    /** Settings.font to its asset files (regular, bold or null when the font has no bold file). */
    fun assets(font: String): Pair<String, String?> = when (font) {
        "space" -> APP + "SpaceMono-Regular.ttf" to null
        "plex" -> APP + "IBMPlexMono-Regular.ttf" to null
        "fira" -> APP + "FiraCode-Regular.ttf" to null
        "vt323" -> APP + "VT323-Regular.ttf" to null
        else -> UI + "JetBrainsMono-Regular.ttf" to UI + "JetBrainsMono-Bold.ttf"
    }

    private fun load(context: Context, path: String): Typeface? = synchronized(cache) {
        cache[path] ?: try {
            Typeface.createFromAsset(context.applicationContext.assets, path).also { cache[path] = it }
        } catch (_: Throwable) {
            null
        }
    }

    private fun face(context: Context, font: String): FontFace {
        val (regularPath, boldPath) = assets(font)
        val regular = load(context, regularPath) ?: return FontFace(Typeface.MONOSPACE, Typeface.create(Typeface.MONOSPACE, Typeface.BOLD))
        // No bold file: emboldened, as Flutter does for a family without one.
        val bold = boldPath?.let { load(context, it) } ?: Typeface.create(regular, Typeface.BOLD)
        return FontFace(regular, bold)
    }

    /** Home's `uiText.code`: always JetBrains Mono. */
    fun code(context: Context): FontFace = face(context, "jetbrains")

    /** Home's `uiText.body`: the launcher font from settings. */
    fun body(context: Context): FontFace = face(context, LauncherPrefs.overlayFont(context))
}

/** A run in another face (and optionally slanted, or scaled), as Flutter's per-span TextStyle. */
class FontSpan(private val face: Typeface, private val italic: Boolean = false, private val scale: Float = 1f) : MetricAffectingSpan() {
    override fun updateDrawState(tp: TextPaint) = apply(tp)
    override fun updateMeasureState(tp: TextPaint) = apply(tp)
    private fun apply(tp: TextPaint) {
        tp.typeface = face
        if (italic) tp.textSkewX = -0.25f
        if (scale != 1f) tp.textSize *= scale
    }
}

/**
 * Flutter's `height`: every line, the first and last too, is [multiple] times
 * the font size tall, the extra shared above and below as the font's ascent
 * and descent are (Flutter's default text height behaviour).
 */
class FlutterLineHeight(private val px: () -> Int) : LineHeightSpan {
    override fun chooseHeight(text: CharSequence, start: Int, end: Int, spanstartv: Int, lineHeight: Int, fm: Paint.FontMetricsInt) {
        val h = fm.descent - fm.ascent
        if (h <= 0) return
        val extra = px() - h
        val up = (extra * (-fm.ascent).toFloat() / h).roundToInt()
        fm.ascent -= up
        fm.descent += extra - up
        fm.top = fm.ascent
        fm.bottom = fm.descent
    }
}

/** A TextView whose lines are [heightMultiple] times its text size tall, as Flutter's `TextStyle.height`. */
class FlutterTextView(context: Context) : TextView(context) {
    var heightMultiple: Float? = null
        set(value) {
            field = value
            setText(text, bufferType)
        }
    private var bufferType = BufferType.NORMAL

    init {
        includeFontPadding = false
    }

    override fun setText(text: CharSequence?, type: BufferType?) {
        // Called from TextView's constructor too, before this class is set up.
        val m = heightMultiple
        if (type != null) bufferType = type
        if (m == null || text == null) return super.setText(text, type)
        val s = text as? Spannable ?: SpannableString(text)
        s.getSpans(0, s.length, FlutterLineHeight::class.java).forEach { s.removeSpan(it) }
        s.setSpan(FlutterLineHeight { (textSize * m).roundToInt() }, 0, s.length, Spanned.SPAN_INCLUSIVE_INCLUSIVE)
        super.setText(s, type)
    }
}

/** Flutter's `height` on a [FlutterTextView]; on another TextView the spacing between lines only. */
fun TextView.lineHeightOf(multiple: Float) {
    includeFontPadding = false
    if (this is FlutterTextView) {
        heightMultiple = multiple
        return
    }
    val px = (textSize * multiple).roundToInt()
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
        lineHeight = px
    } else {
        setLineSpacing((px - paint.getFontMetricsInt(null)).toFloat(), 1f)
    }
}
