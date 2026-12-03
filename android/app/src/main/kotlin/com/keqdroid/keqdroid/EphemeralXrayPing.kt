package com.keqdroid.keqdroid

import android.util.Log
import java.io.File
import java.net.HttpURLConnection
import java.net.InetSocketAddress
import java.net.Proxy
import java.net.Socket
import java.net.URL
import java.util.UUID
import java.util.concurrent.Callable
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock
import kotlin.math.max
import kotlin.math.min

// URL-тесты идут параллельно: у каждого свой файл конфига и свой SOCKS-порт от Dart, а сколько разом, решает
// PingService; замер скорости идёт по одному, параллельные загрузки делили бы канал и мерили чушь
object EphemeralXrayPing {
    // имена как у VpnBackend.wireValue в Dart
    const val CORE_XRAY = "xray"
    const val CORE_MIHOMO = "mihomo"

    // ядра названы lib*.so: APK распаковывает только то, что похоже на библиотеку
    internal fun coreBinary(nativeLibraryDir: String, core: String): File =
        File(nativeLibraryDir, if (core == CORE_MIHOMO) "libmihomo.so" else "libxray.so")

    private const val TAG = "KEQDIS_PING"

    // его берёт только спидтест
    private val lock = ReentrantLock()

    data class Result(
        val success: Boolean,
        val latencyMs: Int?,
        val error: String?,
        val httpStatus: Int?,
    )

    data class BatchItem(
        val id: String,
        val xrayConfigJson: String,
    )

    data class BatchResult(
        val id: String,
        val result: Result,
    )

    data class SpeedResult(
        val success: Boolean,
        val kbps: Int?,
        val error: String?,
    )

    data class SpeedBatchResult(
        val id: String,
        val result: SpeedResult,
    )

    fun urlTest(
        nativeLibraryDir: String,
        filesDir: File,
        assetDir: String,
        xrayConfigJson: String,
        socksPort: Int,
        testUrl: String,
        timeoutMs: Int,
    ): Result = runSingle(
        nativeLibraryDir = nativeLibraryDir,
        filesDir = filesDir,
        assetDir = assetDir,
        xrayConfigJson = xrayConfigJson,
        socksPort = socksPort,
        testUrl = testUrl,
        timeoutMs = timeoutMs,
    )

    // у элементов один SOCKS-порт, поэтому по очереди, параллель по серверам делает PingService
    fun urlTestBatch(
        nativeLibraryDir: String,
        filesDir: File,
        assetDir: String,
        socksPort: Int,
        items: List<BatchItem>,
        testUrl: String,
        timeoutMs: Int,
        keepAlive: Boolean = true,
        core: String = CORE_XRAY,
    ): List<BatchResult> {
        if (items.isEmpty()) return emptyList()
        val binary = coreBinary(nativeLibraryDir, core)
        if (!binary.exists()) {
            val err = Result(false, null, "${binary.name} not found", null)
            return items.map { BatchResult(it.id, err) }
        }
        return items.map { item ->
            BatchResult(
                id = item.id,
                result = runSingle(
                    nativeLibraryDir = nativeLibraryDir,
                    filesDir = filesDir,
                    assetDir = assetDir,
                    xrayConfigJson = item.xrayConfigJson,
                    socksPort = socksPort,
                    testUrl = testUrl,
                    timeoutMs = timeoutMs,
                    binary = binary,
                    keepAlive = keepAlive,
                    core = core,
                ),
            )
        }
    }

    data class MultiProbe(
        val id: String,
        val port: Int,
    )

    internal fun multiPortWaitMs(timeoutMs: Int, core: String): Int =
        min(timeoutMs, if (core == CORE_MIHOMO) 12_000 else 8_000)

    internal fun multiBatchWallMs(timeoutMs: Int): Long =
        max((timeoutMs.toLong() * 2L) + 5_000L, 20_000L)

