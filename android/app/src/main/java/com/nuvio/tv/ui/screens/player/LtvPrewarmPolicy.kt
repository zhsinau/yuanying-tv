package com.nuvio.tv.ui.screens.player

/** Launcher supplies no prewarm bytes; never adopt another selection's bootstrap store. */
internal object LtvPrewarmPolicy {
    fun canReuse(url: String, resolvedUrl: String = url): Boolean = false
}
