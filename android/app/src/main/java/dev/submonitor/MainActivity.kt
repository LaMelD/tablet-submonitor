package dev.submonitor

import android.app.Activity
import android.content.Intent
import android.graphics.Color
import android.net.LocalSocket
import android.net.LocalSocketAddress
import android.os.Bundle
import android.util.Log
import android.view.Gravity
import android.view.MotionEvent
import android.view.Surface
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import android.view.ViewConfiguration
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.TextView
import java.io.BufferedInputStream
import java.io.DataInputStream
import java.io.IOException
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

class MainActivity : Activity(), SurfaceHolder.Callback {
    private lateinit var root: FrameLayout
    private lateinit var surfaceView: SurfaceView
    private lateinit var cursorOverlay: CursorOverlay
    private lateinit var status: TextView
    private var session: Session? = null
    private lateinit var gestures: TouchGestures
    private val sender = Executors.newSingleThreadExecutor() // 소켓 쓰기를 UI 스레드 밖에서
    private val longPress = Runnable { gestures.longPress() }
    @Volatile private var inputToken: String? = null // 호스트가 am start로 넘긴다

    /** 영상이 끊긴 채 1.5초가 지나면 멈춘 화면 위에 띄운다. 앱 전환 뒤 재접속(약 0.8초)·첫 실행(약 1.3초)에 깜빡이지 않게 늦춘다. */
    private val showDisconnected = Runnable { status.visibility = View.VISIBLE }

