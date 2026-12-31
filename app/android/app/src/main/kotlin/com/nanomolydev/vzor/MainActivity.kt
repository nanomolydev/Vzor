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

    private fun keyboardShown(): Boolean =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            window.decorView.rootWindowInsets?.isVisible(WindowInsets.Type.ime()) == true
        } else {
            (getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager).isAcceptingText
        }

    /// On a TV the on-screen keyboard presses its key on OK (DPAD_CENTER) but takes Enter as its own
    /// "search"/"done" key: the keyboard closed with nothing typed (20.12; the emulator window's
    /// Return, remotes whose OK sends Enter). The keyboard sees keys before the app's handlers, so
    /// Enter is caught before it (a wrapper around the Flutter view, pre-IME) and sent again as OK
    /// into the window's own input queue, where the keyboard gets it.
    private fun enterAsOk(event: KeyEvent): Boolean {
        val enter = event.keyCode == KeyEvent.KEYCODE_ENTER || event.keyCode == KeyEvent.KEYCODE_NUMPAD_ENTER
        if (!enter || !isTv || !keyboardShown()) return false
        val ok = KeyEvent(event.downTime, event.eventTime, event.action, KeyEvent.KEYCODE_DPAD_CENTER,
            event.repeatCount, event.metaState)
        // Into this window's own input queue (pre-IME stage first, then the keyboard); injecting
        // through the system needs a permission apps don't get (SecurityException on Android 16).
        window.decorView.post {
            try {
                window.injectInputEvent(ok)
            } catch (e: Exception) {
                android.util.Log.w("Vzor", "enter-as-ok failed: $e")
            }
        }
        return true
    }

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        if (!isTv) return
        // The Flutter view isn't attached to the window yet, so moving it into a wrapper is safe.
        try {
            val content = findViewById<android.view.ViewGroup>(android.R.id.content) ?: return
            val view = content.getChildAt(0) ?: return
            val wrap = object : android.widget.FrameLayout(this) {
                override fun dispatchKeyEventPreIme(event: KeyEvent): Boolean =
                    enterAsOk(event) || super.dispatchKeyEventPreIme(event)
            }
            val lp = view.layoutParams
            content.removeView(view)
            wrap.addView(view, android.widget.FrameLayout.LayoutParams(-1, -1))
            content.addView(wrap, lp ?: android.view.ViewGroup.LayoutParams(-1, -1))
        } catch (e: Exception) {
            android.util.Log.w("Vzor", "enter-as-ok wrapper: $e")
        }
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
            } else if (call.method == "leave") {
                // To the background, as Android itself does with Back on an app's first screen.
                result.success(moveTaskToBack(true))
            } else if (call.method == "downloads") {
                // The notification of running downloads, which keeps the app at work in the background.
                val title = call.argument<String>("title")
                if (title == null) {
                    DownloadService.stop()
                    result.success(true)
                } else {
                    result.success(DownloadService.show(this, title, call.argument<String>("text") ?: "",
                        call.argument<Int>("percent") ?: -1))
                }
            } else if (call.method == "askNotifications") {
                if (!isTv && Build.VERSION.SDK_INT >= 33 &&
                    checkSelfPermission("android.permission.POST_NOTIFICATIONS") != PackageManager.PERMISSION_GRANTED) {
                    requestPermissions(arrayOf("android.permission.POST_NOTIFICATIONS"), 7302)
                }
                result.success(null)
            } else if (call.method == "isTv") {
                result.success(isTv)
            } else if (call.method == "hasVoice") {
                // The TV build leaves WebRTC's library out (.github/android-split.sh).
                val loader = classLoader as? dalvik.system.BaseDexClassLoader
                result.success(loader == null || loader.findLibrary("jingle_peerconnection_so") != null)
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