    // Один процесс ядра на всю пачку: телефон упирался не во время старта, а в пятьдесят рантаймов Go разом.
    // Если ядро не поднялось, отдаём пустой список, и по нему Dart делит пачку вплоть до одного сервера;
    // список отказов он принял бы за ответ, и десяток живых серверов краснел бы из-за одного
    fun urlTestMulti(
        nativeLibraryDir: String,
        filesDir: File,
        assetDir: String,
        configJson: String,
        probes: List<MultiProbe>,
        testUrl: String,
        timeoutMs: Int,
        keepAlive: Boolean = true,
        concurrency: Int = 16,
        core: String = CORE_XRAY,
        onEach: ((BatchResult) -> Unit)? = null,
    ): List<BatchResult> {
        if (probes.isEmpty()) return emptyList()

        val binary = coreBinary(nativeLibraryDir, core)
        if (!binary.exists()) {
            val err = Result(false, null, "${binary.name} not found", null)
            return probes.map { BatchResult(it.id, err) }
        }

        val configFile = File(filesDir, "xray_ping_multi_${UUID.randomUUID()}.json")
        var pid = -1
        var coreStartedAt = System.currentTimeMillis()
        // первая удачная проба показывает, что ядро дочитало конфиг, и остальным отказам пачки верим сразу
        val coreAwake = AtomicBoolean(false)
        try {
            configFile.writeText(configJson, Charsets.UTF_8)
            coreStartedAt = System.currentTimeMillis()
            pid = NativeHelper.startCore(binary.absolutePath, configFile.absolutePath, assetDir, "", core)
            if (pid <= 0) {
                NativeLog.w("KEQDIS", "urlTestMulti: $core did not start for ${probes.size} probes (pid=$pid), splitting")
                return emptyList()
            }

            // порты поднимаются разом, бюджет общий: первый ждёт старта ядра
            val portWaitMs = multiPortWaitMs(timeoutMs, core)
            for (probe in probes) {
                if (!waitForPort("127.0.0.1", probe.port, portWaitMs, pid)) {
                    NativeLog.w("KEQDIS", "urlTestMulti: port ${probe.port} not ready for ${probes.size} probes, splitting")
                    return emptyList()
                }
            }

            val workers = min(max(1, concurrency), probes.size)
            val pool = Executors.newFixedThreadPool(workers)
            try {
                val tasks = probes.map { probe ->
                    Callable {
                        val item = BatchResult(
                            probe.id,
                            probeAwaitingCore(
                                testUrl, probe.port, timeoutMs, keepAlive,
                                core = core,
                                coreStartedAt = coreStartedAt,
                                coreAwake = coreAwake,
                            ),
                        )
                        // сразу, а не по концу пачки: пачку до таймаута держит самый медленный
                        onEach?.let { runCatching { it(item) } }
                        item
                    }
                }
                // пробы параллельны, учитываем две попытки keepAlive и прогрев mihomo
                val futures = pool.invokeAll(tasks, multiBatchWallMs(timeoutMs), TimeUnit.MILLISECONDS)
                return probes.mapIndexed { index, probe ->
                    runCatching { futures[index].get() }.getOrElse {
                        BatchResult(probe.id, Result(false, null, "probe cancelled: ${it.message}", null))
                    }
                }
            } finally {
                pool.shutdownNow()
            }
        } catch (e: Exception) {
            NativeLog.e("KEQDIS", "urlTestMulti failed: ${e.message}")
            return emptyList()
        } finally {
            stopCorePid(pid)
            runCatching { configFile.delete() }
        }
    }

    fun speedTest(
        nativeLibraryDir: String,
        filesDir: File,
        assetDir: String,
        xrayConfigJson: String,
        socksPort: Int,
        downloadUrl: String,
        timeoutMs: Int,
    ): SpeedResult = lock.withLock {
        runSpeedSingle(
            nativeLibraryDir = nativeLibraryDir,
            filesDir = filesDir,
            assetDir = assetDir,
            xrayConfigJson = xrayConfigJson,
            socksPort = socksPort,
            downloadUrl = downloadUrl,
            timeoutMs = timeoutMs,
        )
    }

