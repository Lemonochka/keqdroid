package com.keqdroid.keqdroid

import com.keqdroid.keqdroid.EphemeralXrayPing.BatchItem
import com.keqdroid.keqdroid.EphemeralXrayPing.MultiProbe
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class EphemeralXrayPingTest {
    @get:Rule
    val tmp = TemporaryFolder()

    private val ping = EphemeralXrayPing

    @Test
    fun `each core has its own binary`() {
        assertEquals("libmihomo.so", ping.coreBinary("/lib", EphemeralXrayPing.CORE_MIHOMO).name)
        assertEquals("libxray.so", ping.coreBinary("/lib", EphemeralXrayPing.CORE_XRAY).name)
        assertEquals("libxray.so", ping.coreBinary("/lib", "anything").name)
    }

    @Test
    fun `probes go over https`() {
        assertEquals("https://cp.cloudflare.com/generate_204", ping.ensureHttps("http://cp.cloudflare.com/generate_204"))
        assertEquals("https://example.com/", ping.ensureHttps("  HTTP://example.com/ "))
        assertEquals("https://example.com/", ping.ensureHttps("https://example.com/"))
    }

    @Test
    fun `only a mihomo probe is retried, and only while the core is still waking up`() {
        assertTrue(ping.retryProbe(EphemeralXrayPing.CORE_MIHOMO, coreAwake = false, sinceCoreStartMs = 1_500))
        assertFalse(ping.retryProbe(EphemeralXrayPing.CORE_MIHOMO, coreAwake = false, sinceCoreStartMs = 3_000))
        assertFalse(ping.retryProbe(EphemeralXrayPing.CORE_MIHOMO, coreAwake = true, sinceCoreStartMs = 100))
        assertFalse(ping.retryProbe(EphemeralXrayPing.CORE_XRAY, coreAwake = false, sinceCoreStartMs = 100))
    }

    @Test
    fun `download speed is counted in kilobits per second`() {
        assertEquals(16_000, ping.kbps(bytes = 2_000_000, elapsedMs = 1_000))
        assertEquals(4_000, ping.kbps(bytes = 2_000_000, elapsedMs = 4_000))
        assertEquals(8, ping.kbps(bytes = 1, elapsedMs = 1))
    }

    @Test
    fun `a missing core fails every server in the batch with the same reason`() {
        val results = ping.urlTestBatch(
            nativeLibraryDir = tmp.root.path,
            filesDir = tmp.root,
            assetDir = tmp.root.path,
            socksPort = 20000,
            items = listOf(BatchItem("a", "{}"), BatchItem("b", "{}")),
            testUrl = "https://cp.cloudflare.com/generate_204",
            timeoutMs = 1000,
            core = EphemeralXrayPing.CORE_MIHOMO,
        )
        assertEquals(listOf("a", "b"), results.map { it.id })
        assertTrue(results.all { !it.result.success && it.result.error == "libmihomo.so not found" })
    }

    @Test
    fun `a missing core fails the multi probe for each server`() {
        val results = ping.urlTestMulti(
            nativeLibraryDir = tmp.root.path,
            filesDir = tmp.root,
            assetDir = tmp.root.path,
            configJson = "{}",
            probes = listOf(MultiProbe("a", 20001), MultiProbe("b", 20002)),
            testUrl = "https://cp.cloudflare.com/generate_204",
            timeoutMs = 1000,
        )
        assertEquals(listOf("a", "b"), results.map { it.id })
        assertTrue(results.all { it.result.error == "libxray.so not found" && it.result.latencyMs == null })
        assertEquals(0, tmp.root.listFiles()!!.size)
    }

    @Test
    fun `a missing core fails the speed test batch too`() {
        val results = ping.speedTestBatch(
            nativeLibraryDir = tmp.root.path,
            filesDir = tmp.root,
            assetDir = tmp.root.path,
            socksPort = 20000,
            items = listOf(BatchItem("a", "{}")),
            downloadUrl = "https://speed.cloudflare.com/__down?bytes=1",
            timeoutMs = 1000,
        )
        assertEquals("libxray.so not found", results.single().result.error)
        assertEquals(null, results.single().result.kbps)
    }

    @Test
    fun `empty batches start nothing`() {
        assertEquals(0, ping.urlTestBatch(tmp.root.path, tmp.root, "", 1, emptyList(), "", 1).size)
        assertEquals(0, ping.urlTestMulti(tmp.root.path, tmp.root, "", "{}", emptyList(), "", 1).size)
        assertEquals(0, ping.speedTestBatch(tmp.root.path, tmp.root, "", 1, emptyList(), "", 1).size)
    }

    @Test
    fun `multi probe gives mihomo extra port startup headroom and allows two-pass probes to finish`() {
        assertEquals(8_000, ping.multiPortWaitMs(15_000, EphemeralXrayPing.CORE_XRAY))
        assertEquals(12_000, ping.multiPortWaitMs(15_000, EphemeralXrayPing.CORE_MIHOMO))
        assertEquals(35_000L, ping.multiBatchWallMs(15_000))
        assertEquals(20_000L, ping.multiBatchWallMs(5_000))
    }

    @Test
    fun `keep-alive probe keeps first 204 when second pass drops and disables redirect following`() {
        assertFalse(ping.followProbeRedirects)
        var calls = 0
        val res = ping.runProbeAttempts(keepAlive = true) {
            calls++
            if (calls == 1) EphemeralXrayPing.Result(true, 85, null, 204)
            else throw java.io.EOFException("unexpected end of stream")
        }
        assertTrue(res.success)
        assertEquals(85, res.latencyMs)
        assertEquals(204, res.httpStatus)
        assertEquals(2, calls)
    }

    @Test
    fun `probe validates expected status per target and retries only transient failures within budget`() {
        assertTrue(ping.isExpectedProbeStatus("https://connectivitycheck.gstatic.com/generate_204", 204))
        assertFalse(ping.isExpectedProbeStatus("https://connectivitycheck.gstatic.com/generate_204", 200))
        assertFalse(ping.isExpectedProbeStatus("https://connectivitycheck.gstatic.com/generate_204", 302))
        assertTrue(ping.isExpectedProbeStatus("https://one.one.one.one/cdn-cgi/trace", 200))
        assertFalse(ping.isExpectedProbeStatus("https://one.one.one.one/cdn-cgi/trace", 302))
        assertTrue(ping.isExpectedProbeStatus("https://example.com/custom", 302))

        assertEquals(2_400, ping.firstProbeAttemptMs(4_000))
        assertEquals(4_500, ping.firstProbeAttemptMs(8_000))
        assertEquals(1_000, ping.firstProbeAttemptMs(1_000))

        assertTrue(ping.shouldRetryFailedProbe(502, null, remainingAfterPauseMs = 1_200))
        assertTrue(ping.shouldRetryFailedProbe(null, java.io.EOFException("eof"), remainingAfterPauseMs = 900))
        assertFalse(ping.shouldRetryFailedProbe(302, null, remainingAfterPauseMs = 1_200))
        assertFalse(ping.shouldRetryFailedProbe(407, null, remainingAfterPauseMs = 1_200))
        assertFalse(ping.shouldRetryFailedProbe(null, java.security.cert.CertificateException("untrusted"), remainingAfterPauseMs = 1_200))
        assertFalse(ping.shouldRetryFailedProbe(502, null, remainingAfterPauseMs = 400))
    }
}
