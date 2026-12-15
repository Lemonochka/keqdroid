package com.keqdroid.keqdroid

import android.content.Context
import androidx.core.content.pm.PackageInfoCompat
import java.io.File
import java.io.FileNotFoundException
import java.io.InputStream

object XrayGeoAssets {
    private const val trimmedGeoName = "geoip.dat"
    private val geoFiles = mapOf(
        trimmedGeoName to "assets/geo/geoip-lite.dat",
        "geosite.dat" to "assets/bin/windows/geosite.dat",
    )
    private const val stampName = "geo_assets.stamp"

    // путь сами, не через FlutterLoader.getLookupKeyForAsset: без поднятого Flutter он падает NPE,
    // а сервис стартует и без Flutter (плитка после убийства, подъём системой)
    private const val flutterAssetsDir = "flutter_assets"

    fun ensure(context: Context, targetDir: File) {
        ensure(
            targetDir = targetDir,
            openAsset = { key -> context.assets.open(key) },
            assetSize = { key -> assetSize(context, key) },
            versionCode = { appVersionCode(context) },
        )
    }

    internal fun ensure(
        targetDir: File,
        openAsset: (String) -> InputStream,
        assetSize: (String) -> Long,
        versionCode: () -> Long,
    ) {
        val stampFile = File(targetDir, stampName)
        val previous = readStamp(stampFile)
        val current = mutableMapOf<String, String>()

        for ((name, asset) in geoFiles) {
            val out = File(targetDir, name)
            val part = File(targetDir, "$name.part")
            val assetKey = "$flutterAssetsDir/$asset"
            val size = assetSize(assetKey)

            if (size < 0L) {
                // когда .dat больше не кладутся в APK, убираем старые копии прошлых версий
                if (part.exists()) runCatching { part.delete() }
                if (out.exists()) {
                    val freed = out.length()
                    if (runCatching { out.delete() }.getOrDefault(false)) {
                        NativeLog.i("KEQDIS", "Removed legacy geo asset $name ($freed bytes)")
                    }
                }
                continue
            }

            val fingerprint = fingerprintOf(size, versionCode)
            current[name] = fingerprint

            if (geoUpToDate(out.lengthIfExists(), previous[name], fingerprint)) {
                continue
            }

            if (keepsRicherBase(name, out.lengthIfExists(), size)) {
                NativeLog.i(
                    "KEQDIS",
                    "Keeping richer geo base $name (${out.length()} bytes on disk " +
                        "vs $size bundled)",
                )
                continue
            }

            try {
                openAsset(assetKey).use { input ->
                    out.outputStream().use { output -> input.copyTo(output) }
                }
                NativeLog.i(
                    "KEQDIS",
                    "Extracted xray geo asset $name (${out.length()} bytes, $fingerprint)",
                )
            } catch (_: FileNotFoundException) {
                current.remove(name)
            } catch (_: Exception) {
                current.remove(name)
            }
        }

        if (current.isEmpty()) {
            if (stampFile.exists()) runCatching { stampFile.delete() }
        } else {
            writeStamp(stampFile, current)
        }
    }

    private fun File.lengthIfExists(): Long? = if (exists()) length() else null

    internal fun geoUpToDate(outLength: Long?, previous: String?, fingerprint: String): Boolean =
        outLength != null && outLength > 0L && previous == fingerprint

    // только для урезанной geoip: скачанную полную базу не затираем, а geosite вшита целиком и может стать компактнее
    internal fun keepsRicherBase(name: String, outLength: Long?, assetSize: Long): Boolean =
        name == trimmedGeoName && outLength != null && assetSize > 0L && outLength > assetSize

    internal fun fingerprintOf(assetSize: Long, versionCode: () -> Long): String =
        if (assetSize > 0L) "size:$assetSize" else "app:${versionCode()}"

    private fun assetSize(context: Context, assetKey: String): Long =
        runCatching {
            context.assets.open(assetKey).use { it.available().toLong() }
        }.getOrDefault(-1L)

    private fun readStamp(stampFile: File): Map<String, String> =
        runCatching { parseStamp(stampFile.readLines()) }.getOrDefault(emptyMap())

    private fun writeStamp(stampFile: File, entries: Map<String, String>) {
        runCatching { stampFile.writeText(formatStamp(entries)) }
    }

    internal fun parseStamp(lines: List<String>): Map<String, String> =
        lines.mapNotNull { line ->
            val idx = line.indexOf('=')
            if (idx <= 0) null else line.substring(0, idx) to line.substring(idx + 1)
        }.toMap()

    internal fun formatStamp(entries: Map<String, String>): String =
        entries.entries.joinToString("\n") { "${it.key}=${it.value}" }

    private fun appVersionCode(context: Context): Long =
        runCatching {
            PackageInfoCompat.getLongVersionCode(
                context.packageManager.getPackageInfo(context.packageName, 0)
            )
        }.getOrDefault(0L)
}
