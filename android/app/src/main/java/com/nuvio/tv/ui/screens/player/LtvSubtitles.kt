package com.nuvio.tv.ui.screens.player

import android.content.Context
import android.content.SharedPreferences
import android.util.Pair
import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.common.TrackSelectionParameters
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.RendererCapabilities
import androidx.media3.exoplayer.trackselection.DefaultTrackSelector
import androidx.media3.exoplayer.trackselection.ExoTrackSelection

/**
 * Foreign speech starts with Chinese subtitles when the file has them. What the viewer chose for this
 * film or series, another subtitle or none, comes first and is kept for its next episode.
 */
@OptIn(UnstableApi::class)
internal object LtvSubtitles {
    const val OFF = "off"
    /** What the player's own menu sets for "none": only forced subtitles remain. */
    const val NONE_FLAGS = C.SELECTION_FLAG_FORCED.inv()

    private val chineseTag = Regex("^(zh|chi|zho|cmn|yue)([-_].*)?$")
    private val unknownTag = setOf("", "und", "mul", "zxx", "mis", "qaa")
    private val chineseLabel = Regex("[中简簡繁]|双语|雙語|\\bch[st]\\b|\\bzh\\b")
    private val chineseWords = Regex("chinese|mandarin|cantonese|simplified|traditional")
    private val simplified = Regex("简|\\bchs\\b|\\bsc\\b|simplified|hans|[-_](cn|sg)\\b")
    private val traditional = Regex("繁|\\bcht\\b|\\btc\\b|big5|traditional|hant|[-_](tw|hk|mo)\\b|yue")
    private val bilingual = Regex("双语|雙語|[中简簡繁][^ ]{0,2}[英日韩韓法德俄西泰]|[英日韩韓法德俄西泰][中简簡繁]|bilingual|&|\\+")
    private val partial = Regex("强制|強制|forced|评论|評論|导评|commentary|signs")
    private val chineseSpeech = Regex("国语|國語|普通话|粤|粵|中文|国配|台配|chinese|mandarin|cantonese")

    private fun tag(language: String?) = language.orEmpty().trim().lowercase()

    /** Smaller is better; null when this is not a full Chinese subtitle. */
    fun rank(f: Format): Int? {
        val lang = tag(f.language)
        val label = f.label.orEmpty().lowercase()
        val chinese = chineseTag.matches(lang) || chineseLabel.containsMatchIn(label) ||
            lang in unknownTag && chineseWords.containsMatchIn(label)
        if (!chinese || f.selectionFlags and C.SELECTION_FLAG_FORCED != 0 || partial.containsMatchIn(label)) return null
        if (f.roleFlags and C.ROLE_FLAG_COMMENTARY != 0) return null
        val both = "$lang $label"
        val script = when {
            simplified.containsMatchIn(both) -> 0
            traditional.containsMatchIn(both) -> 4
            else -> 2
        }
        // Named Chinese but tagged as another language: often only the name is wrong or only the tag.
        val doubtful = if (lang in unknownTag || chineseTag.matches(lang)) 0 else 6
        return doubtful + script + if (bilingual.containsMatchIn(label)) 1 else 0
    }

    /** The file's own mark decides between equals, then the order in the file. */
    fun best(tracks: List<Format>): Int? = tracks.indices.filter { rank(tracks[it]) != null }
        .minWithOrNull(compareBy({ rank(tracks[it])!! }, { if (tracks[it].selectionFlags and C.SELECTION_FLAG_DEFAULT != 0) 0 else 1 }, { it }))

    /** [foreignWork] says where the work comes from and only counts when the file does not name the language. */
    fun foreignSpeech(audio: String?, audioLabels: List<String?>, foreignWork: Boolean): Boolean {
        val lang = tag(audio)
        if (lang !in unknownTag) return !chineseTag.matches(lang)
        return foreignWork && audioLabels.none { it != null && chineseSpeech.containsMatchIn(it.lowercase()) }
    }

    /** The sound track in use: one picked in the menu is not known to the selection itself yet. */
    fun heard(p: TrackSelectionParameters, selected: String?): String? =
        p.overrides.values.firstOrNull { it.type == C.TRACK_TYPE_AUDIO && it.trackIndices.isNotEmpty() }
            ?.let { it.mediaTrackGroup.getFormat(it.trackIndices[0]).language } ?: selected

    /** Nobody who hears Chinese needs the foreign subtitles a file marks as its default. */
    fun needless(f: Format, heard: String?): Boolean = chineseTag.matches(tag(heard)) &&
        !chineseTag.matches(tag(f.language)) && tag(f.language) !in unknownTag && f.selectionFlags and C.SELECTION_FLAG_FORCED == 0