    fun speedTestBatch(
        nativeLibraryDir: String,
        filesDir: File,
        assetDir: String,
        socksPort: Int,
        items: List<BatchItem>,
        downloadUrl: String,
        timeoutMs: Int,
        core: String = CORE_XRAY,
    ): List<SpeedBatchResult> = lock.withLock {
        if (items.isEmpty()) return@withLock emptyList()
        val binary = coreBinary(nativeLibraryDir, core)
        if (!binary.exists()) {
            val err = SpeedResult(false, null, "${binary.name} not found")
            return@withLock items.map { SpeedBatchResult(it.id, err) }
        }
        items.map { item ->
            SpeedBatchResult(
                id = item.id,
                result = runSpeedSingle(
                    nativeLibraryDir = nativeLibraryDir,
                    filesDir = filesDir,
                    assetDir = assetDir,
                    xrayConfigJson = item.xrayConfigJson,
                    socksPort = socksPort,
                    downloadUrl = downloadUrl,
                    timeoutMs = timeoutMs,
                    binary = binary,
                    core = core,
                ),
            )
        }
    }

    private fun runSingle(
        nativeLibraryDir: String,
        filesDir: File,
        assetDir: String,
        xrayConfigJson: String,
        socksPort: Int,
        testUrl: String,
        timeoutMs: Int,
        binary: File? = null,
        keepAlive: Boolean = true,
        core: String = CORE_XRAY,
    ): Result {
        val configFile = File(filesDir, "xray_ping_${UUID.randomUUID()}.json")
        var pid = -1
        try {
            configFile.writeText(xrayConfigJson, Charsets.UTF_8)
            val xrayBin = binary ?: coreBinary(nativeLibraryDir, core)
            if (!xrayBin.exists()) {
                return Result(false, null, "${xrayBin.name} not found", null)
            }

            // пустой logName: замер не пишет в лог соединения
            val coreStartedAt = System.currentTimeMillis()
            pid = NativeHelper.startCore(xrayBin.absolutePath, configFile.absolutePath, assetDir, "", core)
            when {
                pid == -1 -> return Result(false, null, "Xray binary not found", null)
                pid == -2 -> return Result(false, null, "Xray config not found", null)
                pid == -4 -> return Result(false, null, "Xray crashed on startup", null)
                pid <= 0 -> return Result(false, null, "Failed to start Xray (pid=$pid)", null)
            }

            val portWaitMs = min(timeoutMs, if (core == CORE_MIHOMO) 8_000 else 5_000)
            if (!waitForPort("127.0.0.1", socksPort, portWaitMs, pid)) {
                return Result(false, null, "Xray SOCKS port $socksPort not ready", null)
            }

            return probeAwaitingCore(
                testUrl, socksPort, timeoutMs, keepAlive,
                core = core,
                coreStartedAt = coreStartedAt,
                coreAwake = null,
            )
        } finally {
            stopCorePid(pid)
            runCatching { configFile.delete() }
        }
    }

    private fun runSpeedSingle(
        nativeLibraryDir: String,
        filesDir: File,
        assetDir: String,
        xrayConfigJson: String,
        socksPort: Int,
        downloadUrl: String,
        timeoutMs: Int,
        binary: File? = null,
        core: String = CORE_XRAY,
    ): SpeedResult {
        val configFile = File(filesDir, "xray_speed_${UUID.randomUUID()}.json")
        var pid = -1
        try {
            configFile.writeText(xrayConfigJson, Charsets.UTF_8)
            val xrayBin = binary ?: coreBinary(nativeLibraryDir, core)
            if (!xrayBin.exists()) {
                return SpeedResult(false, null, "${xrayBin.name} not found")
            }

            val coreStartedAt = System.currentTimeMillis()
            pid = NativeHelper.startCore(xrayBin.absolutePath, configFile.absolutePath, assetDir, "", core)
            when {
                pid == -1 -> return SpeedResult(false, null, "Xray binary not found")
                pid == -2 -> return SpeedResult(false, null, "Xray config not found")
                pid == -4 -> return SpeedResult(false, null, "Xray crashed on startup")
                pid <= 0 -> return SpeedResult(false, null, "Failed to start Xray (pid=$pid)")
            }

            val portWaitMs = min(timeoutMs, if (core == CORE_MIHOMO) 8_000 else 6_000)
            if (!waitForPort("127.0.0.1", socksPort, portWaitMs, pid)) {
                return SpeedResult(false, null, "Xray SOCKS port $socksPort not ready")
            }

            while (true) {
                val speed = downloadProbeViaSocks(downloadUrl, socksPort, timeoutMs)
                if (speed.success || !retryProbe(core, false, System.currentTimeMillis() - coreStartedAt)) {
                    return speed
                }
                Thread.sleep(200)
            }
        } finally {
            stopCorePid(pid)
            runCatching { configFile.delete() }
        }
    }

