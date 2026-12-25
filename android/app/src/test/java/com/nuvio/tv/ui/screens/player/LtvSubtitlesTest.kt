package com.nuvio.tv.ui.screens.player

import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.common.TrackGroup
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.TrackSelectionParameters
import org.junit.Assert.*
import org.junit.Test

class LtvSubtitlesTest {
    private fun sub(lang: String?, label: String? = null, flags: Int = 0, roles: Int = 0) = Format.Builder()
        .setSampleMimeType("application/x-subrip").setLanguage(lang).setLabel(label).setSelectionFlags(flags).setRoleFlags(roles).build()
    private fun best(vararg f: Format) = LtvSubtitles.best(f.toList())?.let { f[it].label ?: f[it].language }

    @Test fun simplifiedComesFirstThenBilingualThenPlainThenTraditional() {
        val s = sub("chi", "简体中文"); val b = sub("chi", "简英双语"); val p = sub("chi", "中文"); val t = sub("chi", "繁體中文"); val tb = sub("chi", "繁英雙語")
        assertEquals("简体中文", best(sub("eng", "English"), tb, t, p, b, s))
        assertEquals("简英双语", best(tb, t, p, b))
        assertEquals("中文", best(tb, t, p))
        assertEquals("繁體中文", best(tb, t))
        assertEquals("繁英雙語", best(tb))
        assertNull(best(sub("eng", "English"), sub("jpn", "日本語"), sub(null, null)))
    }
    @Test fun tagsAloneAreEnough() {
        assertEquals("zh-hans", best(sub("zh-Hant"), sub("en"), sub("zh-Hans")))
        assertEquals("Chinese (Simplified)", best(sub("zh", "Chinese (Traditional)"), sub("zh", "Chinese (Simplified)")))
        assertEquals("CHS", best(sub(null, "ENG"), sub(null, "CHT"), sub(null, "CHS")))
        assertEquals("Chinese", best(sub("und", "Chinese"), sub("en", "SDH")))
        assertEquals(0, LtvSubtitles.rank(sub("zh-CN")))
        assertEquals(4, LtvSubtitles.rank(sub("zh-TW")))
    }
    @Test fun theMenuTellsThemApart() {
        assertEquals("简体中文 · chs", LtvSubtitles.name(sub("zh", "chs"), "中文"))
        assertEquals("繁体中文", LtvSubtitles.name(sub("zh-TW"), "中文"))
        assertEquals("中文", LtvSubtitles.name(sub("zh"), "中文"))
        assertEquals("英语 · SDH", LtvSubtitles.name(sub("en", "SDH"), "英语"))
        assertEquals("简体中文 特效", LtvSubtitles.name(sub("zh", "简体中文 特效"), "中文"))
    }
    @Test fun aNameThatContradictsTheTagComesLast() {
        val english = sub("eng", "中文特效", C.SELECTION_FLAG_DEFAULT); val both = sub(null, "中英特效（kkyy）")
        assertEquals("中英特效（kkyy）", best(english, both))
        assertEquals("中文特效", best(english))
        assertEquals("繁體", best(english, sub("chi", "繁體")))
    }
    @Test fun chineseSpeechNeedsNoForeignSubtitles() {
        assertTrue(LtvSubtitles.needless(sub("eng", "English", C.SELECTION_FLAG_DEFAULT), "zh"))
        assertTrue("whatever its name says", LtvSubtitles.needless(sub("eng", "中文特效", C.SELECTION_FLAG_DEFAULT), "zh"))
        assertFalse("signs stay", LtvSubtitles.needless(sub("eng", null, C.SELECTION_FLAG_FORCED), "zh"))
        assertFalse(LtvSubtitles.needless(sub("chi", "简体", C.SELECTION_FLAG_DEFAULT), "zh"))
        assertFalse("not named: left as it is", LtvSubtitles.needless(sub(null, null, C.SELECTION_FLAG_DEFAULT), "zh"))
        assertFalse(LtvSubtitles.needless(sub("eng", "English", C.SELECTION_FLAG_DEFAULT), "en"))
        assertFalse(LtvSubtitles.needless(sub("eng", "English", C.SELECTION_FLAG_DEFAULT), null))
    }
    @Test fun signsAndCommentaryAreNotSubtitlesToFollow() {
        assertNull(best(sub("chi", "简体", C.SELECTION_FLAG_FORCED), sub("chi", "简体 强制"), sub("chi", "导演评论 中文"), sub("chi", null, 0, C.ROLE_FLAG_COMMENTARY)))
    }
    @Test fun theFilesOwnMarkDecidesBetweenEquals() {
        val list = listOf(sub("chi", "简体 A"), sub("chi", "简体 B", C.SELECTION_FLAG_DEFAULT))
        assertEquals(1, LtvSubtitles.best(list))
        assertEquals(1, LtvSubtitles.best(listOf(sub("eng", "English", C.SELECTION_FLAG_DEFAULT), sub("chi"))))
    }
    @Test fun onlyForeignSpeech() {
        assertTrue(LtvSubtitles.foreignSpeech("en", listOf(null), false))
        assertTrue(LtvSubtitles.foreignSpeech("ja", listOf(null), false))
        for (own in listOf("zh", "chi", "cmn", "yue", "zh-cmn", "zh-yue")) assertFalse(own, LtvSubtitles.foreignSpeech(own, listOf(null), true))
        // The file does not say: the country does, unless a sound track is named Chinese.
        assertTrue(LtvSubtitles.foreignSpeech(null, listOf(null), true))
        assertFalse(LtvSubtitles.foreignSpeech("und", listOf(null), false))
        assertFalse(LtvSubtitles.foreignSpeech(null, listOf("国语"), true))
    }
    @Test fun aSoundTrackChosenByHandCounts() {
        val sound = TrackGroup(Format.Builder().setSampleMimeType("audio/ac3").setLanguage("en").build())
        val p = TrackSelectionParameters.Builder().setOverrideForType(TrackSelectionOverride(sound, 0)).build()
        assertEquals("en", LtvSubtitles.heard(p, "zh"))
        assertNull("sound is no subtitle choice", LtvSubtitles.choiceOf(p))
        assertEquals("zh", LtvSubtitles.heard(TrackSelectionParameters.Builder().build(), "zh"))
    }
    @Test fun theViewersChoiceIsRecognisedAndFoundAgain() {
        val none = TrackSelectionParameters.Builder().setIgnoredTextSelectionFlags(LtvSubtitles.NONE_FLAGS).build()
        assertEquals(-3, LtvSubtitles.NONE_FLAGS)
        assertEquals(LtvSubtitles.OFF, LtvSubtitles.choiceOf(none))
        assertNull(LtvSubtitles.choiceOf(TrackSelectionParameters.Builder().build()))
        val group = TrackGroup(sub("chi", "繁體中文"))
        val picked = none.buildUpon().setOverrideForType(TrackSelectionOverride(group, 0)).build()
        val choice = LtvSubtitles.choiceOf(picked)!!
        assertEquals(1, LtvSubtitles.again(choice, listOf(sub("chi", "简体中文"), sub("chi", "繁體中文"))))
        assertEquals("the next episode names it otherwise", 1, LtvSubtitles.again(choice, listOf(sub("chi", "简体"), sub("zh-TW", "CHT"))))
        assertNull(LtvSubtitles.again(choice, listOf(sub("eng", "English"))))
        val english = LtvSubtitles.keep(sub("eng", "English"))
        assertEquals(1, LtvSubtitles.again(english, listOf(sub("chi", "简体"), sub("eng", "SDH"))))
        assertNull(LtvSubtitles.again(LtvSubtitles.OFF, listOf(sub("chi", "简体"))))
    }
}