    /**
     * Surface 한 번의 수명. 스레드는 자기 세션의 플래그만 본다.
     * 공용 플래그를 쓰면 join이 시간 초과된 옛 스레드가 다음 세션에서 되살아나 연결을 가로챘다.
     */
    private class Session {
        val active = AtomicBoolean(true)
        @Volatile var video: LocalSocket? = null
        @Volatile var cursor: LocalSocket? = null
        val threads = mutableListOf<Thread>()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        inputToken = intent.getStringExtra(EXTRA_TOKEN)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        root = FrameLayout(this)
        surfaceView = SurfaceView(this)
        cursorOverlay = CursorOverlay(this)
        val match = FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT)
        root.addView(surfaceView, match)
        root.addView(cursorOverlay, FrameLayout.LayoutParams(match))
        status = TextView(this).apply {
            text = "연결 끊김 · 다시 연결을 기다리는 중"
            textSize = 28f
            setTextColor(Color.WHITE)
            setBackgroundColor(0xB0000000.toInt())
            setPadding(48, 24, 48, 24)
            visibility = View.GONE
        }
        val wrap = FrameLayout.LayoutParams.WRAP_CONTENT
        root.addView(status, FrameLayout.LayoutParams(wrap, wrap, Gravity.CENTER))
        setContentView(root)
        surfaceView.holder.addCallback(this)
        gestures = TouchGestures(ViewConfiguration.get(this).scaledTouchSlop.toFloat(), ::sendInput)
        surfaceView.setOnTouchListener { v, e -> onTouch(v, e); true }
        surfaceView.setOnHoverListener { _, e ->
            if (e.actionMasked == MotionEvent.ACTION_HOVER_MOVE) gestures.hover(e.x, e.y)
            true
        }
        hideSystemBars()
        preferHighestRefreshRate()
    }

    /** 호스트가 다시 실행되면 새 토큰으로 am start한다(SINGLE_TOP). 커서 연결을 끊어 새 토큰으로 다시 접속하게 한다. */
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        intent.getStringExtra(EXTRA_TOKEN)?.let { inputToken = it; session?.cursor?.closeNow() }
    }

    private fun hideSystemBars() {
        window.setDecorFitsSystemWindows(false)
        window.attributes = window.attributes.apply {
            layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
        }
        window.insetsController?.apply {
            hide(WindowInsets.Type.systemBars())
            systemBarsBehavior = WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        }
    }

    /** 삼성 적응형 주사율이 60Hz로 내려가지 않게 같은 해상도에서 가장 높은 주사율 모드를 요청한다. */
    private fun preferHighestRefreshRate() {
        val d = display ?: return
        val current = d.mode
        val best = d.supportedModes
            .filter { it.physicalWidth == current.physicalWidth && it.physicalHeight == current.physicalHeight }
            .maxByOrNull { it.refreshRate } ?: return
        window.attributes = window.attributes.apply { preferredDisplayModeId = best.modeId }
        Log.i(TAG, "preferred mode: ${best.physicalWidth}x${best.physicalHeight}@${best.refreshRate}")
    }

    override fun surfaceCreated(holder: SurfaceHolder) {
        holder.surface.setFrameRate(120f, Surface.FRAME_RATE_COMPATIBILITY_FIXED_SOURCE)
        val s = Session().also { session = it }
        s.threads += Thread({ videoLoop(s, holder.surface) }, "submonitor-video").apply { start() }
        s.threads += Thread({ cursorLoop(s) }, "submonitor-cursor").apply { start() }
    }

    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {}

    override fun surfaceDestroyed(holder: SurfaceHolder) {
        val s = session ?: return
        session = null
        s.active.set(false)
        s.video?.closeNow()
        s.cursor?.closeNow()
        s.threads.forEach { it.join(1000) }
    }

    /** 연결 → 스트림 디코딩 → 끊기면 500ms 뒤 다시 연결. 화면이 사라지면(백그라운드 등) 끝난다. */
    private fun videoLoop(s: Session, surface: Surface) {
        setStreaming(false)
        while (s.active.get()) {
            var decoder: VideoDecoder? = null
            try {
                connectAdb(VIDEO_SOCKET).use { sock ->
                    s.video = sock
                    val reader = FlvReader(BufferedInputStream(sock.inputStream, 1 shl 16))
                    while (s.active.get()) {
                        when (val e = reader.next() ?: break) {
                            is FlvEvent.Config -> {
                                decoder?.release()
                                decoder = VideoDecoder(surface, VIDEO_WIDTH, VIDEO_HEIGHT).also { it.configure(e.csd) }
                                setStreaming(true)
                            }
                            is FlvEvent.Frame -> decoder?.decode(e)
                        }
                    }
                }
            } catch (e: IOException) {
                Log.d(TAG, "video connection: ${e.message}")
            } catch (e: RuntimeException) {
                Log.w(TAG, "video stream error", e) // 앱을 죽이지 않고 다시 접속한다
            } finally {
                // 끝난 세션(앱 전환 등)의 늦은 스레드가 새 세션의 표시를 건드리지 않게 active일 때만
                if (decoder != null && s.active.get()) setStreaming(false)
                decoder?.release()
            }
            if (s.active.get()) Thread.sleep(500)
        }
    }

    /** 스트림 상태를 화면에 반영한다. 받는 중이면 끊김 표시를 숨기고, 끊기면 1.5초 뒤 띄운다. */
    private fun setStreaming(on: Boolean) = runOnUiThread {
        root.removeCallbacks(showDisconnected)
        if (on) status.visibility = View.GONE else root.postDelayed(showDisconnected, 1500)
    }

    /** 화면 터치를 TouchGestures로 넘긴다. 길게 누름은 시간이 지나면 따로 알린다. */
    private fun onTouch(v: View, e: MotionEvent) {
        var cx = 0f
        var cy = 0f
        for (i in 0 until e.pointerCount) { cx += e.getX(i); cy += e.getY(i) }
        cx /= e.pointerCount; cy /= e.pointerCount
        when (e.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                gestures.setSize(v.width.toFloat(), v.height.toFloat())
                gestures.down(e.x, e.y)
                v.removeCallbacks(longPress)
                v.postDelayed(longPress, ViewConfiguration.getLongPressTimeout().toLong())
            }
            MotionEvent.ACTION_POINTER_DOWN -> gestures.secondDown(cx, cy)
            MotionEvent.ACTION_MOVE -> gestures.move(e.x, e.y, cx, cy, e.pointerCount)
            MotionEvent.ACTION_POINTER_UP -> gestures.pointerUp()
            MotionEvent.ACTION_UP -> { v.removeCallbacks(longPress); gestures.up(e.x, e.y) }
            MotionEvent.ACTION_CANCEL -> { v.removeCallbacks(longPress); gestures.cancel() }
        }
    }

    /** 커서 채널로 입력을 보낸다. 연결이 없으면 버린다. */
    private fun sendInput(msg: InputMsg) {
        val sock = session?.cursor ?: return
        val bytes = msg.encode()
        sender.execute {
            try { sock.outputStream.write(bytes) } catch (_: IOException) {} // 끊겼으면 커서 루프가 다시 접속한다
        }
    }

    /** 커서 채널. 영상과 같은 수명·재접속 방식. 끊기면 커서를 숨긴다. */
    private fun cursorLoop(s: Session) {
        while (s.active.get()) {
            try {
                connectAdb(CURSOR_SOCKET).use { sock ->
                    // 입력을 보내기 전에 토큰부터. 토큰이 없으면(직접 실행 등) 화면만 보고 입력은 호스트가 버린다
                    inputToken?.let { sock.outputStream.write(InputMsg.Auth(it).encode()) }
                    s.cursor = sock
                    val input = DataInputStream(BufferedInputStream(sock.inputStream))
                    while (s.active.get()) cursorOverlay.update(readCursorMsg(input) ?: break)
                }
            } catch (e: IOException) {
                Log.d(TAG, "cursor connection: ${e.message}")
            } catch (e: RuntimeException) {
                Log.w(TAG, "cursor stream error", e)
            }
            cursorOverlay.hide()
            if (s.active.get()) Thread.sleep(500)
        }
    }

    /**
     * adb reverse가 만든 추상 네임스페이스 소켓에 접속한다. 상대가 adbd(shell uid)가 아니면 거부한다.
     * 탭의 다른 앱이 같은 이름을 먼저 차지해 조작된 데이터를 보내는 것을 막는다.
     */
    private fun connectAdb(name: String): LocalSocket {
        val s = LocalSocket()
        try {
            s.connect(LocalSocketAddress(name, LocalSocketAddress.Namespace.ABSTRACT))
            val uid = s.peerCredentials.uid
            if (uid != ADBD_UID) throw IOException("adbd가 아닌 상대(uid=$uid)라 연결을 거부함")
            return s
        } catch (e: IOException) {
            s.close()
            throw e
        }
    }

    /** 다른 스레드에서 막혀 있는 read를 깨우고 닫는다. */
    private fun LocalSocket.closeNow() {
        try { shutdownInput() } catch (_: IOException) {}
        try { close() } catch (_: IOException) {}
    }

    private companion object {
        const val TAG = "submonitor"
        const val ADBD_UID = 2000 // shell
        const val VIDEO_SOCKET = "submonitor-video"
        const val EXTRA_TOKEN = "token"
        const val CURSOR_SOCKET = "submonitor-cursor"
        const val VIDEO_WIDTH = 2960
        const val VIDEO_HEIGHT = 1848
    }
}