    private fun stopCorePid(pid: Int) {
        if (pid <= 0) return
        runCatching { android.os.Process.killProcess(pid) }
        // ждём, пока порт освободится для следующего сервера
        var i = 0
        while (i < 4 && File("/proc/$pid").exists()) {
            Thread.sleep(40)
            i++
        }
    }

    private fun waitForPort(host: String, port: Int, maxWaitMs: Int, pid: Int = -1): Boolean {
        val deadline = System.currentTimeMillis() + maxWaitMs
        var sleepMs = 20L
        while (System.currentTimeMillis() < deadline) {
            if (isPortOpen(host, port)) return true
            if (pid > 0 && !File("/proc/$pid").exists()) return isPortOpen(host, port)
            Thread.sleep(sleepMs)
            sleepMs = min(sleepMs + 15, 80L)
        }
        return isPortOpen(host, port)
    }

    private fun isPortOpen(host: String, port: Int): Boolean = try {
        Socket().use { it.connect(InetSocketAddress(host, port), 200) }
        true
    } catch (_: Exception) {
        false
    }

    internal fun ensureHttps(url: String): String {
        val trimmed = url.trim()
        if (trimmed.startsWith("http://", ignoreCase = true)) {
            return "https://" + trimmed.substring(7)
        }
        return trimmed
    }

    // открытый порт у mihomo ещё не готовность: листенеры поднимаются раньше конца загрузки конфига,
    // и всё подключившееся до Running закрывается молча; при живом туннеле на Pixel 6a ждать 1.3-1.8 с
    private const val CORE_WAKEUP_GRACE_MS = 3_000L

    // повтор только у mihomo, у xray листенеры поднимаются последними; coreAwake снимает ожидание,
    // как только кто-то в пачке ответил
    private fun probeAwaitingCore(
        testUrl: String,
        port: Int,
        timeoutMs: Int,
        keepAlive: Boolean,
        core: String,
        coreStartedAt: Long,
        coreAwake: AtomicBoolean?,
    ): Result {
        while (true) {
            val result = httpProbeViaSocks(testUrl, port, timeoutMs, keepAlive)
            if (result.success || result.httpStatus != null) {
                coreAwake?.set(true)
                if (result.success) return result
            }
            if (!retryProbe(core, coreAwake?.get() == true, System.currentTimeMillis() - coreStartedAt)) return result
            Thread.sleep(200)
        }
    }

    internal fun retryProbe(core: String, coreAwake: Boolean, sinceCoreStartMs: Long): Boolean =
        core == CORE_MIHOMO && !coreAwake && sinceCoreStartMs < CORE_WAKEUP_GRACE_MS

    internal const val MAX_DOWNLOAD_PROBE_BYTES: Long = 256L * 1024L * 1024L

    internal fun kbps(bytes: Long, elapsedMs: Long): Int =
        (bytes * 8.0 / 1000.0 / (elapsedMs / 1000.0)).toInt()

    internal fun kbps(bytes: Int, elapsedMs: Long): Int = kbps(bytes.toLong(), elapsedMs)

    internal fun readBoundedDownload(
        stream: java.io.InputStream,
        maxBytes: Long = MAX_DOWNLOAD_PROBE_BYTES,
        deadlineNs: Long,
        nowNs: () -> Long = System::nanoTime,
        onAdjustTimeout: ((Int) -> Unit)? = null,
    ): Long {
        var bytes = 0L
        val buf = ByteArray(8192)
        while (bytes < maxBytes) {
            val remNs = deadlineNs - nowNs()
            if (remNs <= 0L) {
                throw java.net.SocketTimeoutException("Download probe timed out")
            }
            val remMs = (remNs / 1_000_000L).coerceIn(1L, 30_000L).toInt()
            onAdjustTimeout?.invoke(remMs)
            val want = minOf(buf.size.toLong(), maxBytes - bytes).toInt()
            val n = stream.read(buf, 0, want)
            if (n <= 0) break
            bytes += n
        }
        return bytes
    }

