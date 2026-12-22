// Not part of OkHttp: added in 2026 for this app, under the Apache License 2.0.
package okhttp3

/** Session-scoped, bounded acquisition preference. No sockets or application callbacks under this lock. */
class RangeConnectionGate(
  private val yieldNanos: Long = 8_000_000_000L,
  private val clock: () -> Long = System::nanoTime,
  private val maxConnecting: Int = 24,
  val acquisitionTimeoutNanos: Long = 30_000_000_000L,
) {
  class Ticket(val gate: RangeConnectionGate, val task: Long, val chunk: Long)
  private val raceCancelled = linkedMapOf<String, Boolean>()
  @Synchronized fun raceCancelled(ticket: Ticket, address: String) {
    if(raceCancelled.size >= 128) raceCancelled.remove(raceCancelled.keys.first())
    raceCancelled["${ticket.task}:$address"] = true
  }
  @Synchronized fun consumeRaceCancelled(ticket: Ticket, address: String): Boolean = raceCancelled.remove("${ticket.task}:$address") != null
  @Volatile var isClosed = false
    private set
  private var required: Ticket? = null
  private var episodeTask = Long.MIN_VALUE
  private var episodeGeneration = Long.MIN_VALUE
  private var episodeChunk = Long.MIN_VALUE
  private var until = 0L
  private var connecting = 0
  var peakConnecting = 0
    private set
  @Synchronized fun require(ticket: Ticket, generation: Long = 0): Boolean {
    if(isClosed) return false
    if (episodeTask == ticket.task && episodeChunk == ticket.chunk && episodeGeneration == generation) return false
    episodeTask = ticket.task; episodeChunk = ticket.chunk; episodeGeneration = generation; required = ticket; until = clock() + yieldNanos
    return true
  }
  @Synchronized fun clear(task: Long) { if (required?.task == task) required = null }
  @Synchronized fun close() { required = null; isClosed = true; raceCancelled.clear() }
  @Synchronized fun yielding(ticket: Ticket): Boolean =
    required != null && clock() < until && (required?.task != ticket.task || required?.chunk != ticket.chunk)
  @Synchronized fun yielding(): Boolean = required != null && clock() < until
  @Synchronized fun required(ticket: Ticket): Boolean = required?.task == ticket.task && clock() < until
  @Synchronized fun <T> acquire(ticket: Ticket, action: () -> T?): T? =
    if (yielding(ticket)) null else action()
  @Synchronized fun tryConnect(): Boolean {
    if(isClosed) return false
    if (connecting >= maxConnecting) return false
    connecting++; peakConnecting = maxOf(peakConnecting, connecting); return true
  }
  @Synchronized fun endConnect() { check(connecting > 0); connecting-- }
  @Synchronized fun connectingCount(): Int = connecting
}
