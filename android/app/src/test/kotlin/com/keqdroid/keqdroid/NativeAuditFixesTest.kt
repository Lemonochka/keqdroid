package com.keqdroid.keqdroid

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import java.io.FileOutputStream
import java.io.InputStream
import java.io.RandomAccessFile
import java.net.SocketTimeoutException

class NativeAuditFixesTest {
    @get:Rule
    val tmp = TemporaryFolder()

    @Test
    fun `callback network tracker triggers handover on upgrade without synchronous ConnectivityManager queries`() {
        val tracker = CallbackNetworkTracker<String>()

        val cellAvail = tracker.onInternetAvailable(
            network = "cell0",
            hadOtherLive = false,
            elapsedSinceWatchStartMs = 200L,
            debounceMs = 1_500L,
        )
        assertFalse(cellAvail.shouldHandover)

        val cellCaps = tracker.onCapabilities(
            network = "cell0",
            isVpn = false,
            hasInternet = true,
            transportRank = TRANSPORT_RANK_OTHER,
            debounceMs = 1_500L,
        )
        assertFalse(cellCaps.shouldHandover)
        assertEquals("cell0", tracker.onLinkProperties("cell0", hasDefaultRoute = true, hasAddress = true))

        val wifiAvail = tracker.onInternetAvailable(
            network = "wlan0",
            hadOtherLive = true,
            elapsedSinceWatchStartMs = 5_000L,
            debounceMs = 1_500L,
        )
        assertFalse(wifiAvail.shouldHandover)

        val wifiCaps = tracker.onCapabilities(
            network = "wlan0",
            isVpn = false,
            hasInternet = true,
            transportRank = TRANSPORT_RANK_WIFI,
            debounceMs = 1_500L,
        )
        assertTrue(wifiCaps.shouldHandover)
        assertEquals("wlan0", wifiCaps.bestUnderlying)

        tracker.onInternetAvailable("cell1", hadOtherLive = true, elapsedSinceWatchStartMs = 8_000L, debounceMs = 1_500L)
        val cellFlap = tracker.onCapabilities(
            network = "cell1",
            isVpn = false,
            hasInternet = true,
            transportRank = TRANSPORT_RANK_OTHER,
            debounceMs = 1_500L,
        )
        assertFalse(cellFlap.shouldHandover)
        assertEquals("wlan0", cellFlap.bestUnderlying)

        tracker.onCapabilities("tun0", isVpn = true, hasInternet = true, transportRank = TRANSPORT_RANK_ETHERNET, debounceMs = 1_500L)
        assertEquals(true, tracker.isKnownVpn("tun0"))
        assertEquals("wlan0", tracker.pickBest())

        // на белых списках интернет-флаг пропадает раньше самого маршрута: сеть остаётся запасной до onNetworkLost
        tracker.onNetworkLost("wlan0")
        tracker.onNetworkLost("cell1")
        assertEquals("cell0", tracker.onInternetLost("cell0"))
        assertNull(tracker.onNetworkLost("cell0"))
    }

    @Test
    fun `writeDocumentBytes truncates old ciphertext tail via rw descriptor or w channel fallback`() {
        val targetRw = tmp.newFile("backup-rw.keqdroid")
        targetRw.writeBytes(ByteArray(128) { 0x7A })
        val freshPayload = "KEQB-short-24byte-backup".toByteArray()

        writeDocumentBytes(
            uri = "content://provider/backup-rw",
            bytes = freshPayload,
            openWt = { throw IllegalArgumentException("Unsupported mode: wt") },
            writeRw = {
                RandomAccessFile(targetRw, "rw").use { raf ->
                    FileOutputStream(raf.fd).use { out ->
                        out.channel.truncate(0)
                        out.write(freshPayload)
                        out.fd.sync()
                    }
                }
                true
            },
            openW = { throw AssertionError("openW should not be called when writeRw succeeded") },
        )
        assertArrayEquals(freshPayload, targetRw.readBytes())

        val targetW = tmp.newFile("backup-w.keqdroid")
        targetW.writeBytes(ByteArray(160) { 0x55 })
        RandomAccessFile(targetW, "rw").use { raf ->
            writeDocumentBytes(
                uri = "content://provider/backup-w",
                bytes = freshPayload,
                openWt = { null },
                writeRw = { false },
                openW = { FileOutputStream(raf.fd) },
            )
        }
        assertArrayEquals(freshPayload, targetW.readBytes())
    }

