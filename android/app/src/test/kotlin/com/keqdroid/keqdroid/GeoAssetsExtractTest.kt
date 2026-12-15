package com.keqdroid.keqdroid

import com.keqdroid.keqdroid.RoboSession.context
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import java.io.ByteArrayInputStream
import java.io.File
import java.io.FileNotFoundException

@RunWith(RobolectricTestRunner::class)
class GeoAssetsExtractTest {
    @get:Rule
    val tmp = TemporaryFolder()

    private val dir get() = tmp.root
    private val geoip get() = File(dir, "geoip.dat")
    private val geosite get() = File(dir, "geosite.dat")
    private val stamp get() = File(dir, "geo_assets.stamp")

    private val fakeBundled = mapOf(
        "flutter_assets/assets/geo/geoip-lite.dat" to ByteArray(2_000) { 1 },
        "flutter_assets/assets/bin/windows/geosite.dat" to ByteArray(5_000) { 2 },
    )

    private fun ensureFake(assets: Map<String, ByteArray> = fakeBundled) {
        XrayGeoAssets.ensure(
            targetDir = dir,
            openAsset = { key ->
                assets[key]?.let(::ByteArrayInputStream) ?: throw FileNotFoundException(key)
            },
            assetSize = { key -> assets[key]?.size?.toLong() ?: -1L },
            versionCode = { 42L },
        )
    }

    private fun stamped() = XrayGeoAssets.parseStamp(stamp.readLines())

    @Test
    fun `unbundled apk removes legacy dat files and stamp on upgrade`() {
        geoip.writeBytes(ByteArray(4096) { 9 })
        geosite.writeBytes(ByteArray(8192) { 8 })
        File(dir, "geoip.dat.part").writeBytes(ByteArray(128) { 7 })
        stamp.writeText("geoip.dat=size:4096\ngeosite.dat=size:8192")

        XrayGeoAssets.ensure(context, dir)

        assertFalse(geoip.exists())
        assertFalse(geosite.exists())
        assertFalse(File(dir, "geoip.dat.part").exists())
        assertFalse(stamp.exists())
    }

    @Test
    fun `bundled bases are extracted and stamped with their size`() {
        ensureFake()
        assertEquals(2_000L, geoip.length())
        assertEquals(5_000L, geosite.length())
        assertEquals(
            mapOf("geoip.dat" to "size:2000", "geosite.dat" to "size:5000"),
            stamped(),
        )
    }

    @Test
    fun `an unchanged bundled base is not extracted again`() {
        ensureFake()
        val marker = ByteArray(geoip.length().toInt()) { 7 }
        geoip.writeBytes(marker)
        ensureFake()
        assertTrue(geoip.readBytes().contentEquals(marker))
    }

    @Test
    fun `a richer downloaded base survives a new bundled one`() {
        ensureFake()
        val bundled = geoip.length()
        geoip.writeBytes(ByteArray(bundled.toInt() + 1000))
        stamp.writeText("geoip.dat=size:1")
        ensureFake()
        assertEquals(bundled + 1000, geoip.length())
        assertEquals("size:$bundled", stamped()["geoip.dat"])
    }

    @Test
    fun `a larger older geosite is replaced when a compacted bundled one arrives`() {
        ensureFake()
        val bundled = geosite.length()
        geosite.writeBytes(ByteArray(bundled.toInt() + 1000))
        stamp.writeText("geosite.dat=size:1")
        ensureFake()
        assertEquals(bundled, geosite.length())
        assertEquals("size:$bundled", stamped()["geosite.dat"])
    }

    @Test
    fun `a smaller base from an older build is replaced`() {
        ensureFake()
        val bundled = geoip.length()
        geoip.writeBytes(ByteArray(10))
        stamp.writeText("geoip.dat=size:1")
        ensureFake()
        assertEquals(bundled, geoip.length())
    }

    @Test
    fun `a deleted base comes back even with a matching stamp`() {
        ensureFake()
        val bundled = geosite.length()
        geosite.delete()
        ensureFake()
        assertEquals(bundled, geosite.length())
    }
}