    /** What to keep of a choice made in the menu; null when nothing about subtitles was chosen. */
    fun choiceOf(p: TrackSelectionParameters): String? {
        val picked = p.overrides.values.firstOrNull { it.type == C.TRACK_TYPE_TEXT }
        if (picked != null) return picked.trackIndices.firstOrNull()?.let { keep(picked.mediaTrackGroup.getFormat(it)) } ?: OFF
        return if (p.ignoredTextSelectionFlags != 0 || C.TRACK_TYPE_TEXT in p.disabledTrackTypes) OFF else null
    }
    fun keep(f: Format) = "track\n${tag(f.language)}\n${f.label.orEmpty()}"

    /** The same subtitle in another file: same name, else for Chinese the same kind. */
    fun again(choice: String?, tracks: List<Format>): Int? {
        if (choice == null || !choice.startsWith("track\n")) return null
        tracks.indexOfFirst { keep(it) == choice }.takeIf { it >= 0 }?.let { return it }
        val (_, lang, label) = choice.split("\n", limit = 3)
        val old = Format.Builder().setLanguage(lang.ifEmpty { null }).setLabel(label.ifEmpty { null }).build()
        val kind = rank(old) ?: return tracks.indexOfFirst { lang !in unknownTag && tag(it.language) == lang }.takeIf { it >= 0 }
        return tracks.indices.firstOrNull { rank(tracks[it]) == kind }
    }

    /** Tells several subtitles of one language apart: [usual] is only the language. */
    fun name(f: Format, usual: String): String {
        val base = when (rank(f)) { 0, 1 -> "简体中文"; 4, 5 -> "繁体中文"; else -> usual }
        val own = f.label.orEmpty().trim()
        return if (own.isEmpty() || own in base) base else if (base in own) own else "$base · $own"
    }

    /** The menu has no way to set its names from outside; without this it only shows the languages. */
    fun nameTracks(controls: android.view.View?) {
        try {
            val field = androidx.media3.ui.PlayerControlView::class.java.declaredFields
                .first { it.type == androidx.media3.ui.TrackNameProvider::class.java }.apply { isAccessible = true }
            val usual = field.get(controls) as androidx.media3.ui.TrackNameProvider
            field.set(controls, androidx.media3.ui.TrackNameProvider { f ->
                if (androidx.media3.common.MimeTypes.getTrackType(f.sampleMimeType) == C.TRACK_TYPE_TEXT) name(f, usual.getTrackName(f))
                else usual.getTrackName(f)
            })
        } catch (e: Exception) { android.util.Log.w("LtvPlayback", "subtitle names unavailable: ${e.javaClass.simpleName}") }
    }

    class Store(private val saved: SharedPreferences, private val work: String?) {
        constructor(context: Context, work: String?) : this(context.getSharedPreferences("ltv-subtitles", Context.MODE_PRIVATE), work)
        fun read(): String? = work?.let { saved.getString(it, null) }
        fun write(choice: String) {
            if (work.isNullOrEmpty() || read() == choice) return
            saved.edit().apply { if (saved.all.size >= 500) clear() }.putString(work, choice).apply()
        }
    }

    /** Chooses with the first selection already: a later change would load the start of the file again. */
    class Selector(context: Context, private val foreignWork: Boolean, private val chosen: () -> String?,
                   private val report: (String) -> Unit = {}) : DefaultTrackSelector(context) {
        override fun selectTextTrack(mapped: MappedTrackInfo, supports: Array<Array<IntArray>>, params: Parameters,
                                     selectedAudioLanguage: String?): Pair<ExoTrackSelection.Definition, Int>? {
            val choice = chosen()
            val heard = heard(params, selectedAudioLanguage)
            if (params.ignoredTextSelectionFlags == 0 && choice != OFF) {
                val found = ArrayList<Triple<Int, Int, Int>>()
                val formats = ArrayList<Format>()
                val speech = ArrayList<String?>()
                for (r in 0 until mapped.rendererCount) {
                    val groups = mapped.getTrackGroups(r)
                    for (g in 0 until groups.length) for (t in 0 until groups[g].length) when (mapped.getRendererType(r)) {
                        C.TRACK_TYPE_TEXT -> if (RendererCapabilities.getFormatSupport(supports[r][g][t]) == C.FORMAT_HANDLED) {
                            found += Triple(r, g, t); formats += groups[g].getFormat(t)
                        }
                        C.TRACK_TYPE_AUDIO -> speech += groups[g].getFormat(t).label
                    }
                }
                val pick = again(choice, formats) ?: if (foreignSpeech(heard, speech, foreignWork)) best(formats) else null
                if (pick != null) {
                    val (r, g, t) = found[pick]
                    report("lang=${formats[pick].language} label=${formats[pick].label} audio=$heard chosen=${choice != null} of=${formats.size}")
                    return Pair(ExoTrackSelection.Definition(mapped.getTrackGroups(r)[g], t), r)
                }
            }
            val usual = super.selectTextTrack(mapped, supports, params, selectedAudioLanguage)
            val first = usual?.first?.let { it.group.getFormat(it.tracks[0]) }
            return if (choice == null && first != null && needless(first, heard)) null else usual
        }
    }
}