    @Test
    fun `speed probe kbps handles multi-gigabyte Long byte counts and caps bounded downloads`() {
        assertEquals(256L * 1024L * 1024L, EphemeralXrayPing.MAX_DOWNLOAD_PROBE_BYTES)
        // 3 ГБ за 10 секунд = 2 400 000 кбит/с (на Int переполнялось в отрицательное число)
        assertEquals(2_400_000, EphemeralXrayPing.kbps(bytes = 3_000_000_000L, elapsedMs = 10_000L))

        val endlessZeroStream = object : InputStream() {
            override fun read(): Int = 0
            override fun read(b: ByteArray, off: Int, len: Int): Int {
                for (i in 0 until len) b[off + i] = 1
                return len
            }
        }
        val adjustedTimeouts = mutableListOf<Int>()
        val read = EphemeralXrayPing.readBoundedDownload(
            stream = endlessZeroStream,
            maxBytes = 20_000L,
            deadlineNs = 5_000_000_000L,
            nowNs = { 1_000_000_000L },
            onAdjustTimeout = { adjustedTimeouts.add(it) },
        )
        assertEquals(20_000L, read)
        assertTrue(adjustedTimeouts.isNotEmpty())
        assertEquals(4_000, adjustedTimeouts.first())

        var clockNs = 1_000_000_000L
        assertThrows(SocketTimeoutException::class.java) {
            EphemeralXrayPing.readBoundedDownload(
                stream = endlessZeroStream,
                maxBytes = 1_000_000L,
                deadlineNs = 1_500_000_000L,
                nowNs = {
                    clockNs += 300_000_000L
                    clockNs
                },
            )
        }
    }

    @Test
    fun `isActiveSessionSeq suppresses error reporting when startup was manually cancelled or superseded`() {
        assertTrue(isActiveSessionSeq(seq = 5L, currentSeq = 5L, cancelledUpToSeq = 4L))
        // ручной стоп во время ожидания порта поднимает cancelledUpToSeq до текущего seq без инкремента sessionSeq
        assertFalse(isActiveSessionSeq(seq = 5L, currentSeq = 5L, cancelledUpToSeq = 5L))
        assertFalse(isActiveSessionSeq(seq = 5L, currentSeq = 6L, cancelledUpToSeq = 4L))
    }
}

@RunWith(RobolectricTestRunner::class)
class ActiveHttpInboundPrefsTest {

    @Test
    fun `xray and mihomo HTTP inbound credentials sync to FlutterSharedPreferences with Long port`() {
        val prefs = FakeSharedPreferences()

        val xrayJson = """
            {
              "inbounds": [
                {"tag": "socks-in", "protocol": "socks", "listen": "127.0.0.1", "port": 10808},
                {"tag": "http-lan", "protocol": "http", "listen": "0.0.0.0", "port": 10810},
                {
                  "tag": "http-in",
                  "protocol": "http",
                  "listen": "127.0.0.1",
                  "port": 10809,
                  "settings": {"accounts": [{"user": "tile_u", "pass": "tile_p"}]}
                }
              ]
            }
        """.trimIndent()

        val xrayInbound = extractActiveHttpInbound(xrayJson, KeqdisVpnService.CORE_KIND_XRAY)
        assertEquals(ActiveHttpInbound(10809, "tile_u", "tile_p"), xrayInbound)

        applyActiveHttpInboundToPrefs(prefs, xrayInbound)
        // shared_preferences_android хранит int как Long
        assertTrue(prefs.values[KEY_FLUTTER_ACTIVE_HTTP_PORT] is Long)
        assertEquals(10809L, prefs.getLong(KEY_FLUTTER_ACTIVE_HTTP_PORT, -1L))
        assertEquals("tile_u", prefs.getString(KEY_FLUTTER_ACTIVE_HTTP_USER, null))
        assertEquals("tile_p", prefs.getString(KEY_FLUTTER_ACTIVE_HTTP_PASS, null))

        val mihomoJson = """{"socks-port":2080,"port":2081,"authentication":["mi_user:mi:pass"]}"""
        val mihomoInbound = extractActiveHttpInbound(mihomoJson, KeqdisVpnService.CORE_KIND_MIHOMO)
        assertEquals(ActiveHttpInbound(2081, "mi_user", "mi:pass"), mihomoInbound)

        val mihomoNoAuth = extractActiveHttpInbound("""{"port":2085}""", KeqdisVpnService.CORE_KIND_MIHOMO)
        applyActiveHttpInboundToPrefs(prefs, mihomoNoAuth)
        assertEquals(2085L, prefs.getLong(KEY_FLUTTER_ACTIVE_HTTP_PORT, -1L))
        assertFalse(prefs.contains(KEY_FLUTTER_ACTIVE_HTTP_USER))
        assertFalse(prefs.contains(KEY_FLUTTER_ACTIVE_HTTP_PASS))

        applyActiveHttpInboundToPrefs(prefs, null)
        assertFalse(prefs.contains(KEY_FLUTTER_ACTIVE_HTTP_PORT))
    }
}
