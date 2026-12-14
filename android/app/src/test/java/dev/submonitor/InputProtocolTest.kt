package dev.submonitor

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Test

class InputProtocolTest {
    // host/Tests/SubmonitorCoreTests/InputTests.swift와 같은 바이트다. 두 언어 사이의 계약.
    @Test fun encodesGoldenBytes() {
        assertArrayEquals(bytes(0x10, 0, 0, 0, 8, 0x3F, 0, 0, 0, 0x3E, 0x80, 0, 0), InputMsg.Pointer(0.5f, 0.25f).encode())
        assertArrayEquals(bytes(0x11, 0, 0, 0, 10, 1, 1, 0x3F, 0, 0, 0, 0x3E, 0x80, 0, 0), InputMsg.Button(right = true, down = true, x = 0.5f, y = 0.25f).encode())
        assertArrayEquals(bytes(0x12, 0, 0, 0, 8, 0, 0, 0, 0, 0xBE, 0, 0, 0), InputMsg.Scroll(0f, -0.125f).encode())
        assertArrayEquals(bytes(0x1F, 0, 0, 0, 3, 0x61, 0x62, 0x63), InputMsg.Auth("abc").encode())
    }

    private fun bytes(vararg v: Int) = ByteArray(v.size) { v[it].toByte() }
}

class TouchGesturesTest {
    private val out = mutableListOf<InputMsg>()
    // 1000x500 화면, 움직임 문턱 10px
    private val g = TouchGestures(slopPx = 10f) { out += it }.apply { setSize(1000f, 500f) }

    @Test fun tapIsLeftClickAtDownPoint() {
        g.down(500f, 250f); g.move(504f, 252f, 504f, 252f, 1); g.up(504f, 252f) // 문턱 안의 흔들림은 무시
        assertEquals(listOf(InputMsg.Pointer(0.5f, 0.5f), btn(false, true, 0.5f, 0.5f), btn(false, false, 0.5f, 0.5f)), out)
    }

    @Test fun dragPressesAtStartAndReleasesAtEnd() {
        g.down(100f, 100f); g.move(200f, 100f, 200f, 100f, 1); g.move(300f, 100f, 300f, 100f, 1); g.up(300f, 100f)
        assertEquals(listOf(InputMsg.Pointer(0.1f, 0.2f), btn(false, true, 0.1f, 0.2f), InputMsg.Pointer(0.2f, 0.2f), InputMsg.Pointer(0.3f, 0.2f), btn(false, false, 0.3f, 0.2f)), out)
    }

    @Test fun longPressIsRightClickAndSwallowsTheRest() {
        g.down(500f, 250f); assertEquals(true, g.longPress()); g.move(600f, 250f, 600f, 250f, 1); g.up(600f, 250f)
        assertEquals(listOf(InputMsg.Pointer(0.5f, 0.5f), btn(true, true, 0.5f, 0.5f), btn(true, false, 0.5f, 0.5f)), out)
    }

    @Test fun longPressAfterDragStartedDoesNothing() {
        g.down(100f, 100f); g.move(200f, 100f, 200f, 100f, 1)
        assertEquals(false, g.longPress())
    }

    @Test fun twoFingersScrollByCentroidDelta() {
        g.down(400f, 250f); g.secondDown(500f, 250f)
        g.move(400f, 200f, 500f, 200f, 2); g.pointerUp(); g.up(400f, 200f)
        assertEquals(listOf(InputMsg.Pointer(0.4f, 0.5f), InputMsg.Pointer(0.5f, 0.5f), InputMsg.Scroll(0f, -0.1f)), out)
        assertEquals(false, g.longPress())
    }

    @Test fun cancelDuringDragReleasesButton() {
        g.down(100f, 100f); g.move(200f, 100f, 200f, 100f, 1); g.cancel()
        assertEquals(btn(false, false, 0.2f, 0.2f), out.last())
    }

    @Test fun penHoverMovesCursor() {
        g.hover(250f, 125f)
        assertEquals(listOf(InputMsg.Pointer(0.25f, 0.25f)), out)
    }

    private fun btn(right: Boolean, down: Boolean, x: Float, y: Float) = InputMsg.Button(right, down, x, y)
}
