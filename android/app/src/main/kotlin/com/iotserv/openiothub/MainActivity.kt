package com.iotserv.openiothub

import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.window.BackEvent
import androidx.annotation.RequiresApi
import io.flutter.embedding.android.FlutterActivity

class MainActivity : FlutterActivity() {
    /** 从后台点图标回来后，这段时间内忽略系统附带的返回事件。 */
    private var ignoreBackUntil = 0L

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // 部分系统点桌面图标时会在已有任务上再叠一个启动 Activity。
        // 它闪一下启动页后如果把整个任务 finish 掉，应用就退出了。
        if (!isTaskRoot && isLauncherIntent(intent)) {
            finish()
        }
    }

    override fun onNewIntent(intent: Intent) {
        // 任务已在，系统只是把窗口带到前台。不要交给 Flutter，
        // 否则会按新路由或返回键处理，把当前页面弹掉并退出。
        if (isLauncherIntent(intent)) {
            setIntent(intent)
            ignoreBackUntil = SystemClock.uptimeMillis() + BACK_GUARD_MS
            return
        }
        super.onNewIntent(intent)
    }

    override fun onRestart() {
        super.onRestart()
        ignoreBackUntil = SystemClock.uptimeMillis() + BACK_GUARD_MS
    }

    @Deprecated("Flutter still dispatches the legacy back path on API 33.")
    override fun onBackPressed() {
        if (shouldIgnoreBack()) return
        super.onBackPressed()
    }

    @RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
    override fun startBackGesture(backEvent: BackEvent) {
        if (shouldIgnoreBack()) return
        super.startBackGesture(backEvent)
    }

    @RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
    override fun commitBackGesture() {
        if (shouldIgnoreBack()) {
            cancelBackGesture()
            return
        }
        super.commitBackGesture()
    }

    private fun shouldIgnoreBack(): Boolean = SystemClock.uptimeMillis() < ignoreBackUntil

    private fun isLauncherIntent(intent: Intent?): Boolean {
        return intent?.action == Intent.ACTION_MAIN &&
            intent.hasCategory(Intent.CATEGORY_LAUNCHER)
    }

    private companion object {
        const val BACK_GUARD_MS = 500L
    }
}