    internal const val followProbeRedirects: Boolean = false
    internal const val RETRY_PAUSE_MS: Long = 120L
    internal const val MIN_RETRY_BUDGET_MS: Int = 650

    internal fun firstProbeAttemptMs(timeoutMs: Int): Int {
        val clamped = timeoutMs.coerceIn(1_000, 30_000)
        if (clamped < 2_000) return clamped
        return ((clamped * 3) / 5).coerceIn(1_200, 4_500)
    }

    internal fun isExpectedProbeStatus(url: String, code: Int): Boolean {
        val parsed = runCatching { URL(url) }.getOrNull()
        val path = parsed?.path.orEmpty().lowercase()
        if (path.endsWith("/generate_204") || path.endsWith("/gen_204")) {
            return code == 204
        }
        val host = parsed?.host.orEmpty().lowercase()
        if (path == "/cdn-cgi/trace" ||
            (host == "www.msftconnecttest.com" && path == "/connecttest.txt")
        ) {
            return code in 200..299
        }
        return code in 200..399
    }

    internal fun isCertificateFailure(error: Throwable?): Boolean {
        var cur = error
        var depth = 0
        while (cur != null && depth < 8) {
            if (cur is java.security.cert.CertificateException ||
                cur is javax.net.ssl.SSLPeerUnverifiedException
            ) {
                return true
            }
            val msg = cur.message.orEmpty()
            if (msg.contains("CertPathValidatorException", ignoreCase = true) ||
                msg.contains("Trust anchor", ignoreCase = true) ||
                msg.contains("CERTIFICATE_VERIFY_FAILED", ignoreCase = true)
            ) {
                return true
            }
            cur = cur.cause
            depth++
        }
        return false
    }

    internal fun shouldRetryFailedProbe(
        httpStatus: Int?,
        error: Throwable?,
        remainingAfterPauseMs: Int,
    ): Boolean {
        if (remainingAfterPauseMs < MIN_RETRY_BUDGET_MS) return false
        if (isCertificateFailure(error)) return false
        if (httpStatus != null) {
            return httpStatus >= 500 || httpStatus == 408 || httpStatus == 429
        }
        return true
    }

    internal inline fun runProbeAttempts(keepAlive: Boolean, probe: () -> Result): Result {
        var best: Result? = null
        val attempts = if (keepAlive) 2 else 1
        for (attempt in 0 until attempts) {
            val result = try {
                probe()
            } catch (e: Exception) {
                if (attempt == 0 || best == null) throw e
                break
            }
            if (!result.success) {
                if (attempt > 0 && best != null) break
                return result
            }
            val ms = result.latencyMs
            if (best == null || (ms != null && (best.latencyMs == null || ms < best.latencyMs))) {
                best = result
            }
        }
        return best!!
    }

    private class AttemptHandle {
        @Volatile var aborted = false
        @Volatile var conn: HttpURLConnection? = null

        fun attach(c: HttpURLConnection) {
            conn = c
            if (aborted) runCatching { c.disconnect() }
        }

        fun abort() {
            aborted = true
            runCatching { conn?.disconnect() }
        }
    }

