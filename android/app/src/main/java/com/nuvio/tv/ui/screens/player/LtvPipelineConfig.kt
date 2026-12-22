package com.nuvio.tv.ui.screens.player

/** Live bounds for the existing session scheduler, not a separate download owner. */
internal class LtvPipelineConfig(
    val fileLength: Long,
    val parallelism: () -> Int,
    val horizonChunks: () -> Int,
    val budgetBytes: () -> Long,
    val onReservedBytes: (Long) -> Unit = {},
    val reclaimForPressure: () -> Boolean = { true },
    val reclaimReason: () -> String = { "memory_pressure" }
)
