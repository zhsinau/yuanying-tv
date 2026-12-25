package com.nuvio.tv.ui.screens.player

/** What the viewer reads while the player has no picture to show yet. */
internal object LtvWaitingText {
    fun format(starting: Boolean, waitedMs: Long): String = when {
        starting && waitedMs < 10_000L -> "正在加载，马上开始播放…"
        starting -> "片源响应较慢，还在加载… 已等 ${waitedMs / 1000} 秒"
        // Short gaps already have the spinner; a text would only flash.
        waitedMs < 1_500L -> ""
        waitedMs < 10_000L -> "正在缓冲…"
        else -> "正在缓冲… 已等 ${waitedMs / 1000} 秒"
    }
}
