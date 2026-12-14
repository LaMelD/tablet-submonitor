package dev.submonitor

import java.nio.ByteBuffer

/**
 * 탭 → 호스트 입력(커서 채널의 반대 방향, host/Sources/SubmonitorCore/InputMessage.swift와 같은 형식).
 * 형식: type u8, length u32, payload(big-endian). 좌표는 화면 대비 비율(0~1).
 */
sealed interface InputMsg {
    data class Pointer(val x: Float, val y: Float) : InputMsg
    data class Button(val right: Boolean, val down: Boolean, val x: Float, val y: Float) : InputMsg
    /** 손가락이 움직인 양(화면 대비 비율) */
    data class Scroll(val dx: Float, val dy: Float) : InputMsg
    /** 커서 채널에 접속하자마자 보내는 세션 토큰. 호스트가 adb로 넘겨준다. 맞아야 입력이 받아들여진다. */
    data class Auth(val token: String) : InputMsg
}

fun InputMsg.encode(): ByteArray {
    val (type, payload) = when (this) {
        is InputMsg.Pointer -> 0x10 to ByteBuffer.allocate(8).putFloat(x).putFloat(y)
        is InputMsg.Button -> 0x11 to ByteBuffer.allocate(10).put(if (right) 1 else 0).put(if (down) 1 else 0).putFloat(x).putFloat(y)
        is InputMsg.Scroll -> 0x12 to ByteBuffer.allocate(8).putFloat(dx).putFloat(dy)
        is InputMsg.Auth -> token.toByteArray(Charsets.UTF_8).let { 0x1F to ByteBuffer.wrap(it) }
    }
    val body = payload.array()
    return ByteBuffer.allocate(5 + body.size).put(type.toByte()).putInt(body.size).put(body).array()
}