    private fun httpProbeViaSocks(
        url: String,
        socksPort: Int,
        timeoutMs: Int,
        keepAlive: Boolean = true,
    ): Result {
        val safeUrl = ensureHttps(url)
        val totalMs = timeoutMs.coerceIn(1_000, 30_000)
        val wallStart = System.currentTimeMillis()
        val staggerMs = firstProbeAttemptMs(totalMs)
        val canHedge = totalMs - staggerMs >= MIN_RETRY_BUDGET_MS

        if (!canHedge) {
            return httpProbeSinglePass(safeUrl, socksPort, totalMs, keepAlive, AttemptHandle()).first
        }

        val handle1 = AttemptHandle()
        val handle2 = AttemptHandle()
        val pool = Executors.newFixedThreadPool(2)
        return try {
            val f1 = pool.submit(Callable {
                httpProbeSinglePass(safeUrl, socksPort, totalMs, keepAlive, handle1)
            })
            val firstOrTimeout = try {
                f1.get(staggerMs.toLong(), TimeUnit.MILLISECONDS)
            } catch (_: java.util.concurrent.TimeoutException) {
                null
            }

            if (firstOrTimeout != null) {
                val (firstResult, firstErr) = firstOrTimeout
                if (firstResult.success) return firstResult
                val elapsed = (System.currentTimeMillis() - wallStart).toInt()
                val remainingAfterPause = totalMs - elapsed - RETRY_PAUSE_MS.toInt()
                if (!shouldRetryFailedProbe(firstResult.httpStatus, firstErr, remainingAfterPause)) {
                    return firstResult
                }
                Thread.sleep(RETRY_PAUSE_MS)
                val secondBudget = totalMs - (System.currentTimeMillis() - wallStart).toInt()
                if (secondBudget < MIN_RETRY_BUDGET_MS) return firstResult
                return httpProbeSinglePass(safeUrl, socksPort, secondBudget, keepAlive, handle2).first
            }

            val hedgeBudget = totalMs - (System.currentTimeMillis() - wallStart).toInt()
            if (hedgeBudget < MIN_RETRY_BUDGET_MS) {
                val left = (totalMs - (System.currentTimeMillis() - wallStart)).coerceAtLeast(1L)
                return runCatching { f1.get(left, TimeUnit.MILLISECONDS).first }
                    .getOrElse { Result(false, null, "Timeout", null) }
            }

            val f2 = pool.submit(Callable {
                httpProbeSinglePass(safeUrl, socksPort, hedgeBudget, keepAlive, handle2)
            })
            val deadline = wallStart + totalMs
            while (true) {
                if (f1.isDone) {
                    val (r1, e1) = runCatching { f1.get() }.getOrElse {
                        Result(false, null, it.message ?: "failed", null) to it
                    }
                    if (r1.success || !shouldRetryFailedProbe(r1.httpStatus, e1, MIN_RETRY_BUDGET_MS)) {
                        handle2.abort()
                        f2.cancel(true)
                        return r1
                    }
                    if (f2.isDone) {
                        return runCatching { f2.get().first }
                            .getOrElse { Result(false, null, it.message ?: "failed", null) }
                    }
                }
                if (f2.isDone) {
                    val (r2, _) = runCatching { f2.get() }.getOrElse {
                        Result(false, null, it.message ?: "failed", null) to it
                    }
                    if (r2.success) {
                        handle1.abort()
                        f1.cancel(true)
                        return r2
                    }
                }
                val remMs = deadline - System.currentTimeMillis()
                if (remMs <= 0L) break
                Thread.sleep(minOf(20L, remMs))
            }
            handle1.abort()
            handle2.abort()
            f1.cancel(true)
            f2.cancel(true)
            Result(false, null, "Timeout", null)
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            Result(false, null, "Interrupted", null)
        } finally {
            handle1.abort()
            handle2.abort()
            pool.shutdownNow()
        }
    }

