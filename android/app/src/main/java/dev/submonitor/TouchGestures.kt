package dev.submonitor

import kotlin.math.hypot

/**
 * 터치를 마우스 동작으로 바꾼다. 좌표는 화면 픽셀로 받아 비율로 내보낸다. UI 스레드에서만 부른다.
 * - 손가락 하나: 짧게 누르면 왼쪽 클릭, 움직이면(slopPx 이상) 끌기, 길게 누르면 오른쪽 클릭
 * - 손가락 둘: 스크롤(내용이 손가락을 따라간다)
 * - S Pen을 화면에 대지 않고 띄워 대고 있으면 커서만 옮긴다
 */
class TouchGestures(private val slopPx: Float, private val emit: (InputMsg) -> Unit) {
    private enum class State { IDLE, PENDING, DRAG, LONG, SCROLL }

    private var state = State.IDLE
    private var w = 1f
    private var h = 1f
    private var startX = 0f
    private var startY = 0f
    private var lastX = 0f
    private var lastY = 0f
    private var centroidX = 0f
    private var centroidY = 0f
    private var recenter = false

    fun setSize(width: Float, height: Float) {
        if (width > 0 && height > 0) { w = width; h = height }
    }

    fun down(x: Float, y: Float) {
        state = State.PENDING
        startX = x; startY = y; lastX = x; lastY = y
        emit(InputMsg.Pointer(x / w, y / h)) // 누른 곳으로 커서를 먼저 옮긴다
    }

    /** 두 번째(이후) 손가락이 닿았다. 무엇을 하던 중이든 스크롤로 바꾼다. */
    fun secondDown(cx: Float, cy: Float) {
        if (state == State.DRAG) emit(InputMsg.Button(false, false, lastX / w, lastY / h))
        if (state != State.SCROLL) emit(InputMsg.Pointer(cx / w, cy / h)) // 스크롤은 커서 아래 내용에 간다
        state = State.SCROLL
        centroidX = cx; centroidY = cy; recenter = false
    }

    fun move(x: Float, y: Float, cx: Float, cy: Float, pointers: Int) {
        when (state) {
            State.PENDING -> if (hypot(x - startX, y - startY) > slopPx) {
                state = State.DRAG
                emit(InputMsg.Button(false, true, startX / w, startY / h))
                emit(InputMsg.Pointer(x / w, y / h))
            }
            State.DRAG -> emit(InputMsg.Pointer(x / w, y / h))
            State.SCROLL -> if (pointers >= 2) {
                if (!recenter && (cx != centroidX || cy != centroidY)) emit(InputMsg.Scroll((cx - centroidX) / w, (cy - centroidY) / h))
                centroidX = cx; centroidY = cy; recenter = false
            }
            else -> {}
        }
        lastX = x; lastY = y
    }

    /** 마지막이 아닌 손가락 하나가 떨어졌다. 손가락 위치 평균이 튀므로 다음 움직임은 기준만 다시 잡는다. */
    fun pointerUp() {
        recenter = true
    }

    fun up(x: Float, y: Float) {
        when (state) {
            State.PENDING -> {
                emit(InputMsg.Button(false, true, startX / w, startY / h))
                emit(InputMsg.Button(false, false, startX / w, startY / h))
            }
            State.DRAG -> emit(InputMsg.Button(false, false, x / w, y / h))
            else -> {}
        }
        state = State.IDLE
    }

    fun cancel() {
        if (state == State.DRAG) emit(InputMsg.Button(false, false, lastX / w, lastY / h))
        state = State.IDLE
    }

    /** 길게 누름 시간이 지났을 때 부른다. 아직 움직이지 않았으면 오른쪽 클릭. */
    fun longPress(): Boolean {
        if (state != State.PENDING) return false
        emit(InputMsg.Button(true, true, startX / w, startY / h))
        emit(InputMsg.Button(true, false, startX / w, startY / h))
        state = State.LONG
        return true
    }

    fun hover(x: Float, y: Float) = emit(InputMsg.Pointer(x / w, y / h))
}
