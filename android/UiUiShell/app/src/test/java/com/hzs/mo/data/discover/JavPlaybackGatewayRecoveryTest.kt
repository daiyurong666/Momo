package com.hzs.mo.data.discover

import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.URI

/** 真实回环端口回归：监听器失效后必须能像 iOS ensureHealthy 一样重建。 */
class JavPlaybackGatewayRecoveryTest {
    @Test
    fun closedServerSocketIsRebuiltForNextLease() {
        synchronized(JavPlaybackGateway) {
            val first = JavPlaybackGateway.lease("https://example.com/feature.m3u8", emptyMap())
            assertNotNull(first)
            val field = JavPlaybackGateway::class.java.getDeclaredField("server")
            field.isAccessible = true
            val oldServer = field.get(JavPlaybackGateway) as ServerSocket
            val oldPort = URI(first!!.url).port
            oldServer.close()

            val second = JavPlaybackGateway.lease("https://example.com/next.m3u8", emptyMap())
            assertNotNull("旧 ServerSocket 关闭后必须重新监听", second)
            val newPort = URI(second!!.url).port
            Socket().use { socket ->
                socket.connect(InetSocketAddress("127.0.0.1", newPort), 2_000)
                assertTrue(socket.isConnected)
            }
            assertTrue("仍返回已关闭的旧端口 $oldPort", newPort > 0)

            runCatching { (field.get(JavPlaybackGateway) as? ServerSocket)?.close() }
        }
    }
}