    private fun httpProbeSinglePass(
        safeUrl: String,
        socksPort: Int,
        budgetMs: Int,
        keepAlive: Boolean,
        handle: AttemptHandle,
    ): Pair<Result, Throwable?> {
        val proxy = Proxy(Proxy.Type.SOCKS, InetSocketAddress("127.0.0.1", socksPort))
        var connection: HttpURLConnection? = null
        val passStart = System.currentTimeMillis()
        val deadline = passStart + budgetMs
        val attempts = if (keepAlive) 2 else 1
        var attemptIndex = 0
        return try {
            // два запроса, берём лучший: первый платит за DNS и TLS, второй по тому же соединению меряет сервер
            val res = runProbeAttempts(keepAlive) {
                if (handle.aborted) throw java.io.IOException("Probe aborted")
                val curAttempt = attemptIndex++
                val left = (deadline - System.currentTimeMillis()).toInt()
                if (left <= 0) throw java.net.SocketTimeoutException("Timeout")
                val connectTimeoutMs = min(left, 6_000)
                val readTimeoutMs = min(left, 8_000)
                val start = System.currentTimeMillis()
                val conn = (URL(safeUrl).openConnection(proxy) as HttpURLConnection).apply {
                    // всегда GET: на HEAD generate_204 и connecttest.txt у пользователей не отвечали, а Cloudflare с GET работал
                    requestMethod = "GET"
                    connectTimeout = connectTimeoutMs
                    readTimeout = readTimeoutMs
                    instanceFollowRedirects = followProbeRedirects
                    setRequestProperty("User-Agent", "KEQDIS/1.0")
                }
                connection = conn
                handle.attach(conn)

                val code = conn.responseCode
                val elapsed = (System.currentTimeMillis() - start).toInt()
                val ok = isExpectedProbeStatus(safeUrl, code)

                // дочитываем до 64 КБ только перед вторым запросом по тому же соединению
                if (ok && code != 204 && curAttempt + 1 < attempts) {
                    runCatching {
                        conn.inputStream?.use { s ->
                            val buf = ByteArray(1024)
                            var drained = 0
                            while (drained < 65_536 && System.currentTimeMillis() < deadline && !handle.aborted) {
                                val n = s.read(buf)
                                if (n < 0) break
                                drained += n
                            }
                        }
                    }
                }

                Result(ok, if (ok) elapsed else null, if (ok) null else "HTTP $code", code)
            }
            res to null
        } catch (e: Exception) {
            // мимо NativeLog: мёртвый сервер в замере не сбой приложения, а прогон подписки вытеснил бы из журнала всё
            Log.w(TAG, "httpProbeViaSocks failed: ${e.message}")
            Result(false, null, e.message ?: e.javaClass.simpleName, null) to e
        } finally {
            runCatching { connection?.disconnect() }
        }
    }

    private fun downloadProbeViaSocks(
        downloadUrl: String,
        socksPort: Int,
        timeoutMs: Int,
    ): SpeedResult {
        val safeUrl = ensureHttps(downloadUrl)
        val proxy = Proxy(Proxy.Type.SOCKS, InetSocketAddress("127.0.0.1", socksPort))
        var connection: HttpURLConnection? = null
        val budgetMs = timeoutMs.coerceAtLeast(1)
        val deadlineNs = System.nanoTime() + budgetMs.toLong() * 1_000_000L
        fun remainingMs(): Int =
            ((deadlineNs - System.nanoTime()) / 1_000_000L).coerceIn(0L, Int.MAX_VALUE.toLong()).toInt()
        val initialLeftMs = remainingMs()
        if (initialLeftMs <= 0) {
            return SpeedResult(false, null, "Download probe timed out")
        }
        val connectTimeoutMs = min(initialLeftMs, 8_000)
        val readTimeoutMs = min(initialLeftMs, 30_000)
        return try {
            val conn = (URL(safeUrl).openConnection(proxy) as HttpURLConnection).apply {
                requestMethod = "GET"
                connectTimeout = connectTimeoutMs
                readTimeout = readTimeoutMs
                instanceFollowRedirects = true
                setRequestProperty("User-Agent", "KEQDIS/1.0")
            }
            connection = conn
            val code = conn.responseCode
            if (code !in 200..399) {
                return SpeedResult(false, null, "HTTP $code")
            }
            val startNs = System.nanoTime()
            var bytes = 0L
            conn.inputStream.use { stream ->
                bytes = readBoundedDownload(
                    stream = stream,
                    maxBytes = MAX_DOWNLOAD_PROBE_BYTES,
                    deadlineNs = deadlineNs,
                    onAdjustTimeout = { remMs -> runCatching { conn.readTimeout = remMs } },
                )
            }
            val elapsedMs = ((System.nanoTime() - startNs) / 1_000_000L).coerceAtLeast(1L)
            if (bytes <= 0L) {
                return SpeedResult(false, null, "No data received")
            }
            SpeedResult(true, kbps(bytes, elapsedMs), null)
        } catch (e: Exception) {
            // тоже мимо NativeLog
            Log.w(TAG, "downloadProbeViaSocks failed: ${e.message}")
            SpeedResult(false, null, e.message ?: e.javaClass.simpleName)
        } finally {
            connection?.disconnect()
        }
    }
}
