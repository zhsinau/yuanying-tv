package com.nuvio.tv.ui.screens.player

/** Bounded Profile-5 header recognition, not a general Dolby Vision decoder.
 * Header/CRC rules: quietvoid/dovi_tool (MIT, see assets/ltv-dovi-notice.txt).
 * DV level and compatibility ID are deliberately not invented from the RPU header.
 */
internal object LtvDv5Rpu {
    const val MAX_NAL_BYTES = 4096
    fun validate(nal: ByteArray): Boolean = runCatching {
        require(nal.size in 25..MAX_NAL_BYTES)
        require(nal[0].toInt() and 255 == 0x7c && nal[1].toInt() and 255 == 1)
        val out = ByteArray(nal.size - 2); var used = 0; var zeros = 0
        for (i in 2 until nal.size) {
            val b = nal[i].toInt() and 255
            if (zeros >= 2 && b == 3) {
                require(i + 1 < nal.size && (nal[i+1].toInt() and 255) <= 3)
                zeros = 0; continue
            }
            out[used++] = nal[i]; zeros = if(b == 0) zeros+1 else 0
        }
        while(used > 0 && out[used-1].toInt() == 0) used--
        require(used >= 25 && out[0].toInt() == 25 && out[used-1].toInt() and 255 == 128)
        val crcAt = used-5
        var crc = -1
        for(i in 1 until crcAt) {
            crc = crc xor ((out[i].toInt() and 255) shl 24)
            repeat(8) { crc = if(crc < 0) (crc shl 1) xor 0x04c11db7 else crc shl 1 }
        }
        var recorded = 0
        for(i in crcAt until crcAt+4) recorded = (recorded shl 8) or (out[i].toInt() and 255)
        require(crc == recorded)
        val bits = Bits(out, crcAt)
        require(bits.read(6) == 2 && bits.read(11) == 18)
        require(bits.read(4) == 0 && bits.read(4) == 0 && bits.read(1) == 1)
        bits.read(1) // chroma_resampling_explicit_filter_flag
        require(bits.read(2) == 0 && bits.ue() <= 23)
        bits.read(2) // vdr_rpu_normalized_idc
        require(bits.read(1) == 1) // Profile 5: full-range proprietary base layer.
        require(bits.ue() == 2 && bits.ue() == 2 && bits.ue() in 0..6)
        bits.read(1)
        require(bits.read(3) == 0 && bits.read(1) == 0 && bits.read(1) == 1)
        require(bits.read(1) == 1 && bits.read(1) == 0) // independent DM metadata, not an unresolvable previous RPU.
    }.isSuccess

    private class Bits(private val data: ByteArray, private val end: Int) {
        private var at = 8 // skip RPU prefix 0x19
        fun read(n: Int): Int {
            require(n in 0..30 && at+n <= end*8)
            var value = 0
            repeat(n) { value = (value shl 1) or ((data[at/8].toInt() ushr (7-at%8)) and 1); at++ }
            return value
        }
        fun ue(): Int {
            var zeros = 0
            while(read(1) == 0) { zeros++; require(zeros <= 23) }
            return (1 shl zeros)-1+read(zeros)
        }
    }

    /** Annex-B stream emitted by MatroskaExtractor, retaining only one bounded type-62 NAL. */
    class Scan {
        private var zeros = 0
        private var nalHeader = -1
        private var size = 0
        private var rpu: ByteArray? = null
        private var seenStart = false
        private var scanned = 0
        private var exhausted = false
        var found = false; private set
        var invalid = false; private set
        fun accept(b: Int) {
            if(exhausted) return
            if(++scanned > 4*1024*1024) { invalid = invalid || rpu != null; exhausted=true; return }
            if (b == 0) { zeros++; return }
            if (b == 1 && zeros >= 2) { finishNal(); seenStart=true; zeros=0; return }
            repeat(zeros.coerceAtMost(MAX_NAL_BYTES+1)) { payload(0) }
            zeros=0; payload(b)
        }
        private fun payload(b: Int) {
            if (!seenStart) return
            if(nalHeader == -1) {
                nalHeader=b
                if((b ushr 1) and 63 == 62) { rpu=ByteArray(MAX_NAL_BYTES); rpu!![0]=b.toByte(); size=1 }
                return
            }
            rpu?.let { if(size < it.size) it[size++]=b.toByte() else invalid=true }
        }
        private fun finishNal() {
            rpu?.let { if(validate(it.copyOf(size))) found=true else invalid=true }
            nalHeader=-1; size=0; rpu=null
        }
        fun finish() { // Pending zeros belong to trailing_zero_8bits, not the RPU payload.
            finishNal(); zeros=0
        }
    }
}
