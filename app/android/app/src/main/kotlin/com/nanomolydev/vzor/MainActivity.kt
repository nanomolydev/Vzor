package com.nanomolydev.vzor

import android.app.AlarmManager
import android.app.PendingIntent
import android.app.PictureInPictureParams
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.os.Build
import android.util.Rational
import android.view.KeyEvent
import android.view.WindowInsets
import android.view.inputmethod.InputMethodManager
import java.util.concurrent.Executors
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    /// Picture in picture (see lib/core/pip.dart): allowed while a video plays.
    private var pipAllowed = false
    private var pipAspect = Rational(16, 9)
    private var pipChannel: MethodChannel? = null

    private fun pipSupported(): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)

    private fun pipParams(): PictureInPictureParams? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return null
        val b = PictureInPictureParams.Builder().setAspectRatio(pipAspect)
        // Android 12 and later go into the window by themselves on the way home (smoother).
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            b.setAutoEnterEnabled(pipAllowed).setSeamlessResizeEnabled(true)
        }
        return b.build()
    }

    private fun pipUpdate() {
        if (!pipSupported()) return
        try {
            pipParams()?.let { setPictureInPictureParams(it) }
        } catch (e: Exception) {
        }
    }

    private fun pipEnter() {
        if (!pipSupported() || !pipAllowed) return
        try {
            pipParams()?.let { enterPictureInPictureMode(it) }
        } catch (e: Exception) {
        }
    }

    /// A TV or set-top box: the TV UI mode, the TV launcher feature, or no touchscreen.
    private val isTv: Boolean by lazy {
        val ui = getSystemService(Context.UI_MODE_SERVICE) as android.app.UiModeManager
        ui.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION ||
            packageManager.hasSystemFeature("android.software.leanback") ||
            !packageManager.hasSystemFeature("android.hardware.touchscreen")
    }

    private val keys = Executors.newSingleThreadExecutor()

    private fun keyboardShown(): Boolean =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            window.decorView.rootWindowInsets?.isVisible(WindowInsets.Type.ime()) == true
        } else {
            (getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager).isAcceptingText
        }

    /// On a TV the on-screen keyboard presses its key on OK (DPAD_CENTER) but lets Enter through, and
    /// the text field took that as "search": the keyboard closed with nothing typed (20.12; the
    /// emulator window's Return and remotes whose OK sends Enter). Enter is sent again as OK, from
    /// the start of the window's input, so the keyboard gets it.
    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        val enter = event.keyCode == KeyEvent.KEYCODE_ENTER || event.keyCode == KeyEvent.KEYCODE_NUMPAD_ENTER
        if (enter && isTv && keyboardShown()) {
            val ok = KeyEvent(event.downTime, event.eventTime, event.action, KeyEvent.KEYCODE_DPAD_CENTER,
                event.repeatCount, event.metaState)
            keys.execute {
                try {
                    android.app.Instrumentation().sendKeySync(ok)
                } catch (_: Exception) {}
            }
            return true
        }
        return super.dispatchKeyEvent(event)
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        // Before Android 12: the home button asks for the window here.
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) pipEnter()
    }

    override fun onPictureInPictureModeChanged(isInPictureInPictureMode: Boolean, newConfig: Configuration) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        pipChannel?.invokeMethod("changed", isInPictureInPictureMode)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        pipChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "vzor/pip").also {
            it.setMethodCallHandler { call, result ->
                if (call.method == "allow") {
                    pipAllowed = call.argument<Boolean>("on") ?: false
                    val a = call.argument<Double>("aspect") ?: (16.0 / 9.0)
                    pipAspect = Rational((a * 1000).toInt().coerceIn(420, 2390), 1000)
                    pipUpdate()
                    result.success(null)
                } else {
                    result.notImplemented()
                }
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "vzor/app").setMethodCallHandler { call, result ->
            if (call.method == "restart") {
                result.success(true)
                relaunch()
            } else if (call.method == "isTv") {
                result.success(isTv)
            } else {
                result.notImplemented()
            }
        }
    }

    /// Starts the app again a moment after this process exits, so a downloaded code patch loads.
    private fun relaunch() {
        val intent = packageManager.getLaunchIntentForPackage(packageName) ?: return
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)
        val pending = PendingIntent.getActivity(
            this, 0, intent, PendingIntent.FLAG_CANCEL_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val alarm = getSystemService(Context.ALARM_SERVICE) as AlarmManager
        alarm.set(AlarmManager.RTC, System.currentTimeMillis() + 400, pending)
        finishAffinity()
        Runtime.getRuntime().exit(0)
    }
}
