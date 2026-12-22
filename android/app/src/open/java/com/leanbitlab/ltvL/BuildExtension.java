package com.leanbitlab.ltvL;

import android.app.Activity;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;

/** Methods that a build adds to the playback channel. This build adds none. */
final class BuildExtension {
    BuildExtension(Activity activity) {}
    /** Whether the call was handled. */
    boolean handle(MethodCall call, MethodChannel.Result result) { return false; }
    void close() {}
}
