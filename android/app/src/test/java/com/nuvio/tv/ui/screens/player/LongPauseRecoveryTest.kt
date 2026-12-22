package com.nuvio.tv.ui.screens.player
import org.junit.Assert.*
import org.junit.Test
class LongPauseRecoveryTest {
 @Test fun longPauseOnlyBoundedIoRetry() {
  val gate=LongPauseRecovery();gate.playWhenReady(false,0);gate.playWhenReady(true,60000)
  assertFalse(gate.takeIoRetry(4005,60001));assertFalse(gate.takeIoRetry(2008,60001));assertTrue(gate.takeIoRetry(2002,60002));assertFalse(gate.takeIoRetry(2002,60003))
 }
 @Test fun renewalTimeoutKeepsItsNetworkCause() {
  assertTrue(PlaybackNetworkFailure.hasNetworkCause(java.io.IOException("RENEWAL_FAILED",java.util.concurrent.TimeoutException())))
  assertFalse(PlaybackNetworkFailure.hasNetworkCause(java.io.IOException("RENEWAL_IDENTITY_MISMATCH")))
 }
 @Test fun shortPauseSeekAndExpiredWindowDoNotRetry() {
  val gate=LongPauseRecovery();gate.playWhenReady(false,0);gate.playWhenReady(true,5000);assertFalse(gate.takeIoRetry(2002,5001))
  gate.playWhenReady(false,6000);gate.playWhenReady(true,66000);gate.seek();assertFalse(gate.takeIoRetry(2002,66001))
  gate.playWhenReady(false,70000);gate.playWhenReady(true,130000);assertFalse(gate.takeIoRetry(2002,250001))
 }
}
