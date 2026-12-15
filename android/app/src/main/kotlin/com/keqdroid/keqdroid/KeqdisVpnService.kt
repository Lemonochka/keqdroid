package com.keqdroid.keqdroid

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.net.Uri
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.ConnectivityManager
import android.net.Network
import android.net.VpnService
import android.os.Binder
import android.os.IBinder
import android.os.ParcelFileDescriptor
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineExceptionHandler
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.cancel
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.io.File
import java.net.HttpURLConnection
import java.net.InetSocketAddress
import java.net.Socket
import java.net.URL
import java.util.concurrent.atomic.AtomicLong

enum class VpnRunStatus { STOPPED, STARTING, RUNNING, ERROR }
typealias StatusListener = (status: String, extra: String?) -> Unit

class KeqdisVpnService : VpnService() {

    companion object {
        const val ACTION_START = "com.keqdis.vpn.START"
        const val ACTION_STOP = "com.keqdis.vpn.STOP"
        const val ACTION_TOGGLE = "com.keqdis.vpn.TOGGLE"
        const val EXTRA_XRAY_CONFIG = "xray_config_path"
        const val EXTRA_SOCKS_USERNAME = "socks_username"
        const val EXTRA_SOCKS_PASSWORD = "socks_password"
        const val EXTRA_SERVER_NAME = "server_name"
        const val EXTRA_SERVER_ID = "server_id"
        const val EXTRA_VPN_BACKEND = "vpn_backend"
        // строка в лог ядра: откуда сессия, если её поднял не пользователь
        const val EXTRA_LOG_NOTE = "log_note"
        const val VPN_BACKEND_XRAY = "xray"
        const val VPN_BACKEND_MIHOMO = "mihomo"

        const val CORE_KIND_XRAY = "xray"
        const val CORE_KIND_MIHOMO = "mihomo"
        // движок остался со времён keqrnel: на Android он всегда chain, поле живёт ради старых записей плитки
        const val EXTRA_CORE_ENGINE = "core_engine"
        const val CORE_ENGINE_CHAIN = "chain"
        const val CORE_ENGINE_KEQRNEL = "keqrnel"
        // в режиме прокси establish() не зовётся, нет ни интерфейса, ни диалога разрешения;
        // ядро слушает 127.0.0.1, а loopback на Android общий для всех приложений
        const val EXTRA_TUNNEL_MODE = "tunnel_mode"
        const val TUNNEL_MODE_VPN = "tun"
        const val TUNNEL_MODE_PROXY = "proxy"
        const val CORE_LOG_FILE = "core_logs.txt"

        // без второй строки пустой хвост лога читается как логи не пишутся
        const val CORE_GONE_HINT =
            "a process killed from outside gets no chance to write a farewell, " +
                "so silence above this line is the symptom, not a missing log; " +
                "the usual killers are the child process limits of Android 12+ " +
                "and vendor battery savers"
        // только по этой строке видно, взял ли mihomo наш дескриптор (listener/listener.go, ReCreateTun)
        const val MIHOMO_TUN_READY = "[TUN] Tun adapter listening at:"
        const val MIHOMO_TUN_FAILED = "Start TUN listening error:"
        const val NOTIFICATION_ID = 1337
        const val ERROR_NOTIFICATION_ID = 1338
        const val CHANNEL_ID_CONTROL = "keqdis_vpn_control"
        const val TUN_ADDRESS = "172.19.0.1"
        const val TUN_PREFIX = 30
        const val TUN_MTU = 1400
        // второй хост нашей /30, слушать на нём некому: запрос всё равно уйдёт в tun0 и попадёт в перехват 53;
        // держать в паре с _androidTunDns в Dart
        const val TUN_DNS_ADDRESS = "172.19.0.2"

        internal fun collectPhysicalDnsServers(context: Context): List<String> = runCatching {
            val cm = context.getSystemService(ConnectivityManager::class.java) ?: return@runCatching emptyList()
            val ordered = LinkedHashSet<Network>()
            cm.activeNetwork?.let { ordered.add(it) }
            @Suppress("DEPRECATION")
            cm.allNetworks.forEach { ordered.add(it) }
            val withInternet = LinkedHashSet<String>()
            val whitelistRouted = LinkedHashSet<String>()
            for (net in ordered) {
                val caps = cm.getNetworkCapabilities(net) ?: continue
                if (caps.hasTransport(android.net.NetworkCapabilities.TRANSPORT_VPN)) continue
                if (!caps.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_NOT_VPN)) continue
                if (!caps.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_NOT_RESTRICTED)) continue
                val lp = cm.getLinkProperties(net) ?: continue
                val hasInternet = caps.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_INTERNET)
                val hasRoute = lp.routes.any { it.isDefaultRoute } && lp.linkAddresses.isNotEmpty()
                if (!hasInternet && !hasRoute) continue
                val bucket = if (hasInternet) withInternet else whitelistRouted
                for (dns in lp.dnsServers) {
                    usablePhysicalDnsServer(dns.hostAddress)?.let { bucket.add(it) }
                }
            }
            (withInternet + whitelistRouted).toList()
        }.getOrDefault(emptyList())

        internal fun collectPhysicalNetworkTag(context: Context): String? = runCatching {
            val cm = context.getSystemService(ConnectivityManager::class.java) ?: return@runCatching null
            @Suppress("DEPRECATION")
            val all = cm.allNetworks.toList()
            val active = cm.activeNetwork
            val nets = if (active != null && active !in all) listOf(active) + all else all
            val capsByNet = HashMap<Network, android.net.NetworkCapabilities>(nets.size)
            val lpByNet = HashMap<Network, android.net.LinkProperties>(nets.size)
            val candidates = nets.map { net ->
                val caps = runCatching { cm.getNetworkCapabilities(net) }.getOrNull()
                val lp = runCatching { cm.getLinkProperties(net) }.getOrNull()
                if (caps != null) capsByNet[net] = caps
                if (lp != null) lpByNet[net] = lp
                val isVpn = caps?.hasTransport(android.net.NetworkCapabilities.TRANSPORT_VPN) == true ||
                    (caps != null && !caps.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_NOT_VPN)) ||
                    (caps != null && !caps.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_NOT_RESTRICTED))
                val hasInternet = caps != null &&
                    caps.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_INTERNET) &&
                    caps.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_NOT_VPN) &&
                    !caps.hasTransport(android.net.NetworkCapabilities.TRANSPORT_VPN)
                val isValidated = !isVpn &&
                    caps?.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_VALIDATED) == true
                val rank = when {
                    caps == null -> TRANSPORT_RANK_OTHER
                    caps.hasTransport(android.net.NetworkCapabilities.TRANSPORT_ETHERNET) -> TRANSPORT_RANK_ETHERNET
                    caps.hasTransport(android.net.NetworkCapabilities.TRANSPORT_WIFI) -> TRANSPORT_RANK_WIFI
                    else -> TRANSPORT_RANK_OTHER
                }
                UnderlyingCandidate(
                    network = net,
                    isVpn = isVpn,
                    hasInternet = hasInternet,
                    hasDefaultRoute = lp?.routes?.any { it.isDefaultRoute } == true,
                    hasAddress = lp?.linkAddresses?.isNotEmpty() == true,
                    transportRank = rank,
                    isValidated = isValidated,
                )
            }
            val chosen = pickPhysicalUnderlying(active, candidates) ?: return@runCatching null
            val caps = capsByNet[chosen] ?: return@runCatching null
            if (caps.hasTransport(android.net.NetworkCapabilities.TRANSPORT_CELLULAR)) {
                return@runCatching "cell"
            }
            val kind = when {
                caps.hasTransport(android.net.NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
                caps.hasTransport(android.net.NetworkCapabilities.TRANSPORT_ETHERNET) -> "eth"
                else -> "other"
            }
            val metered = !caps.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_NOT_METERED)
            val lp = lpByNet[chosen]
            val iface = lp?.interfaceName.orEmpty()
            val v4Subnets = ArrayList<String>()
            val v6Prefixes = ArrayList<String>()
            lp?.linkAddresses?.forEach { la ->
                val raw = la.address.address
                if (raw.size == 4) {
                    ipv4SubnetOf(raw, la.prefixLength)?.let { v4Subnets.add(it) }
                } else if (raw.size == 16) {
                    ipv6Prefix64Of(raw, la.prefixLength)?.let { v6Prefixes.add(it) }
                }
            }
            val v4Gateways = ArrayList<String>()
            lp?.routes?.forEach { r ->
                val gw = r.gateway
                if (r.isDefaultRoute && gw is java.net.Inet4Address && !gw.isAnyLocalAddress) {
                    gw.hostAddress?.let { v4Gateways.add(it) }
                }
            }
            val v4Dns = ArrayList<String>()
            lp?.dnsServers?.forEach { dns ->
                if (dns is java.net.Inet4Address) {
                    usablePhysicalDnsServer(dns.hostAddress)?.let { v4Dns.add(it) }
                }
            }
            physicalNetworkTagOf(
                kind = kind,
                metered = metered,
                iface = iface,
                ipv4Subnets = v4Subnets,
                ipv4Gateways = v4Gateways,
                ipv4Dns = v4Dns,
                ipv6Prefixes = v6Prefixes,
            )
        }.getOrNull()

        const val BROADCAST_ACTION_DISCONNECT = "com.keqdis.vpn.NOTIF_DISCONNECT"

        const val BROADCAST_VPN_STATUS_CHANGED = "com.keqdis.vpn.STATUS_CHANGED"

        const val PREFS_QS = "keqdis_vpn_prefs"
        const val KEY_QS_STATUS = "qs_status"

        // Поле в памяти процесса: запись в prefs переживает его смерть, и после убийства приложения там оставался
        // connected, плитка верила ей и на нажатие слала стоп. Поле же с каждым запуском начинается с disconnected
        @JvmStatic
        @Volatile
        var liveStatus: String = "disconnected"
            private set

        // часы виджета идут от этой отметки сами, без обновлений. elapsedRealtime: Chronometer считает по нему
        @JvmStatic
        @Volatile
        var connectedSince: Long = 0L
            private set

        // по нему плитка и виджет узнают, что прошивка проглотила старт: onStartCommand тогда не приходит вовсе
        @JvmStatic
        @Volatile
        var startAcceptedAt: Long = 0L
            private set

        // для сторожа автовыбора, -1 пока сеть не слушаем; по счётчику смен он узнаёт новую сеть и кончает паузу
        @JvmStatic
        @Volatile
        var physicalNetworks: Int = -1
            private set
        @JvmStatic
        @Volatile
        var networkChanges: Int = 0
            private set
        const val KEY_QS_ERROR = "qs_error"
        const val KEY_QS_LAST_XRAY_CONFIG = "qs_last_xray_config"
        const val KEY_QS_LAST_SOCKS_USERNAME = "qs_last_socks_username"
        const val KEY_QS_LAST_SOCKS_PASSWORD = "qs_last_socks_password"
        const val KEY_CORE_SOCKS_USERNAME = "core_socks_username"
        const val KEY_CORE_SOCKS_PASSWORD = "core_socks_password"
        const val KEY_QS_LAST_SOCKS_PORT = "qs_last_socks_port"
        const val KEY_QS_LAST_BACKEND = "qs_last_backend"
        const val KEY_QS_LAST_CORE_ENGINE = "qs_last_core_engine"
        const val KEY_QS_LAST_CORE_KIND = "qs_last_core_kind"
        // плитка обязана переподключаться тем же режимом, иначе из только прокси поднимала бы полноценный VPN
        const val KEY_QS_LAST_TUNNEL_MODE = "qs_last_tunnel_mode"
        const val KEY_QS_LAST_SERVER_NAME = "qs_last_server_name"
        const val KEY_QS_LAST_SERVER_ID = "qs_last_server_id"
        const val KEY_QS_LAST_EXCLUDE_PACKAGES = "qs_last_exclude_packages"
        const val KEY_QS_LAST_INCLUDE_PACKAGES = "qs_last_include_packages"

        // статус тут не годится: новый процесс чинит его в onCreate раньше onStartCommand
        const val KEY_QS_SESSION_WANTED = "qs_session_wanted"

        // имя сменено 19.11.2026: прежняя отметка ставилась и на упавший старт, и плитка навсегда уходила в окно
        const val KEY_QS_DIRECT_START_BLOCKED_ON = "qs_direct_start_blocked_on_v2"

        fun snapshotStartIntent(context: Context): Intent? {
            val snapshot = SessionSnapshot.read(
                context.getSharedPreferences(PREFS_QS, Context.MODE_PRIVATE),
            ) { File(it).exists() } ?: return null

            return Intent(context, KeqdisVpnService::class.java).apply {
                action = ACTION_START
                putExtra(EXTRA_VPN_BACKEND, snapshot.backend)
                // chain явно: иначе всплыл бы keqrnel, сохранённый старыми версиями
                putExtra(EXTRA_CORE_ENGINE, CORE_ENGINE_CHAIN)
                // режим тоже явно: иначе из только прокси поднимался бы VPN, на который может не быть разрешения
                putExtra(EXTRA_TUNNEL_MODE, snapshot.tunnelMode)
                putExtra(EXTRA_XRAY_CONFIG, snapshot.config)
                putExtra("socks_port", snapshot.socksPort)
                putStringArrayListExtra("exclude_packages", ArrayList(snapshot.exclude))
                putStringArrayListExtra("include_packages", ArrayList(snapshot.include))
                putExtra(EXTRA_SOCKS_USERNAME, snapshot.username)
                putExtra(EXTRA_SOCKS_PASSWORD, snapshot.password)
                snapshot.serverName?.let { putExtra(EXTRA_SERVER_NAME, it) }
                snapshot.serverId?.let { putExtra(EXTRA_SERVER_ID, it) }
            }
        }

        fun startsTunnel(intent: Intent): Boolean =
            sessionTunnelMode(intent.getStringExtra(EXTRA_TUNNEL_MODE)) == TUNNEL_MODE_VPN

        // подъём Wi-Fi приходит тремя событиями подряд, и каждое может увести default network;
        // устойчивое состояние наступает примерно через 2 с
        private const val HANDOVER_DEBOUNCE_MS = 2_000L

        private const val MEMORY_SNAPSHOT_TICKS = 600
    }

    // логин и пароль приходят от MainActivity, так они совпадают с записанными в конфиг ядра
    @Volatile var socksUsername: String    = ""
    @Volatile var socksPassword: String    = ""
    // с какими кредами поднято работающее ядро: socksUsername меняет и старт, который ядро не перезапустил
    @Volatile private var coreCredentials: ProxyCredentials? = null

    @Volatile private var status              = VpnRunStatus.STOPPED
    @Volatile private var currentServerName: String? = null
    @Volatile private var currentServerId: String? = null
    @Volatile private var lastXrayConfigPath: String? = null
    @Volatile private var lastSocksPort: Int = 2080
    @Volatile private var lastCoreEngine: String = CORE_ENGINE_KEQRNEL
    @Volatile private var lastCoreKind: String = CORE_KIND_XRAY
    @Volatile private var lastTunnelMode: String = TUNNEL_MODE_VPN
    @Volatile private var lastExcludePackages: List<String> = emptyList()
    @Volatile private var lastIncludePackages: List<String> = emptyList()
    @Volatile private var xrayPid:            Int                   = -1
    @Volatile private var coreStartedAt:      Long                  = 0L
    @Volatile private var quickCoreDeaths:    Int                   = 0
    @Volatile private var tunInterface:       ParcelFileDescriptor? = null
    @Volatile private var ownerServer:        ConnectionOwnerServer? = null
    @Volatile private var tunOnlySelected:    Boolean               = false
    @Volatile private var cleanupDone:       Boolean              = false
    @Volatile private var activeSocksPort:   Int                  = 2080

    @Volatile private var networkCallback: ConnectivityManager.NetworkCallback? = null
    @Volatile private var routeCallback: ConnectivityManager.NetworkCallback? = null
    private val networkWatchLock = Any()
    private val physicalWatch = PhysicalNetworkWatch<Network>()
    private val callbackTracker = CallbackNetworkTracker<Network>()
    private val cachedCaps = LinkedHashMap<Network, android.net.NetworkCapabilities>()
    private val cachedLinks = LinkedHashMap<Network, android.net.LinkProperties>()
    @Volatile private var watchStartedAt = 0L
    @Volatile private var handoverJob: Job? = null

    // без него быстрое перещёлкивание плитки пускало старт поверх ещё идущего cleanup() стопа,
    // и они дрались за pid, TUN и SOCKS-порт
    private val opMutex = Mutex()
    private val sessionSeq = AtomicLong(0)
    @Volatile private var cancelledUpToSeq = 0L
    // stopSelf(startId) не убьёт сервис, если уже пришла более новая команда
    @Volatile private var latestStartId = 0

    private val serviceScope = CoroutineScope(
        Dispatchers.IO + SupervisorJob() + CoroutineExceptionHandler { _, e ->
            NativeLog.e("KEQDIS", "Uncaught coroutine: ${e.message}", e)
        }
    )
    // смена DNS в LinkProperties бывает и без смены интерфейса: схлопываем очередь до одного обновления под opMutex
    private val dnsLinkEvents = Channel<Unit>(Channel.CONFLATED)
    @Volatile private var statusListener: StatusListener? = null
    private var startTime = 0L
    private val uploadTotal = AtomicLong(0)
    private val downloadTotal = AtomicLong(0)
    private val uploadSpeed = AtomicLong(0)
    private val downloadSpeed = AtomicLong(0)

    @Volatile private var notificationActionReceiver: BroadcastReceiver? = null

    inner class LocalBinder : Binder() {
        fun getStatus()          = status
        fun getCoreCredentials() = coreCredentials
        fun setStatusListener(l: StatusListener?) { statusListener = l }
        fun getUploadSpeed()     = uploadSpeed.get()
        fun getDownloadSpeed()   = downloadSpeed.get()
        fun getTotalUpload()     = uploadTotal.get()
        fun getTotalDownload()   = downloadTotal.get()
        fun getDurationSeconds() = if (startTime > 0) (System.currentTimeMillis() - startTime) / 1000L else 0L
        fun getXrayPid()         = xrayPid
        // текущая сессия, а не настройка: ядро меняют на ходу, а работает то, с которым подключились
        fun getCoreKind()        = lastCoreKind
        fun getTunnelMode()      = lastTunnelMode
        fun getServerName()      = currentServerName
        fun getServerId()        = currentServerId
        fun reloadMihomoConfig(
            config: String,
            serverName: String?,
            serverId: String? = null,
            done: (Boolean) -> Unit,
        ) {
            serviceScope.launch {
                val ok = this@KeqdisVpnService.reloadMihomoConfig(config, serverName, serverId)
                withContext(Dispatchers.Main) { done(ok) }
            }
        }
    }
    private val binder = LocalBinder()

    override fun onBind(intent: Intent?): IBinder? {
        // системному биндингу нужен super.onBind(), иначе onRevoke() не придёт,
        // и при перехвате VPN другим приложением сервис навсегда останется в RUNNING
        return if (intent?.action == VpnService.SERVICE_INTERFACE) super.onBind(intent) else binder
    }

    override fun onCreate() {
        super.onCreate()
        serviceScope.launch {
            for (event in dnsLinkEvents) {
                var backoff = 500L
                while (true) {
                    try {
                        if (refreshMihomoPhysicalDnsOnHandover()) break
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        NativeLog.w("KEQDIS", "DNS refresh failed: ${e.javaClass.simpleName}")
                    }
                    // последний PUT мог не дойти: не держим opMutex и на повторе собираем свежий конфиг
                    withTimeoutOrNull(backoff) { dnsLinkEvents.receive() }
                    backoff = minOf(backoff * 2, 30_000L)
                }
            }
        }
        // новый экземпляр сервиса всегда STOPPED: процесс могли убить, не дав записать последний статус,
        // и плитка висела бы в connecting; настоящему старту это не мешает, ACTION_START придёт следом
        val stale = getSharedPreferences(PREFS_QS, Context.MODE_PRIVATE)
            .getString(KEY_QS_STATUS, "disconnected")
            ?.lowercase()
        if (statusNeedsHealing(stale)) {
            NativeLog.w("KEQDIS", "onCreate: healing stale persisted status '$stale' → disconnected")
            setStatus(VpnRunStatus.STOPPED)
            syncFlutterActiveHttpInbound(null)
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        latestStartId = startId
        // Без команды сервис поднимает система после смерти процесса (START_STICKY), с action VpnService
        // так приходит Постоянный VPN. Dart не запущен, конфиг собрать некому, поэтому стартуем по снимку, как плитка
        if (intent == null || intent.action == VpnService.SERVICE_INTERFACE) {
            return runCatching { restoreSession(startId, alwaysOn = intent != null) }
                .getOrElse {
                    // упавший здесь процесс система подняла бы снова тем же путём, по кругу
                    NativeLog.e("KEQDIS", "restore failed: ${it.message}", it)
                    stopSelf(startId)
                    START_NOT_STICKY
                }
        }
        when (intent.action) {
            ACTION_TOGGLE -> {
                if (status == VpnRunStatus.RUNNING || status == VpnRunStatus.STARTING) {
                    val stopSeq = markStopRequested()
                    serviceScope.launch { stopVpn(startId, stopSeq) }
                } else if (status == VpnRunStatus.STOPPED || status == VpnRunStatus.ERROR) {
                    val seqBefore = sessionSeq.get()
                    // конфиг собирает Dart, поэтому открываем приложение
                    runCatching {
                        startActivity(
                            MainActivity.launchActionIntent(this, MainActivity.LAUNCH_ACTION_CONNECT),
                        )
                    }.onFailure {
                        NativeLog.e("KEQDIS", "ACTION_TOGGLE startActivity failed: ${it.message}", it)
                    }
                    if ((status == VpnRunStatus.STOPPED || status == VpnRunStatus.ERROR) &&
                        sessionSeq.get() == seqBefore
                    ) {
                        stopSelf(startId)
                    }
                }
                return START_NOT_STICKY
            }
            ACTION_START -> return startSession(
                intent, startId, logNote = intent.getStringExtra(EXTRA_LOG_NOTE),
            )
            ACTION_STOP -> {
                val stopSeq = markStopRequested()
                serviceScope.launch { stopVpn(startId, stopSeq) }
            }
        }
        return START_NOT_STICKY
    }

    // после перезапуска поднимаем, только если сессия должна была жить, иначе поднялось бы выключенное человеком.
    // Постоянный VPN выполняем всегда
    private fun restoreSession(startId: Int, alwaysOn: Boolean): Int {
        // пока туннель поднимается, система шлёт запуск ещё раз (Vpn.startAlwaysOnVpn)
        if (status == VpnRunStatus.RUNNING || status == VpnRunStatus.STARTING) return START_STICKY

        val wanted = getSharedPreferences(PREFS_QS, Context.MODE_PRIVATE)
            .getBoolean(KEY_QS_SESSION_WANTED, false)
        if (!alwaysOn && !wanted) {
            NativeLog.i("KEQDIS", "restore: no session was supposed to be up, staying down")
            stopSelf(startId)
            return START_NOT_STICKY
        }

        val start = snapshotStartIntent(this)
        val refusal = restoreRefusal(start?.let { startsTunnel(it) }, alwaysOn) {
            VpnService.prepare(this) != null
        }
        if (start == null || refusal != null) {
            NativeLog.w("KEQDIS", "restore (alwaysOn=$alwaysOn): $refusal")
            appendCoreLog("could not bring the VPN back: $refusal")
            rememberSessionWanted(false)
            stopSelf(startId)
            return START_NOT_STICKY
        }

        // сессия, поднятая не пользователем, пишет в лог, откуда взялась: так видно, почему отключилось
        val note = if (alwaysOn) {
            "started by the system always-on VPN setting"
        } else {
            "the system restarted the VPN after the app process died " +
                "(${ProcessExits.describeLast(this) ?: "no exit record"}), reconnecting"
        }
        return startSession(start, startId, logNote = note)
    }

    private fun startSession(intent: Intent, startId: Int, logNote: String? = null): Int {
        val backend = intent.getStringExtra(EXTRA_VPN_BACKEND) ?: VPN_BACKEND_XRAY
        val socksPort = intent.getIntExtra("socks_port", 2080)
        val excludePkgs = intent.getStringArrayListExtra("exclude_packages") ?: arrayListOf()
        val includePkgs = intent.getStringArrayListExtra("include_packages") ?: arrayListOf()
        currentServerName = intent.getStringExtra(EXTRA_SERVER_NAME)
        currentServerId = intent.getStringExtra(EXTRA_SERVER_ID)?.takeIf { it.isNotBlank() }
        lastSocksPort = socksPort
        lastExcludePackages = excludePkgs
        lastIncludePackages = includePkgs

        val configPath = intent.getStringExtra(EXTRA_XRAY_CONFIG) ?: run {
            NativeLog.e("KEQDIS", "onStartCommand: missing EXTRA_XRAY_CONFIG")
            abortBeforeSessionStart(startId)
            return START_NOT_STICKY
        }
        val user = intent.getStringExtra(EXTRA_SOCKS_USERNAME)
        val pass = intent.getStringExtra(EXTRA_SOCKS_PASSWORD)
        if (user.isNullOrEmpty() || pass.isNullOrEmpty()) {
            NativeLog.e("KEQDIS", "onStartCommand: SOCKS5 credentials missing in Intent — aborting start")
            abortBeforeSessionStart(startId)
            return START_NOT_STICKY
        }
        socksUsername = user
        socksPassword = pass
        clearErrorNotification()

        val coreEngine = intent.getStringExtra(EXTRA_CORE_ENGINE) ?: CORE_ENGINE_CHAIN
        lastCoreEngine = coreEngine

        // ядро запоминаем рядом с configPath: конфиг mihomo libxray не разберёт, и плитка падала в ERROR
        val coreKind =
            if (backend == VPN_BACKEND_MIHOMO) CORE_KIND_MIHOMO else CORE_KIND_XRAY
        lastCoreKind = coreKind

        val tunnelMode = sessionTunnelMode(intent.getStringExtra(EXTRA_TUNNEL_MODE))
        lastTunnelMode = tunnelMode

        NativeLog.i(
            "KEQDIS",
            "onStartCommand: backend=$backend core=$coreKind engine=$coreEngine config=$configPath"
        )
        lastXrayConfigPath = configPath

        runCatching {
            SessionSnapshot(
                backend = backend,
                tunnelMode = tunnelMode,
                config = configPath,
                socksPort = socksPort,
                exclude = excludePkgs.toSet(),
                include = includePkgs.toSet(),
                username = socksUsername,
                password = socksPassword,
                serverName = currentServerName,
                serverId = currentServerId,
            ).writeTo(getSharedPreferences(PREFS_QS, Context.MODE_PRIVATE).edit())
                .putString(KEY_QS_LAST_CORE_ENGINE, coreEngine)
                .putString(KEY_QS_LAST_CORE_KIND, coreKind)
                .apply()
        }

        val seq = sessionSeq.incrementAndGet()
        cleanupDone = false
        registerNotificationReceiver()
        try {
            startForeground(
                NOTIFICATION_ID,
                buildControlNotification(getString(R.string.notif_status_connecting), isConnected = false, isTransitioning = true)
            )
        } catch (e: Exception) {
            // после перезапуска системой foreground разрешает исключение REASON_OP_ACTIVATE_VPN, но прошивка вправе
            // его не признать; необработанный отказ уронил бы процесс, и система поднимала бы его снова
            NativeLog.e("KEQDIS", "startForeground refused: $e")
            appendCoreLog("the system did not let the VPN run in the foreground: ${e.message}")
            if (sessionSeq.get() == seq) {
                unregisterNotificationReceiver()
                stopSelf(startId)
            }
            return START_NOT_STICKY
        }

        startAcceptedAt = android.os.SystemClock.elapsedRealtime()

        // Плитка видит старт раньше, чем status за opMutex. setStatus() звать нельзя: STARTING в status принимается
        // за повторный старт. Ставим только с холодного состояния, иначе плитка откатилась бы с подключено
        if (status == VpnRunStatus.STOPPED || status == VpnRunStatus.ERROR) {
            liveStatus = "connecting"
        }

        serviceScope.launch {
            startGuarded(startId, seq) {
                startVpnWithXray(
                    startId, seq, configPath, socksPort, excludePkgs, includePkgs,
                    socksNoAuth = false, coreEngine = coreEngine, coreKind = coreKind,
                    tunnelMode = tunnelMode, logNote = logNote,
                )
            }
        }
        // убитый процесс Android поднимет и позовёт без команды, и сессия восстановится сама;
        // с NOT_STICKY туннель пропадал до ручного подключения
        return START_STICKY
    }

    private fun markStopRequested(): Long {
        val seq = sessionSeq.get()
        cancelledUpToSeq = seq
        return seq
    }

    private fun isActiveSession(seq: Long): Boolean =
        isActiveSessionSeq(seq, sessionSeq.get(), cancelledUpToSeq)

    private fun syncFlutterActiveHttpInbound(inbound: ActiveHttpInbound?) {
        runCatching {
            applyActiveHttpInboundToPrefs(
                getSharedPreferences(FLUTTER_PREFS_NAME, Context.MODE_PRIVATE),
                inbound,
            )
        }
    }

    // копия в prefs для MainActivity, пока binder не привязан
    private fun rememberCoreCredentials(creds: ProxyCredentials?) {
        coreCredentials = creds
        runCatching {
            getSharedPreferences(PREFS_QS, Context.MODE_PRIVATE)
                .edit()
                .putString(KEY_CORE_SOCKS_USERNAME, creds?.username ?: "")
                .putString(KEY_CORE_SOCKS_PASSWORD, creds?.password ?: "")
                .apply()
        }
    }

    private fun rememberSessionWanted(wanted: Boolean) {
        runCatching {
            getSharedPreferences(PREFS_QS, Context.MODE_PRIVATE)
                .edit()
                .putBoolean(KEY_QS_SESSION_WANTED, wanted)
                .apply()
        }
    }

    override fun onRevoke() {
        val stopSeq = markStopRequested()
        serviceScope.launch { stopVpn(stopSeq = stopSeq) }
        super.onRevoke()
    }

    override fun onConfigurationChanged(newConfig: android.content.res.Configuration) {
        super.onConfigurationChanged(newConfig)
        if (Build.VERSION.SDK_INT < 31) HomeWidget.refresh(this)
    }

    override fun onDestroy() {
        // полный cleanup() тут был бы runBlocking на main thread, то есть ANR. ветка только для убийства без stopVpn()
        if (!cleanupDone) {
            runCatching { stopNetworkWatch() }
            runCatching { ownerServer?.close(); ownerServer = null }
            runCatching {
                if (xrayPid > 0) {
                    try { android.os.Process.killProcess(xrayPid) } catch (_: Exception) {}
                }
                try { tunInterface?.close() } catch (_: Exception) {}
            }
        }
        unregisterNotificationReceiver()
        serviceScope.cancel()
        super.onDestroy()
    }

    // коннект мог зависнуть навсегда (стоп держит opMutex, establish() не вернулся), и в уведомлении висело Connecting без исхода

    private suspend fun startGuarded(startId: Int, seq: Long, block: suspend () -> Unit) {
        try {
            kotlinx.coroutines.withTimeout(45_000L) { block() }
        } catch (e: kotlinx.coroutines.TimeoutCancellationException) {
            NativeLog.e("KEQDIS", "start watchdog fired: connect attempt hung")
            if (!isActiveSession(seq)) return
            setStatus(VpnRunStatus.ERROR, "Connection attempt timed out")
            // вне мьютекса: возможно, завис его владелец
            runCatching { cleanup() }
            cleanupDone = true
            syncFlutterActiveHttpInbound(null)
            runCatching { stopForeground(STOP_FOREGROUND_REMOVE) }
            showErrorNotification(getString(R.string.notif_status_timeout))
            unregisterNotificationReceiver()
            stopSelf(startId)
        }
    }

    private suspend fun startVpnWithXray(
        startId: Int,
        seq: Long,
        xrayConfigPath: String,
        socksPort: Int,
        excludePkgs: List<String>,
        includePkgs: List<String>,
        socksNoAuth: Boolean = false,
        coreEngine: String = CORE_ENGINE_CHAIN,
        coreKind: String = CORE_KIND_XRAY,
        tunnelMode: String = TUNNEL_MODE_VPN,
        logNote: String? = null,
    ) = opMutex.withLock {
        if (!isActiveSession(seq)) {
            return@withLock
        }
        cleanupDone = false
        registerNotificationReceiver()
        if (status == VpnRunStatus.RUNNING || status == VpnRunStatus.STARTING) {
            if (status == VpnRunStatus.RUNNING) {
                showControlNotification(runningNotificationBody(), isConnected = true, isTransitioning = false)
            }
            return@withLock
        }
        setStatus(VpnRunStatus.STARTING)
        // под opMutex: при смене сервера стоп и старт идут подряд, записанным должно остаться последнее
        rememberSessionWanted(true)
        quickCoreDeaths = 0
        try {
            if (!socksNoAuth && (socksUsername.isEmpty() || socksPassword.isEmpty())) {
                throw IllegalStateException("SOCKS5 credentials are empty — Intent was malformed")
            }

            // сначала ядра от прошлой жизни приложения: старое держит SOCKS-порт, и прокси приложения уходит в чужую сессию
            // с чужими кредами (rejected username/password). isPortOpen ниже этого не ловит, порт-то открыт
            if (NativeHelper.killOrphans() > 0) {
                // SIGKILL асинхронен, сокет освобождается не сразу
                var waitedFree = 0
                while (isPortOpen("127.0.0.1", socksPort) && waitedFree < 2000) {
                    delay(100); waitedFree += 100
                }
            }

            val isMihomo = coreKind == CORE_KIND_MIHOMO
            val proxyOnly = tunnelMode == TUNNEL_MODE_PROXY
            // спрашиваем конфиг, а не настройку: по нему ядро себя ведёт, и он же лежит на диске для плитки,
            // а настройка могла смениться между сборкой конфига и реконнектом
            val xrayOwnsTun = !isMihomo && !proxyOnly && xrayConfigHasTun(xrayConfigPath)

            // интерфейс раньше ядра: номер дескриптора нужен на старте. mihomo получает его в конфиге, xray в окружении
            if (isMihomo && !proxyOnly) {
                val tun = buildTunInterface(excludePkgs, includePkgs, tunIpv6(xrayConfigPath, mihomo = true))
                tunInterface = tun
                val tunRawFd = tun.fd
                injectTunFd(xrayConfigPath, tunRawFd)
                activeSocksPort = socksPort
                xrayPid = startXray(
                    getBinaryPath("libmihomo.so"),
                    xrayConfigPath,
                    coreKind,
                    tunFd = tunRawFd,
                )
            } else if (isMihomo) {
                activeSocksPort = socksPort
                xrayPid = startXray(
                    getBinaryPath("libmihomo.so"),
                    xrayConfigPath,
                    coreKind,
                )
            } else if (xrayOwnsTun) {
                val tun = buildTunInterface(excludePkgs, includePkgs, tunIpv6(xrayConfigPath, mihomo = false))
                tunInterface = tun
                val tunRawFd = tun.fd
                injectXrayTunMtu(xrayConfigPath)
                activeSocksPort = socksPort
                xrayPid = startXray(
                    getBinaryPath("libxray.so"),
                    xrayConfigPath,
                    coreKind,
                    tunFd = tunRawFd,
                )
            } else {
                // VPN без tun-инбаунда бывает, когда на диске конфиг старой версии (плитка сразу после обновления):
                // интерфейс встанет, а читать его будет некому
                if (!proxyOnly) {
                    throw IllegalStateException(
                        "Config predates the in-core tunnel — reconnect from the app once"
                    )
                }
                activeSocksPort = socksPort
                xrayPid = startXray(
                    getBinaryPath("libxray.so"),
                    xrayConfigPath,
                    coreKind,
                )
            }
            // после startXray: он начинает лог с чистого листа
            logNote?.let { appendCoreLog(it) }

            val coreName = if (isMihomo) "mihomo" else "Xray"
            var waited = 0
            while (!isPortOpen("127.0.0.1", socksPort) && waited < 10000) {
                // смерть ядра видна по /proc: после двойного fork оно нам внук, и waitpid звать некому;
                // раньше она стоила десяти секунд ожидания порта
                val pid = xrayPid
                if (pid > 0 && !File("/proc/$pid").exists())
                    throw IllegalStateException("$coreName exited on startup${coreLogTail()}")
                // шаг мелкий: всю паузу пользователь ждёт подключения
                delay(100); waited += 100
            }
            if (!isPortOpen("127.0.0.1", socksPort))
                throw IllegalStateException(
                    "$coreName SOCKS5 port $socksPort not ready${coreLogTail()}"
                )

            // открытый порт у mihomo ещё не говорит, что туннель взлетел: tun-листенер поднимается позже,
            // а его падение ядро переживает молча, и снаружи подключено без трафика
            if (isMihomo && !proxyOnly) awaitMihomoTun()

            if (proxyOnly) {
                // порт объявляем и без туннеля: на него смотрят Внутренности и плитка
                activeSocksPort = socksPort
            }

            startTime = System.currentTimeMillis()
            connectedSince = android.os.SystemClock.elapsedRealtime()
            val httpInbound = runCatching {
                extractActiveHttpInbound(
                    File(xrayConfigPath).readText(),
                    coreKind,
                    socksUsername,
                    socksPassword,
                )
            }.getOrNull()
            syncFlutterActiveHttpInbound(httpInbound)
            setStatus(VpnRunStatus.RUNNING)
            // в режиме прокси ключика VPN в статусбаре нет, без подписи непонятно, работает ли что-то
            showControlNotification(
                connectedNotificationStatus(),
                isConnected = true,
                isTransitioning = false,
            )
            startStatsLoop()
            startNetworkWatch()

        } catch (e: Exception) {
            if (e is kotlinx.coroutines.CancellationException) {
                // отмена сторожем: чистим и пробрасываем, исход покажет startGuarded
                runCatching { cleanup() }
                throw e
            }
            NativeLog.e("KEQDIS", "startVpn failed: ${e.message}", e)
            cleanup()
            if (isActiveSession(seq)) {
                cleanupDone = true
                syncFlutterActiveHttpInbound(null)
                setStatus(VpnRunStatus.ERROR, e.message)
                runCatching { stopForeground(STOP_FOREGROUND_REMOVE) }
                showErrorNotification(e.message ?: getString(R.string.notif_status_error))
                unregisterNotificationReceiver()
                stopSelf(startId)
            }
        }
    }

    private suspend fun stopVpn(startId: Int? = null, stopSeq: Long = sessionSeq.get()) = opMutex.withLock {
        val superseded = { sessionSeq.get() != stopSeq }
        if (!superseded()) {
            rememberSessionWanted(false)
            clearErrorNotification()
        }
        if (status == VpnRunStatus.STOPPED) {
            if (!superseded()) {
                // prefs могли пережить убийство процесса с connected, а startSession уже поднял foreground до opMutex
                cleanupDone = true
                setStatus(VpnRunStatus.STOPPED)
                syncFlutterActiveHttpInbound(null)
                withContext(Dispatchers.Main) {
                    runCatching { stopForeground(STOP_FOREGROUND_REMOVE) }
                }
                unregisterNotificationReceiver()
                if (startId != null) stopSelf(startId) else stopSelf()
            }
            return@withLock
        }

        // STOPPED до cleanup: плитка обновится сразу, а не после многосекундного убийства процессов
        if (!superseded()) {
            setStatus(VpnRunStatus.STOPPED)
        } else {
            status = VpnRunStatus.STOPPED
        }
        handoverJob?.cancel()
        handoverJob = null

        // cleanup() внутри мьютекса: в отдельной корутине он гонялся бы с новым стартом
        try {
            cleanup()
        } catch (e: Exception) {
            NativeLog.w("KEQDIS", "cleanup failed: ${e.message}")
        } finally {
            if (!superseded()) {
                cleanupDone = true
                syncFlutterActiveHttpInbound(null)
                withContext(Dispatchers.Main) {
                    runCatching { stopForeground(STOP_FOREGROUND_REMOVE) }
                }
                unregisterNotificationReceiver()
                if (startId != null) stopSelf(startId) else stopSelf()
            }
        }
    }

    private suspend fun cleanup() {
        stopNetworkWatch()

        try { tunInterface?.close() } catch (_: Exception) {}
        tunInterface = null

        val xPid = xrayPid
        if (xPid > 0) {
            try { android.os.Process.killProcess(xPid) } catch (_: Exception) {}
            withContext(Dispatchers.IO) {
                try {
                    withTimeout(3000) { while (File("/proc/$xPid").exists()) delay(100) }
                } catch (_: Exception) {
                    try { android.os.Process.killProcess(xPid) } catch (_: Exception) {}
                }
            }
            xrayPid = -1
        }
        ownerServer?.close()
        ownerServer = null
        lastAppliedMihomoConfig = null
        rememberCoreCredentials(null)

        // логин и пароль не сбрасываем: с ними дорабатывает запущенное ядро, они живут до следующего старта
        startTime = 0L
        connectedSince = 0L
        uploadTotal.set(0); downloadTotal.set(0)
        uploadSpeed.set(0); downloadSpeed.set(0)
    }

    // После подъёма Wi-Fi открытые соединения ядра оставались на LTE 78 с (Pixel 6a, 30.08.2026), а LTE там
    // вдесятеро медленнее. Само ядро об этом не узнает: у xray монитора сети нет, у mihomo он только с auto-route,
    // а netlink с Android 14 закрыт. registerDefaultNetworkCallback в VPN-приложении отдаёт наш же туннель,
    // поэтому NOT_VPN и порядок событий

    @Volatile private var lastAppliedMihomoConfig: String? = null

    // берём DNS только выбранной физической сети и не понижаем активный Private DNS до голого UDP-53
    private fun currentPhysicalDns(): List<String> = runCatching {
        val cm = getSystemService(ConnectivityManager::class.java) ?: return@runCatching emptyList<String>()
        val network = pickUnderlyingNetwork(cm) ?: return@runCatching emptyList<String>()
        val caps = cm.getNetworkCapabilities(network) ?: return@runCatching emptyList<String>()
        if (caps.hasTransport(android.net.NetworkCapabilities.TRANSPORT_VPN) ||
            !caps.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_NOT_VPN) ||
            !caps.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_NOT_RESTRICTED)
        ) return@runCatching emptyList<String>()
        val lp = cm.getLinkProperties(network) ?: return@runCatching emptyList<String>()
        plainPhysicalDns(
            privateDns = Build.VERSION.SDK_INT >= Build.VERSION_CODES.P &&
                (lp.isPrivateDnsActive || lp.privateDnsServerName != null),
            addresses = lp.dnsServers.mapNotNull { it.hostAddress },
        )
    }.getOrDefault(emptyList())

    private fun syncPhysicalGlobals() {
        physicalNetworks = physicalWatch.count
        networkChanges = physicalWatch.changes
    }

    private fun onPhysicalCapabilities(
        cb: ConnectivityManager.NetworkCallback,
        network: Network,
        caps: android.net.NetworkCapabilities,
    ) {
        val (target, handover) = synchronized(networkWatchLock) {
            if (routeCallback !== cb) return
            cachedCaps[network] = caps
            val isVpn = caps.hasTransport(android.net.NetworkCapabilities.TRANSPORT_VPN) ||
                !caps.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_NOT_VPN) ||
                !caps.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_NOT_RESTRICTED)
            val hasInternet = !isVpn &&
                caps.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_INTERNET)
            val isValidated = !isVpn &&
                caps.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_VALIDATED)
            val next = physicalWatch.onCapabilitiesReported(network, isVpn = isVpn, hasInternet = hasInternet)
            syncPhysicalGlobals()
            val decision = callbackTracker.onCapabilities(
                network = network,
                isVpn = isVpn,
                hasInternet = hasInternet,
                transportRank = transportRankOf(caps),
                debounceMs = HANDOVER_DEBOUNCE_MS,
                isValidated = isValidated,
            )
            (decision.bestUnderlying ?: next) to decision.shouldHandover
        }
        if (target != null) lastPrimaryUnderlying = target
        syncExplicitUnderlying(target)
        if (handover) scheduleHandover(network, target)
    }

    private fun onPhysicalLinkProperties(
        cb: ConnectivityManager.NetworkCallback,
        network: Network,
        lp: android.net.LinkProperties,
    ) {
        val target = synchronized(networkWatchLock) {
            if (routeCallback !== cb) return
            cachedLinks[network] = lp
            val hasDefault = lp.routes.any { it.isDefaultRoute }
            val hasAddress = lp.linkAddresses.isNotEmpty()
            val dns = lp.dnsServers.mapNotNull { it.hostAddress }
            val next = physicalWatch.onLinkPropertiesReported(network, hasDefault, hasAddress, dns)
            syncPhysicalGlobals()
            callbackTracker.onLinkProperties(network, hasDefault, hasAddress) ?: next
        }
        if (target != null) lastPrimaryUnderlying = target
        syncExplicitUnderlying(target)
        if (lastCoreKind == CORE_KIND_MIHOMO) dnsLinkEvents.trySend(Unit)
    }

    private fun onInternetCapabilitiesChanged(
        cb: ConnectivityManager.NetworkCallback,
        network: Network,
        caps: android.net.NetworkCapabilities,
    ) {
        val (best, handover) = synchronized(networkWatchLock) {
            if (networkCallback !== cb) return
            cachedCaps[network] = caps
            val isVpn = caps.hasTransport(android.net.NetworkCapabilities.TRANSPORT_VPN) ||
                !caps.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_NOT_VPN) ||
                !caps.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_NOT_RESTRICTED)
            val hasInternet = !isVpn &&
                caps.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_INTERNET)
            val isValidated = !isVpn &&
                caps.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_VALIDATED)
            val decision = callbackTracker.onCapabilities(
                network = network,
                isVpn = isVpn,
                hasInternet = hasInternet,
                transportRank = transportRankOf(caps),
                debounceMs = HANDOVER_DEBOUNCE_MS,
                isValidated = isValidated,
            )
            decision.bestUnderlying to decision.shouldHandover
        }
        if (best != null) lastPrimaryUnderlying = best
        syncExplicitUnderlying(best)
        if (handover) scheduleHandover(network, best)
    }

    private fun onInternetLinkPropertiesChanged(
        cb: ConnectivityManager.NetworkCallback,
        network: Network,
        lp: android.net.LinkProperties,
    ) {
        val best = synchronized(networkWatchLock) {
            if (networkCallback !== cb) return
            cachedLinks[network] = lp
            val hasDefault = lp.routes.any { it.isDefaultRoute }
            val hasAddress = lp.linkAddresses.isNotEmpty()
            callbackTracker.onLinkProperties(network, hasDefault, hasAddress)
        }
        if (best != null) lastPrimaryUnderlying = best
        syncExplicitUnderlying(best)
        if (lastCoreKind == CORE_KIND_MIHOMO) dnsLinkEvents.trySend(Unit)
    }

    private fun onPhysicalRouteLost(cb: ConnectivityManager.NetworkCallback, network: Network) {
        val best = synchronized(networkWatchLock) {
            if (routeCallback !== cb) return
            cachedCaps.remove(network)
            cachedLinks.remove(network)
            physicalWatch.onNetworkLost(network)
            syncPhysicalGlobals()
            callbackTracker.onNetworkLost(network)
        }
        lastPrimaryUnderlying = best
        syncExplicitUnderlying(best)
        if (lastCoreKind == CORE_KIND_MIHOMO) dnsLinkEvents.trySend(Unit)
    }

    private fun scheduleHandover(network: Network, best: Network?) {
        NativeLog.i("KEQDIS", "handover: network $network came up next to a live one (primary=$best)")
        val seq = sessionSeq.get()
        synchronized(networkWatchLock) {
            handoverJob?.cancel()
            handoverJob = serviceScope.launch {
                delay(HANDOVER_DEBOUNCE_MS)
                // отменяем только ожидание debounce, дойдя до перезапуска ядро уже не рвём
                synchronized(networkWatchLock) {
                    if (handoverJob !== coroutineContext[Job]) return@launch
                    handoverJob = null
                }
                if (isActiveSession(seq)) resetCoreConnections(seq)
            }
        }
    }

    @Volatile private var lastPrimaryUnderlying: Network? = null

    private fun startNetworkWatch() {
        val cm = getSystemService(ConnectivityManager::class.java) ?: return
        synchronized(networkWatchLock) {
            if (networkCallback != null || routeCallback != null) return
            cachedCaps.clear()
            cachedLinks.clear()
            callbackTracker.reset()
            physicalWatch.reset()
            syncPhysicalGlobals()
            lastPrimaryUnderlying = pickUnderlyingNetwork(cm)
            val cb = object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) = onPhysicalNetworkUp(this, network)
                override fun onCapabilitiesChanged(network: Network, caps: android.net.NetworkCapabilities) =
                    onInternetCapabilitiesChanged(this, network, caps)
                override fun onLinkPropertiesChanged(network: Network, lp: android.net.LinkProperties) =
                    onInternetLinkPropertiesChanged(this, network, lp)
                override fun onLost(network: Network) = onPhysicalNetworkDown(this, network)
            }
            val request = android.net.NetworkRequest.Builder()
                .addCapability(android.net.NetworkCapabilities.NET_CAPABILITY_INTERNET)
                .addCapability(android.net.NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
                .build()
            watchStartedAt = System.currentTimeMillis()
            runCatching { cm.registerNetworkCallback(request, cb) }
                .onSuccess { networkCallback = cb }
                .onFailure { NativeLog.w("KEQDIS", "network watch: register failed: ${it.message}") }

            val routeCb = object : ConnectivityManager.NetworkCallback() {
                override fun onCapabilitiesChanged(network: Network, caps: android.net.NetworkCapabilities) {
                    onPhysicalCapabilities(this, network, caps)
                }

                override fun onLinkPropertiesChanged(network: Network, lp: android.net.LinkProperties) {
                    onPhysicalLinkProperties(this, network, lp)
                }

                override fun onLost(network: Network) {
                    onPhysicalRouteLost(this, network)
                }
            }
            val routeRequest = android.net.NetworkRequest.Builder()
                .addCapability(android.net.NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
                .build()
            runCatching { cm.registerNetworkCallback(routeRequest, routeCb) }
                .onSuccess { routeCallback = routeCb }
                .onFailure { NativeLog.w("KEQDIS", "route watch: register failed: ${it.message}") }
        }
    }

    // отложенный сброс тут не отменяем: сюда приходят и из самого сброса, отмена прервала бы текущую корутину
    private fun stopNetworkWatch() {
        val cm = getSystemService(ConnectivityManager::class.java)
        synchronized(networkWatchLock) {
            networkCallback?.let { cb ->
                runCatching { cm?.unregisterNetworkCallback(cb) }
            }
            networkCallback = null
            routeCallback?.let { cb ->
                runCatching { cm?.unregisterNetworkCallback(cb) }
            }
            routeCallback = null
            cachedCaps.clear()
            cachedLinks.clear()
            callbackTracker.reset()
            physicalWatch.reset()
            syncPhysicalGlobals()
            watchStartedAt = 0L
            lastPrimaryUnderlying = null
        }
        hyperOsUnderlyingNet = null
    }

    // переезд только когда рядом уже была живая сеть: старая никуда не делась, и её соединения рвать нам
    private fun onPhysicalNetworkUp(cb: ConnectivityManager.NetworkCallback, network: Network) {
        val decision = synchronized(networkWatchLock) {
            if (networkCallback !== cb) return
            val other = physicalWatch.onInternetAvailable(network)
            syncPhysicalGlobals()
            val elapsed = System.currentTimeMillis() - watchStartedAt
            callbackTracker.onInternetAvailable(network, other, elapsed, HANDOVER_DEBOUNCE_MS)
        }
        val best = decision.bestUnderlying ?: network
        lastPrimaryUnderlying = best
        syncExplicitUnderlying(best)
        if (decision.shouldHandover) scheduleHandover(network, best)
    }

    // сокеты ушли вместе с сетью; забываем её, иначе её возвращение не сочтётся переездом
    private fun onPhysicalNetworkDown(cb: ConnectivityManager.NetworkCallback, network: Network) {
        val best = synchronized(networkWatchLock) {
            if (networkCallback !== cb) return
            val next = physicalWatch.onInternetLost(network)
            syncPhysicalGlobals()
            callbackTracker.onInternetLost(network) ?: next
        }
        lastPrimaryUnderlying = best
        syncExplicitUnderlying(best)
        if (lastCoreKind == CORE_KIND_MIHOMO) dnsLinkEvents.trySend(Unit)
    }

    // У mihomo есть DELETE /connections, и статус даже не мигнёт. У xray такой команды нет: rmo и sib проверены
    // на живом ядре, установленные соединения переживают оба, поэтому xray перезапускаем, секунда простоя
    // против полутора минут
    private suspend fun resetCoreConnections(seq: Long) {
        if (status != VpnRunStatus.RUNNING) return

        if (lastCoreKind == CORE_KIND_MIHOMO) {
            if (!refreshMihomoPhysicalDnsOnHandover()) dnsLinkEvents.trySend(Unit)
            if (!isActiveSession(seq)) return
            flushMihomoDnsCache()
            if (!isActiveSession(seq)) return
            if (closeMihomoConnections()) {
                NativeLog.i("KEQDIS", "handover: mihomo connections closed via API")
            } else {
                // сорванный рестарт дороже медленной минуты
                NativeLog.w("KEQDIS", "handover: mihomo API did not answer, leaving connections as is")
            }
            return
        }

        restartCoreAfterHandover(seq)
    }

    private suspend fun refreshMihomoPhysicalDnsOnHandover(): Boolean = opMutex.withLock {
        if (status != VpnRunStatus.RUNNING || lastCoreKind != CORE_KIND_MIHOMO) return@withLock true
        val path = lastXrayConfigPath ?: return@withLock true
        val raw = withContext(Dispatchers.IO) { runCatching { File(path).readText() }.getOrNull() }
            ?: return@withLock false
        val (port, secret) = mihomoApiCredentials(raw) ?: return@withLock true
        val withDns = mihomoConfigWithPhysicalDns(raw, currentPhysicalDns())
        val raised = mihomoSessionLogLevel(withDns)
        val finalText = raised?.config ?: withDns
        if (!shouldApplyMihomoHandoverConfig(lastAppliedMihomoConfig, finalText)) return@withLock true
        // таймаут ответа не гарантирует отказ PUT: цепочка A -> SERVFAIL -> A требует повторной отправки
        lastAppliedMihomoConfig = null
        if (!withContext(Dispatchers.IO) { putMihomoConfig(port, secret, finalText) }) return@withLock false
        lastAppliedMihomoConfig = finalText
        withContext(Dispatchers.IO) {
            runCatching { File(File(path).parentFile, "mihomo_session_run.yaml").writeText(finalText) }
        }
        true
    }

    private suspend fun flushMihomoDnsCache(): Boolean = withContext(Dispatchers.IO) {
        val creds = mihomoApiCredentials() ?: return@withContext false
        val (port, secret) = creds
        runCatching {
            val conn = (URL("http://127.0.0.1:$port/cache/dns/flush").openConnection() as HttpURLConnection)
                .apply {
                    requestMethod = "POST"
                    setRequestProperty("Authorization", "Bearer $secret")
                    connectTimeout = 1500
                    readTimeout = 1500
                }
            try { conn.responseCode in 200..299 } finally { conn.disconnect() }
        }.getOrDefault(false)
    }

    private suspend fun closeMihomoConnections(): Boolean = withContext(Dispatchers.IO) {
        val creds = mihomoApiCredentials() ?: return@withContext false
        val (port, secret) = creds
        runCatching {
            val conn = (URL("http://127.0.0.1:$port/connections").openConnection() as HttpURLConnection)
                .apply {
                    requestMethod = "DELETE"
                    setRequestProperty("Authorization", "Bearer $secret")
                    connectTimeout = 1500
                    readTimeout = 1500
                }
            try { conn.responseCode in 200..299 } finally { conn.disconnect() }
        }.getOrDefault(false)
    }

    // смена сервера без пересборки туннеля: ApplyConfig в mihomo не трогает TUN при том же tun, интерфейс и fd прежние;
    // при false Dart меняет сервер по-старому, остановкой и запуском
    private suspend fun reloadMihomoConfig(
        config: String,
        serverName: String?,
        serverId: String? = null,
    ): Boolean = opMutex.withLock {
        if (status != VpnRunStatus.RUNNING || lastCoreKind != CORE_KIND_MIHOMO) return@withLock false
        val path = lastXrayConfigPath ?: return@withLock false
        val (port, secret) = mihomoApiCredentials() ?: return@withLock false
        val tunFd = tunInterface?.fd
        val text = runCatching {
            if (tunFd != null) mihomoConfigWithTunFd(config, tunFd) else config
        }.getOrElse {
            NativeLog.w("KEQDIS", "mihomo reload: ${it.message}")
            return@withLock false
        }
        val withDns = mihomoConfigWithPhysicalDns(text, currentPhysicalDns())
        val raised = mihomoSessionLogLevel(withDns)
        val finalText = raised?.config ?: withDns
        if (!withContext(Dispatchers.IO) { putMihomoConfig(port, secret, finalText) }) return@withLock false
        lastAppliedMihomoConfig = finalText
        NativeHelper.setCoreLogLevel(raised?.floor ?: 0)
        // ядро, поднятое заново после смерти или смены сети, и плитка читают конфиг из этого файла
        runCatching {
            File(path).writeText(text)
            File(File(path).parentFile, "mihomo_session_run.yaml").writeText(finalText)
        }.onFailure {
            NativeLog.w("KEQDIS", "mihomo reload: config not saved, reconnecting")
            return@withLock false
        }
        if (!closeMihomoConnections()) return@withLock false
        currentServerName = serverName
        currentServerId = serverId?.takeIf { it.isNotBlank() }
        getSharedPreferences(PREFS_QS, Context.MODE_PRIVATE).edit()
            .putString(KEY_QS_LAST_SERVER_NAME, serverName)
            .putString(KEY_QS_LAST_SERVER_ID, currentServerId)
            .apply()
        syncFlutterActiveHttpInbound(
            extractActiveHttpInbound(finalText, CORE_KIND_MIHOMO, socksUsername, socksPassword),
        )
        showControlNotification(runningNotificationBody(), isConnected = true, isTransitioning = false)
        HomeWidget.refresh(this)
        NativeLog.i("KEQDIS", "mihomo reload: server switched in place")
        true
    }

    private fun putMihomoConfig(port: Int, secret: String, text: String): Boolean = runCatching {
        val body = org.json.JSONObject().put("payload", text).toString().toByteArray(Charsets.UTF_8)
        val conn = (URL("http://127.0.0.1:$port/configs?force=true").openConnection() as HttpURLConnection)
            .apply {
                requestMethod = "PUT"
                doOutput = true
                setRequestProperty("Authorization", "Bearer $secret")
                setRequestProperty("Content-Type", "application/json")
                connectTimeout = 1500
                // разбор конфига и правил на слабом телефоне занимает секунды
                readTimeout = 15000
            }
        try {
            conn.outputStream.use { it.write(body) }
            val code = conn.responseCode
            if (code !in 200..299) {
                val reason = conn.errorStream?.bufferedReader()?.use { it.readText() }
                NativeLog.w("KEQDIS", "mihomo reload: HTTP $code ${reason?.take(300)}")
            }
            code in 200..299
        } finally {
            conn.disconnect()
        }
    }.getOrElse {
        NativeLog.w("KEQDIS", "mihomo reload failed: ${it.message}")
        false
    }

    // источник тот же, что у MainActivity.getMihomoApi, и единственный: сессию из плитки поднимает сервис
    private fun mihomoApiCredentials(raw: String? = null): Pair<Int, String>? = runCatching {
        val path = lastXrayConfigPath ?: return@runCatching null
        val json = org.json.JSONObject(raw ?: File(path).readText(Charsets.UTF_8))
        mihomoApiOf(json.optString("external-controller"), json.optString("secret"))
    }.getOrNull()

    private suspend fun restartCoreAfterHandover(seq: Long) = opMutex.withLock {
        if (!isActiveSession(seq) || status != VpnRunStatus.RUNNING) return@withLock
        val config = lastXrayConfigPath ?: return@withLock
        val previousPid = xrayPid
        if (previousPid <= 0) return@withLock

        try {
            // обнулить до убийства: монитор сверяет pid с xrayPid и принял бы перезапуск за смерть ядра
            xrayPid = -1
            runCatching { android.os.Process.killProcess(previousPid) }
            withTimeoutOrNull(3000) {
                while (File("/proc/$previousPid").exists()) delay(100)
            }
            relaunchCore(config)
            NativeLog.i("KEQDIS", "handover: core restarted pid=$xrayPid")
        } catch (e: Exception) {
            if (e is CancellationException) throw e
            // дальше сессия нежизнеспособна, ведём себя как монитор при падении ядра
            NativeLog.e("KEQDIS", "handover: core restart failed: ${e.message}", e)
            setStatus(VpnRunStatus.ERROR, "Core restart after network change failed")
            cleanup()
            cleanupDone = true
            syncFlutterActiveHttpInbound(null)
            withContext(Dispatchers.Main) { runCatching { stopForeground(STOP_FOREGROUND_REMOVE) } }
            unregisterNotificationReceiver()
            showErrorNotification(getString(R.string.notif_status_error))
        }
    }

    // интерфейс не трогаем, иначе система покажет разрыв VPN. дескриптор жил в убитом процессе, новому ядру отдаём заново
    private suspend fun relaunchCore(config: String) {
        val port = activeSocksPort
        var waitedFree = 0
        while (isPortOpen("127.0.0.1", port) && waitedFree < 2000) {
            delay(100); waitedFree += 100
        }

        // без дескриптора ядро считает туннелем fd 0, свой stdin: порт слушается, подключено, а из туннеля не читает
        // никто; у mihomo номер уже в конфиге с injectTunFd, интерфейс прежний
        val isMihomo = lastCoreKind == CORE_KIND_MIHOMO
        val tunFd = tunInterface?.takeIf { isMihomo || xrayConfigHasTun(config) }?.fd ?: -1
        // лог не обнулялся, вердикт прошлого ядра в нём лежит, смотрим только новое
        val logFrom = File(filesDir, CORE_LOG_FILE).length()
        xrayPid = startXray(
            getBinaryPath(if (isMihomo) "libmihomo.so" else "libxray.so"),
            config,
            lastCoreKind,
            tunFd = tunFd,
            freshLog = false,
        )

        var waited = 0
        while (!isPortOpen("127.0.0.1", port) && waited < 10000) {
            delay(300); waited += 300
        }
        if (!isPortOpen("127.0.0.1", port)) {
            throw IllegalStateException("SOCKS5 port $port not ready after core restart")
        }
        if (isMihomo && tunFd >= 0) awaitMihomoTun(from = logFrom)
    }

    private fun tunIpv6(configPath: String, mihomo: Boolean): Pair<String, Int>? = runCatching {
        tunIpv6Of(File(configPath).readText(), mihomo)
    }.getOrElse {
        NativeLog.w("KEQDIS", "tunIpv6: ${it.message}")
        null
    }

    private fun buildTunInterface(
        exc: List<String>,
        inc: List<String>,
        ipv6: Pair<String, Int>? = null,
    ): ParcelFileDescriptor {
        val b = Builder()
            .setMtu(TUN_MTU)
            .addAddress(TUN_ADDRESS, TUN_PREFIX)
            .addRoute("0.0.0.0", 0)
            // Пустышка из нашей /30, а не публичный резолвер. С 8.8.8.8 Private DNS в режиме Автоматически находил DoT
            // на 853, а перехват ловит только 53, и весь системный DNS уходил мимо. Здесь на 853 отвечать некому
            .addDnsServer(TUN_DNS_ADDRESS)
            .setSession("keqdroid")
            .setBlocking(false)
        if (ipv6 != null) {
            b.addAddress(ipv6.first, ipv6.second).addRoute("::", 0)
            NativeLog.i("KEQDIS", "buildTun: IPv6 ${ipv6.first}/${ipv6.second} goes through the VPN")
        }

        // без этого VPN с target 10+ считается лимитной сетью даже на домашнем Wi-Fi. false: признак берётся у сети под туннелем
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) b.setMetered(false)

        applyAppFilter(b, inc, exc)
        applyHuaweiUnderlying(b)
        applyHyperOsUnderlying(b)

        val tun = b.establish()
        if (tun == null) {
            NativeLog.e(
                "KEQDIS",
                "buildTun: establish() returned null — " +
                        "manufacturer=${Build.MANUFACTURER} model=${Build.MODEL} " +
                        "inc=${inc.size} exc=${exc.size}",
            )
            throw IllegalStateException(
                "TUN establish() returned null on ${Build.MANUFACTURER} ${Build.MODEL}. " +
                        "Split tunneling may not be supported on this device.",
            )
        }
        return tun
    }


    // свой пакет мимо туннеля: ядро работает под нашим uid, без protect() его сокеты зациклились бы
    private fun applyAppFilter(b: Builder, inc: List<String>, exc: List<String>) {
        fun installed(action: () -> Unit): Boolean = try {
            action()
            true
        } catch (_: android.content.pm.PackageManager.NameNotFoundException) {
            NativeLog.w("KEQDIS", "buildTun: a selected package is no longer installed")
            false
        }
        tunOnlySelected = installVpnAppScope(
            self = packageName,
            onlySelected = inc.isNotEmpty(),
            selected = filterIncludeApps(packageName, inc).toList(),
            excluded = exc,
            allow = { pkg -> installed { b.addAllowedApplication(pkg) } },
            disallow = { pkg -> installed { b.addDisallowedApplication(pkg) } },
        )
    }

    // Huawei/Honor: без setUnderlyingNetworks establish() со сплитом не работает
    private fun applyHuaweiUnderlying(b: Builder) {
        if (!needsExplicitUnderlying(Build.MANUFACTURER)) return
        val manufacturer = Build.MANUFACTURER.uppercase()
        try {
            val cm = getSystemService(android.net.ConnectivityManager::class.java)
            val activeNet = pickUnderlyingNetwork(cm)
            if (activeNet != null) {
                b.setUnderlyingNetworks(arrayOf(activeNet))
            } else {
                NativeLog.w("KEQDIS", "buildTun: physical underlying network is null on $manufacturer")
            }
        } catch (e: Exception) {
            NativeLog.w("KEQDIS", "buildTun: setUnderlyingNetworks failed on $manufacturer: ${e.message}")
        }
    }

    // везде, кроме Huawei/Honor и HyperOS, подложку не трогаем: наш вызов её только ломает, так туннель и стал
    // подложкой себе; где задали руками, обновляем по двухканальному callbackTracker (включая LTE с белыми списками)
    private fun syncExplicitUnderlying(fallback: Network?) {
        if (tunInterface == null) return   // режим прокси: establish() не звался
        val explicitHuawei = needsExplicitUnderlying(Build.MANUFACTURER)
        val isHyperOs = hyperOsVersion != null
        if (!explicitHuawei && !isHyperOs) return
        val target = synchronized(networkWatchLock) {
            val chosen = callbackTracker.pickBest() ?: fallback
            if (chosen == null) {
                null
            } else {
                val vpn = cachedCaps[chosen]?.hasTransport(android.net.NetworkCapabilities.TRANSPORT_VPN) == true ||
                    physicalWatch.isKnownVpn(chosen) == true ||
                    callbackTracker.isKnownVpn(chosen) == true
                if (vpn) null else chosen
            }
        }
        if (explicitHuawei) {
            if (target != null) {
                runCatching { setUnderlyingNetworks(arrayOf(target)) }
                    .onFailure { NativeLog.w("KEQDIS", "handover: setUnderlyingNetworks failed: ${it.message}") }
            }
        } else if (isHyperOs && target != hyperOsUnderlyingNet) {
            hyperOsUnderlyingNet = target
            setHyperOsUnderlying(target)
        }
    }

    // HyperOS 4, Xiaomi 17 Ultra (20.10.2026): без подложки исключённые из VPN приложения через пару минут виснут,
    // с ней работают, как в Incy. ro.mi.os.version.name OS2.0 и code 2 на POCO M6 Pro, code 4 на HyperOS 4; бренд Xiaomi бывает и с AOSP.
    // номер сборки OS2.0.201.0... на случай, если прошивка не даст прочитать свойства; getprop, а не скрытый SystemProperties
    private val hyperOsVersion: String? by lazy {
        val props = runCatching {
            val p = ProcessBuilder("sh", "-c", "getprop ro.mi.os.version.name; getprop ro.mi.os.version.code").start()
            val out = p.inputStream.bufferedReader().use { it.readText() }
            p.waitFor()
            out.lines().map { it.trim() }
        }.getOrDefault(emptyList())
        hyperOsVersionOf(
            name = props.getOrNull(0).orEmpty(),
            code = props.getOrNull(1).orEmpty(),
            build = Build.VERSION.INCREMENTAL.orEmpty(),
            manufacturer = Build.MANUFACTURER,
            brand = Build.BRAND,
        )
    }
    @Volatile private var hyperOsUnderlyingNet: Network? = null

    private fun isPhysicalInternet(caps: android.net.NetworkCapabilities) =
        caps.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_INTERNET) &&
            caps.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_NOT_VPN) &&
            !caps.hasTransport(android.net.NetworkCapabilities.TRANSPORT_VPN)

    private fun transportRankOf(caps: android.net.NetworkCapabilities?): Int = when {
        caps == null -> TRANSPORT_RANK_OTHER
        caps.hasTransport(android.net.NetworkCapabilities.TRANSPORT_ETHERNET) -> TRANSPORT_RANK_ETHERNET
        caps.hasTransport(android.net.NetworkCapabilities.TRANSPORT_WIFI) -> TRANSPORT_RANK_WIFI
        else -> TRANSPORT_RANK_OTHER
    }

    private fun pickUnderlyingNetwork(cm: ConnectivityManager?): Network? {
        if (cm == null) return null
        @Suppress("DEPRECATION")
        val all = cm.allNetworks.toList()
        val active = cm.activeNetwork
        val nets = if (active != null && active !in all) listOf(active) + all else all
        val candidates = nets.map { net ->
            val caps = runCatching { cm.getNetworkCapabilities(net) }.getOrNull()
            val lp = runCatching { cm.getLinkProperties(net) }.getOrNull()
            val isVpn = caps?.hasTransport(android.net.NetworkCapabilities.TRANSPORT_VPN) == true ||
                (caps != null && !caps.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_NOT_VPN)) ||
                (caps != null && !caps.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_NOT_RESTRICTED))
            UnderlyingCandidate(
                network = net,
                isVpn = isVpn,
                hasInternet = caps != null && isPhysicalInternet(caps),
                hasDefaultRoute = lp?.routes?.any { it.isDefaultRoute } == true,
                hasAddress = lp?.linkAddresses?.isNotEmpty() == true,
                transportRank = transportRankOf(caps),
                isValidated = !isVpn && caps?.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_VALIDATED) == true,
            )
        }
        return pickPhysicalUnderlying(active, candidates)
    }

    private fun applyHyperOsUnderlying(b: Builder) {
        val version = hyperOsVersion ?: return
        runCatching {
            val cm = getSystemService(ConnectivityManager::class.java)
            val net = pickUnderlyingNetwork(cm)
            hyperOsUnderlyingNet = net
            if (net != null) b.setUnderlyingNetworks(arrayOf(net))
            NativeLog.i("KEQDIS", "underlying: HyperOS $version, start on ${net ?: "system default"}")
        }.onFailure { NativeLog.w("KEQDIS", "underlying: HyperOS start failed: ${it.message}") }
    }

    // null отдаёт выбор системе, а пустой массив оставил бы VPN совсем без сети
    private fun setHyperOsUnderlying(network: Network?) {
        if (tunInterface == null) return
        val applied = runCatching { setUnderlyingNetworks(network?.let { arrayOf(it) }) }.getOrDefault(false)
        NativeLog.i("KEQDIS", "underlying: $network, applied=$applied")
    }

    // Для случая, когда ядро исчезло молча: убитый процесс прощания не пишет, а logcat на Android 13+ приложению
    // закрыт. Метка времени как у core_log_line в forkexec.c; файл там открыт с O_APPEND, дописывать параллельно можно

    private fun appendCoreLog(vararg lines: String) {
        runCatching {
            val stamp = java.text.SimpleDateFormat("MM-dd HH:mm:ss ", java.util.Locale.US)
                .format(java.util.Date())
            File(filesDir, CORE_LOG_FILE)
                .appendText(lines.joinToString("") { "$stamp[keqdis] $it\n" })
        }
    }

    // port not ready ничего не говорит, ядро обычно уже вышло с жалобой на конфиг;
    // длина ограничена, потому что строка едет в уведомление
    private fun coreLogTail(maxLines: Int = 6, maxChars: Int = 600): String =
        runCatching {
            val file = File(filesDir, CORE_LOG_FILE)
            if (!file.exists() || file.length() == 0L) return@runCatching ""
            logTail(file.readLines(), maxLines, maxChars)
        }.getOrDefault("")

    // лог смотрим на оба исхода, ошибка ценна тем, что причина в ней уже названа;
    // вышедшее время не отказ: так бывает, когда ядро пишет лог мимо нас
    private suspend fun awaitMihomoTun(timeoutMs: Int = 4000, from: Long = 0L) {
        val file = File(filesDir, CORE_LOG_FILE)
        var waited = 0
        while (waited < timeoutMs) {
            val log = runCatching { textSince(file.readBytes(), from) }.getOrDefault("")
            val failure = mihomoTunFailure(log)
            if (failure != null) {
                throw IllegalStateException("mihomo did not take over the tunnel: $failure")
            }
            if (NativeHelper.tunReadyCount() > tunReadyFrom || log.contains(MIHOMO_TUN_READY)) {
                NativeLog.i("KEQDIS", "mihomo tun adapter is up")
                return
            }
            delay(100); waited += 100
        }
        NativeLog.i("KEQDIS", "mihomo tun: no verdict in the log, continuing")
    }

    private fun xrayConfigHasTun(configPath: String): Boolean = runCatching {
        xrayHasTunInbound(File(configPath).readText())
    }.getOrElse {
        NativeLog.w("KEQDIS", "xrayConfigHasTun: ${it.message}")
        false
    }

    private fun injectXrayTunMtu(configPath: String) {
        val file = File(configPath)
        file.writeText(xrayConfigWithTunMtu(file.readText()))
        NativeLog.i("KEQDIS", "xray tun: mtu=$TUN_MTU")
    }

    // Дескриптор и MTU знает только сервис; копия в Dart стала бы вторым источником числа, которое обязано совпасть.
    // Переписываем на месте: экран Соединения и плитка читают API из этого же файла
    private fun injectTunFd(configPath: String, tunFd: Int) {
        val file = File(configPath)
        file.writeText(mihomoConfigWithTunFd(file.readText(), tunFd))
        NativeLog.i("KEQDIS", "mihomo tun: fd=$tunFd mtu=$TUN_MTU")
    }

    // система вправе убить ядро, не трогая сервис: с Android 12 дочерние процессы ищутся по cgroup;
    // интерфейс при этом цел, поэтому ядро поднимаем на нём, и приложения видят секунду тишины, а не разрыв VPN
    private suspend fun reviveCore(deadPid: Int): Boolean {
        val config = lastXrayConfigPath ?: return false
        val lived = android.os.SystemClock.elapsedRealtime() - coreStartedAt
        quickCoreDeaths = quickDeathsAfter(quickCoreDeaths, lived)
        if (quickCoreDeaths >= CORE_MAX_QUICK_DEATHS) {
            appendCoreLog("the core keeps dying right after start, closing the session")
            return false
        }
        return try {
            relaunchCore(config)
            appendCoreLog("started the core again on the same tunnel, pid $xrayPid")
            NativeLog.i("KEQDIS", "[xray] pid=$deadPid revived as pid=$xrayPid")
            true
        } catch (e: Exception) {
            if (e is CancellationException) throw e
            NativeLog.e("KEQDIS", "[xray] revive of pid=$deadPid failed: ${e.message}", e)
            appendCoreLog("could not start the core again: ${e.message}")
            false
        }
    }

    // уровень до info ради счётчика отказов; пишем в копию рядом, потому что плитка и оживление стартуют
    // с исходного файла, и поднятый уровень выдал бы себя за выбор пользователя
    private fun sessionConfigFor(config: String, coreKind: String): String {
        if (coreKind == CORE_KIND_MIHOMO) return raiseMihomoLogLevel(config)
        if (coreKind != CORE_KIND_XRAY) {
            NativeHelper.setCoreLogLevel(0)
            return config
        }
        return try {
            val source = File(config)
            val raised = xraySessionLogLevel(source.readText())
            if (raised == null) {
                NativeHelper.setCoreLogLevel(0)
                return config
            }
            val run = File(source.parentFile, "xray_session_run.json")
            run.writeText(raised.config)
            NativeHelper.setCoreLogLevel(raised.floor)
            run.absolutePath
        } catch (e: Exception) {
            // не разобрали: как есть, без счётчика отказов
            NativeLog.w("KEQDIS", "session log level left as is: ${e.message}")
            NativeHelper.setCoreLogLevel(0)
            config
        }
    }

    private fun raiseMihomoLogLevel(config: String): String {
        val source = File(config)
        val original = source.readText()
        val withDns = mihomoConfigWithPhysicalDns(original, currentPhysicalDns())
        return try {
            val raised = mihomoSessionLogLevel(withDns)
            val finalText = raised?.config ?: withDns
            lastAppliedMihomoConfig = finalText
            if (raised == null && withDns == original) {
                NativeHelper.setCoreLogLevel(0)
                return config
            }
            val run = File(source.parentFile, "mihomo_session_run.yaml")
            run.writeText(finalText)
            NativeHelper.setCoreLogLevel(raised?.floor ?: 0)
            run.absolutePath
        } catch (e: Exception) {
            if (withDns != original) throw IllegalStateException("Could not apply the DNS configuration", e)
            NativeLog.w("KEQDIS", "session log level left as is: ${e.message}")
            NativeHelper.setCoreLogLevel(0)
            config
        }
    }

    // вердикт ищем только среди того, что написало текущее ядро
    private var tunReadyFrom = 0L

    private fun startXray(
        binary: String,
        config: String,
        coreKind: String = CORE_KIND_XRAY,
        tunFd: Int = -1,
        freshLog: Boolean = true,
    ): Int {
        // -1 нет бинаря, -2 нет конфига, -4 умер сразу
        XrayGeoAssets.ensure(this, filesDir)
        // свежий лог на каждую сессию; перезапуск внутри сессии его не трогает, строки до него объясняют, зачем он был
        if (freshLog) runCatching { File(filesDir, CORE_LOG_FILE).writeText("") }
        tunReadyFrom = NativeHelper.tunReadyCount()
        val owner = if (tunFd >= 0) {
            ownerServer ?: runCatching { ConnectionOwnerServer(this) }
                .onFailure { NativeLog.w("KEQDIS", "owner socket not started: ${it.message}") }
                .getOrNull()
                ?.also { ownerServer = it }
        } else {
            null
        }
        owner?.systemOutsideVpn = tunOnlySelected
        val pid = NativeHelper.startCore(
            binary, sessionConfigFor(config, coreKind), filesDir.absolutePath,
            CORE_LOG_FILE, coreKind, tunFd, owner?.name ?: "",
        )
        when {
            pid == -1 -> throw IllegalStateException("Xray binary not found: $binary")
            pid == -2 -> throw IllegalStateException("Xray config not found: $config")
            // логом, а не отсылкой к logcat: его на Android 13+ не прочесть
            pid == -4 -> throw IllegalStateException(
                "${if (coreKind == CORE_KIND_MIHOMO) "mihomo" else "Xray"} " +
                    "exited on startup${coreLogTail()}"
            )
            pid <= 0 -> throw IllegalStateException("fork() for Xray failed (pid=$pid)")
            else -> {}
        }
        NativeLog.i("KEQDIS", "Xray started pid=$pid")
        coreStartedAt = android.os.SystemClock.elapsedRealtime()
        rememberCoreCredentials(ProxyCredentials(socksUsername, socksPassword))

        val monitorPid = pid
        serviceScope.launch(Dispatchers.IO) {
            try {
                while (File("/proc/$pid").exists()) delay(500)
                NativeLog.w("KEQDIS", "[xray] pid=$pid exited")
                opMutex.withLock {
                    if ((status == VpnRunStatus.RUNNING || status == VpnRunStatus.STARTING) &&
                        monitorPid == xrayPid) {
                        appendCoreLog(
                            "core process $pid is gone, and the app did not stop it",
                            CORE_GONE_HINT,
                        )
                        xrayPid = -1  // уже мёртв, повторно в cleanup() не убиваем
                        if (status == VpnRunStatus.RUNNING && reviveCore(pid)) return@withLock
                        NativeLog.w("KEQDIS", "[xray] triggering full cleanup after unexpected exit")
                        setStatus(VpnRunStatus.ERROR, "Xray exited unexpectedly")
                        cleanup()
                        cleanupDone = true
                        syncFlutterActiveHttpInbound(null)
                        withContext(Dispatchers.Main) { runCatching { stopForeground(STOP_FOREGROUND_REMOVE) } }
                        unregisterNotificationReceiver()
                        // без stopSelf(): сервис в ERROR переиспользуется следующим стартом из плитки
                    }
                }
            } catch (e: Exception) {
                if (e !is CancellationException) NativeLog.w("KEQDIS", "[xray] exit monitor failed", e)
            }
        }
        return pid
    }

    private fun connectedNotificationStatus(): String =
        if (lastTunnelMode == TUNNEL_MODE_PROXY) {
            getString(R.string.notif_status_proxy, "127.0.0.1:$activeSocksPort")
        } else {
            getString(R.string.notif_status_connected)
        }

    private fun runningNotificationBody(): String {
        val prefs = readNotifBodyPrefs()
        val statusText = connectedNotificationStatus()
        val uptimeMs = if (startTime > 0L) (System.currentTimeMillis() - startTime).coerceAtLeast(0L) else 0L
        return notificationBody(
            showUptime = prefs.showUptime,
            showSpeed = prefs.showSpeed,
            uptimeMs = uptimeMs,
            downloadSpeed = downloadSpeed.get(),
            uploadSpeed = uploadSpeed.get(),
            connected = statusText,
            proxyPrefix = if (lastTunnelMode == TUNNEL_MODE_PROXY) statusText else null,
        )
    }

    private fun startStatsLoop() {
        serviceScope.launch {
            val uid = android.os.Process.myUid()
            var prevRx = android.net.TrafficStats.getUidRxBytes(uid).coerceAtLeast(0)
            var prevTx = android.net.TrafficStats.getUidTxBytes(uid).coerceAtLeast(0)
            var tick = 0
            val pm = getSystemService(POWER_SERVICE) as android.os.PowerManager

            while (status == VpnRunStatus.RUNNING || status == VpnRunStatus.STARTING) {
                delay(1000)
                // пятая секунда как отправная точка, дальше раз в десять минут
                if (tick % MEMORY_SNAPSHOT_TICKS == 5) logMemory()
                val rx = android.net.TrafficStats.getUidRxBytes(uid).coerceAtLeast(0)
                val tx = android.net.TrafficStats.getUidTxBytes(uid).coerceAtLeast(0)

                val deltaRx = if (rx >= prevRx) rx - prevRx else 0L
                val deltaTx = if (tx >= prevTx) tx - prevTx else 0L

                downloadTotal.addAndGet(deltaRx)
                uploadTotal.addAndGet(deltaTx)
                downloadSpeed.set(deltaRx)
                uploadSpeed.set(deltaTx)

                prevRx = rx; prevTx = tx

                // Dart-уведомление со скоростями живёт, пока жив Flutter, то есть всегда, и без обновлений застывало
                // на Connected; при погашенном экране не обновляем, 30 IPC в минуту всю ночь ни к чему
                tick++
                if (status == VpnRunStatus.RUNNING && tick % 2 == 0 && pm.isInteractive) {
                    val body = runningNotificationBody()
                    runCatching {
                        (getSystemService(NOTIFICATION_SERVICE) as NotificationManager).notify(
                            NOTIFICATION_ID,
                            buildControlNotification(body, isConnected = true, isTransitioning = false),
                        )
                    }
                }
            }
        }
    }

    private val memoryWatch = MemoryWatch()

    // процесс уже разрастался до 2,3 ГБ при VPN, и без чисел по времени не понять, чем;
    // ядро живёт своим процессом и в PSS не входит
    private fun logMemory() {
        runCatching {
            val info = android.os.Debug.MemoryInfo().also { android.os.Debug.getMemoryInfo(it) }
            val total = info.totalPss * 1024L
            val graphics = info.getMemoryStat("summary.graphics")?.toLongOrNull()?.times(1024)
            val threads = procStatusValue("self", "Threads")
            val files = File("/proc/self/fd").list()?.size
            val core = xrayPid.takeIf { it > 0 }?.let { procStatusValue("$it", "VmRSS") }
            val line = "memory: pss ${megabytes(total)} (java ${megabytes(info.dalvikPss * 1024L)}, " +
                "native ${megabytes(info.nativePss * 1024L)}" +
                (graphics?.let { ", graphics ${megabytes(it)}" } ?: "") +
                "), threads ${threads ?: "?"}, open files ${files ?: "?"}, " +
                "core ${core?.let { megabytes(it * 1024) } ?: "not running"}"

            val alarms = memoryWatch.alarms(total)
            if (alarms.isEmpty()) NativeLog.i("KEQDIS", line)
            else NativeLog.w("KEQDIS", "$line; ${alarms.joinToString(", ")}")
        }.onFailure { NativeLog.d("KEQDIS", "memory snapshot failed: ${it.message}") }
    }

    private fun procStatusValue(pid: String, key: String): Long? = runCatching {
        File("/proc/$pid/status").useLines { statusField(it, key) }
    }.getOrNull()

    // читаем прямо из FlutterSharedPreferences (JSON AppSettings под flutter.): так работает любой путь старта без extra в Intent
    private data class NotifBodyPrefs(val showUptime: Boolean, val showSpeed: Boolean)

    private fun readNotifBodyPrefs(): NotifBodyPrefs {
        return try {
            val raw = getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
                .getString("flutter.keqdis_settings", null) ?: return NotifBodyPrefs(true, true)
            val o = org.json.JSONObject(raw)
            NotifBodyPrefs(
                o.optBoolean("showUptimeInNotification", true),
                o.optBoolean("showSpeedInNotification", true),
            )
        } catch (e: Exception) {
            NotifBodyPrefs(true, true)
        }
    }

    private fun getBinaryPath(name: String): String {
        // исполнять можно только из nativeLibraryDir (apk_data_file), в filesDir и codeCacheDir execv на Android 10+ запрещён SELinux
        val bin = File(applicationInfo.nativeLibraryDir, name)
        if (!bin.exists()) throw IllegalStateException("$name not found in ${applicationInfo.nativeLibraryDir}")
        NativeLog.i("KEQDIS", "Using binary: ${bin.absolutePath}")
        return bin.absolutePath
    }

    private suspend fun isPortOpen(host: String, port: Int) = withContext(Dispatchers.IO) {
        try { Socket().use { it.connect(InetSocketAddress(host, port), 300) }; true }
        catch (_: Exception) { false }
    }

    private fun setStatus(s: VpnRunStatus, e: String? = null) {
        status = s
        val statusStr = statusName(s)
        liveStatus = statusStr
        ProcessExits.noteVpnStatus(this, statusStr)
        // оборвавшуюся ошибкой после смерти процесса не поднимаем: ошибка вернулась бы с ней, и перезапуски пошли бы по кругу
        if (s == VpnRunStatus.ERROR) rememberSessionWanted(false)

        if (s == VpnRunStatus.STOPPED || s == VpnRunStatus.RUNNING || s == VpnRunStatus.ERROR) {
            NativeLog.i("KEQDIS_QS", "setStatus: $s → statusStr=$statusStr")
        }

        runCatching {
            getSharedPreferences(PREFS_QS, Context.MODE_PRIVATE)
                .edit()
                .putString(KEY_QS_STATUS, statusStr)
                .putString(KEY_QS_ERROR, e)
                .apply()
        }

        // ContentObserver надёжнее requestListeningState(): тот работает, только пока открыта шторка
        runCatching {
            contentResolver.notifyChange(VpnStatusProvider.STATUS_URI, null)
        }.onFailure { e ->
            NativeLog.w("KEQDIS", "notifyChange failed: ${e.message}")
        }

        statusListener?.invoke(statusStr, e)

        runCatching {
            sendBroadcast(Intent().apply {
                action = BROADCAST_VPN_STATUS_CHANGED
                putExtra("status", statusStr)
                setPackage(packageName)
            })
        }.onFailure { ex ->
            NativeLog.w("KEQDIS", "broadcastStatusChange failed: ${ex.message}")
        }

        HomeWidget.refresh(this)
    }

    private fun buildControlNotification(
        text: String,
        isConnected: Boolean,
        isTransitioning: Boolean
    ): Notification {
        val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
        // каналов до Android 8 нет, и вызов ронял службу на первом же уведомлении; повторный create с тем же id
        // переименовывает канал, так он следует за языком телефона
        val channelName = getString(R.string.notif_channel_name)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            nm.getNotificationChannel(CHANNEL_ID_CONTROL)?.name?.toString() != channelName
        ) {
            nm.createNotificationChannel(
                NotificationChannel(
                    CHANNEL_ID_CONTROL,
                    channelName,
                    NotificationManager.IMPORTANCE_LOW
                ).apply {
                    description = getString(R.string.notif_channel_description)
                    setShowBadge(false)
                }
            )
        }

        val contentIntent = PendingIntent.getActivity(
            this, 0,
            Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
            },
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )

        // в заголовке только сервер: статус во второй строке, и VPN Connected над Connected его дублировал
        val title = currentServerName?.takeIf { it.isNotBlank() } ?: "VPN"

        val builder = NotificationCompat.Builder(this, CHANNEL_ID_CONTROL)
            .setContentTitle(title)
            .setContentText(text)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentIntent(contentIntent)
            .setOngoing(isConnected)
            .setAutoCancel(!isConnected)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setShowWhen(false)
            .setOnlyAlertOnce(true)

        if (!isTransitioning) {
            if (isConnected) {
                // цепочкой, а не в apply: внутри apply CodeQL не видит setPackage и считает намерение неявным
                val disconnectIntent = Intent(BROADCAST_ACTION_DISCONNECT).setPackage(packageName)
                val disconnectPending = PendingIntent.getBroadcast(
                    this, 1,
                    disconnectIntent,
                    PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
                )
                builder.addAction(
                    android.R.drawable.ic_menu_close_clear_cancel,
                    getString(R.string.notif_action_disconnect),
                    disconnectPending
                )
            } else {
                val flags = PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
                val connectPending = if (
                    !lastXrayConfigPath.isNullOrBlank() &&
                    socksUsername.isNotBlank() &&
                    socksPassword.isNotBlank()
                ) {
                    val connectIntent = Intent(this, KeqdisVpnService::class.java).apply {
                        action = ACTION_START
                        // тем же ядром: конфиг на диске написан под него
                        putExtra(
                            EXTRA_VPN_BACKEND,
                            if (lastCoreKind == CORE_KIND_MIHOMO) VPN_BACKEND_MIHOMO
                            else VPN_BACKEND_XRAY,
                        )
                        putExtra(EXTRA_CORE_ENGINE, lastCoreEngine)
                        putExtra(EXTRA_TUNNEL_MODE, lastTunnelMode)
                        putExtra(EXTRA_XRAY_CONFIG, lastXrayConfigPath)
                        putExtra("socks_port", lastSocksPort)
                        putStringArrayListExtra("exclude_packages", ArrayList(lastExcludePackages))
                        putStringArrayListExtra("include_packages", ArrayList(lastIncludePackages))
                        putExtra(EXTRA_SOCKS_USERNAME, socksUsername)
                        putExtra(EXTRA_SOCKS_PASSWORD, socksPassword)
                        currentServerName?.takeIf { it.isNotBlank() }?.let {
                            putExtra(EXTRA_SERVER_NAME, it)
                        }
                        currentServerId?.takeIf { it.isNotBlank() }?.let {
                            putExtra(EXTRA_SERVER_ID, it)
                        }
                    }
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        PendingIntent.getForegroundService(this, 2, connectIntent, flags)
                    } else {
                        PendingIntent.getService(this, 2, connectIntent, flags)
                    }
                } else {
                    PendingIntent.getActivity(
                        this,
                        2,
                        MainActivity.launchActionIntent(this, MainActivity.LAUNCH_ACTION_CONNECT),
                        flags,
                    )
                }
                builder.addAction(
                    android.R.drawable.ic_menu_send,
                    getString(R.string.notif_action_connect),
                    connectPending
                )
            }
        }

        return builder.build()
    }

    private fun showControlNotification(
        text: String,
        isConnected: Boolean,
        isTransitioning: Boolean
    ) {
        val notification = buildControlNotification(text, isConnected, isTransitioning)
        try {
            startForeground(NOTIFICATION_ID, notification)
        } catch (e: Exception) {
            NativeLog.w("KEQDIS", "showControlNotification startForeground failed: ${e.message}")
            runCatching {
                (getSystemService(NOTIFICATION_SERVICE) as NotificationManager).notify(NOTIFICATION_ID, notification)
            }
        }
    }

    // на Android 12+ после выхода из foreground звать startForeground ради ошибки нельзя, шлём обычное уведомление
    private fun showErrorNotification(text: String) {
        runCatching {
            val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
            nm.notify(
                ERROR_NOTIFICATION_ID,
                buildControlNotification(text, isConnected = false, isTransitioning = false),
            )
        }.onFailure { NativeLog.w("KEQDIS", "error notification failed: ${it.message}") }
    }

    private fun clearErrorNotification() {
        runCatching {
            (getSystemService(NOTIFICATION_SERVICE) as NotificationManager).cancel(ERROR_NOTIFICATION_ID)
        }
    }

    // сервис, поднятый через startForegroundService, обязан отметиться в startForeground до stopSelf
    private fun abortBeforeSessionStart(startId: Int) {
        runCatching {
            startForeground(
                NOTIFICATION_ID,
                buildControlNotification(getString(R.string.notif_status_error), isConnected = false, isTransitioning = false),
            )
            stopForeground(STOP_FOREGROUND_REMOVE)
        }
        stopSelf(startId)
    }

    @Synchronized
    private fun registerNotificationReceiver() {
        if (notificationActionReceiver != null) return

        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                if (intent?.action != BROADCAST_ACTION_DISCONNECT) return
                NativeLog.i("KEQDIS", "[notification] Disconnect pressed")
                val stopSeq = markStopRequested()
                serviceScope.launch { stopVpn(stopSeq = stopSeq) }
            }
        }
        notificationActionReceiver = receiver

        // до Android 13 флаг понимает только ContextCompat, иначе отключить VPN могло любое приложение
        ContextCompat.registerReceiver(
            this,
            receiver,
            IntentFilter(BROADCAST_ACTION_DISCONNECT),
            ContextCompat.RECEIVER_NOT_EXPORTED,
        )
    }

    @Synchronized
    private fun unregisterNotificationReceiver() {
        notificationActionReceiver?.let {
            try {
                unregisterReceiver(it)
            } catch (_: Exception) {}
            notificationActionReceiver = null
        }
    }
}

internal data class ActiveHttpInbound(
    val port: Int,
    val username: String,
    val password: String,
)

internal const val FLUTTER_PREFS_NAME = "FlutterSharedPreferences"
internal const val KEY_FLUTTER_ACTIVE_HTTP_PORT = "flutter.keqdis_active_http_port"
internal const val KEY_FLUTTER_ACTIVE_HTTP_USER = "flutter.keqdis_active_http_user"
internal const val KEY_FLUTTER_ACTIVE_HTTP_PASS = "flutter.keqdis_active_http_pass"

internal fun extractActiveHttpInbound(
    configText: String?,
    coreKind: String,
    fallbackUser: String = "",
    fallbackPass: String = "",
): ActiveHttpInbound? {
    val raw = configText?.trim() ?: return null
    if (raw.isEmpty()) return null
    val root = runCatching { org.json.JSONObject(raw) }.getOrNull()
    if (coreKind == KeqdisVpnService.CORE_KIND_MIHOMO) {
        if (root != null) {
            val port = root.optInt("port", 0).takeIf { it in 1..65535 }
                ?: root.optString("port").toIntOrNull()?.takeIf { it in 1..65535 }
                ?: return null
            val auth = root.optJSONArray("authentication")
            if (auth == null || auth.length() == 0) {
                return ActiveHttpInbound(port, "", "")
            }
            val first = auth.optString(0)
            val sep = first.indexOf(':')
            return if (sep > 0) {
                ActiveHttpInbound(port, first.substring(0, sep), first.substring(sep + 1))
            } else {
                ActiveHttpInbound(port, fallbackUser, fallbackPass)
            }
        }
        val port = Regex("""(?m)^port:\s*['"]?(\d+)""").find(raw)
            ?.groupValues?.getOrNull(1)?.toIntOrNull()?.takeIf { it in 1..65535 }
            ?: return null
        val hasAuth = Regex("""(?m)^authentication:""").containsMatchIn(raw)
        return if (hasAuth) ActiveHttpInbound(port, fallbackUser, fallbackPass) else ActiveHttpInbound(port, "", "")
    }
    if (root == null) return null
    val inbounds = root.optJSONArray("inbounds") ?: return null
    var chosen: org.json.JSONObject? = null
    for (i in 0 until inbounds.length()) {
        val item = inbounds.optJSONObject(i) ?: continue
        if (item.optString("protocol") != "http") continue
        if (item.optString("tag") == "http-in") {
            chosen = item
            break
        }
        val listen = item.optString("listen")
        if (chosen == null && (listen.isEmpty() || listen == "127.0.0.1")) {
            chosen = item
        }
    }
    val inbound = chosen ?: return null
    val port = inbound.optInt("port", 0).takeIf { it in 1..65535 } ?: return null
    val accounts = inbound.optJSONObject("settings")?.optJSONArray("accounts")
    if (accounts == null || accounts.length() == 0) {
        return ActiveHttpInbound(port, "", "")
    }
    val first = accounts.optJSONObject(0)
    val user = first?.optString("user").orEmpty().ifEmpty { fallbackUser }
    val pass = first?.optString("pass").orEmpty().ifEmpty { fallbackPass }
    return ActiveHttpInbound(port, user, pass)
}

// shared_preferences_android пишет setInt через putLong: putInt сломал бы getLong на чтении
internal fun applyActiveHttpInboundToPrefs(
    prefs: android.content.SharedPreferences,
    inbound: ActiveHttpInbound?,
) {
    val editor = prefs.edit()
    if (inbound == null || inbound.port !in 1..65535) {
        editor.remove(KEY_FLUTTER_ACTIVE_HTTP_PORT)
            .remove(KEY_FLUTTER_ACTIVE_HTTP_USER)
            .remove(KEY_FLUTTER_ACTIVE_HTTP_PASS)
            .apply()
        return
    }
    editor.putLong(KEY_FLUTTER_ACTIVE_HTTP_PORT, inbound.port.toLong())
    if (inbound.username.isEmpty() || inbound.password.isEmpty()) {
        editor.remove(KEY_FLUTTER_ACTIVE_HTTP_USER)
            .remove(KEY_FLUTTER_ACTIVE_HTTP_PASS)
    } else {
        editor.putString(KEY_FLUTTER_ACTIVE_HTTP_USER, inbound.username)
            .putString(KEY_FLUTTER_ACTIVE_HTTP_PASS, inbound.password)
    }
    editor.apply()
}

internal class CallbackNetworkTracker<K> {
    data class CapsSnapshot(
        val isVpn: Boolean,
        val hasInternet: Boolean,
        val transportRank: Int,
        val isValidated: Boolean = false,
    )

    data class LinkSnapshot(
        val hasDefaultRoute: Boolean,
        val hasAddress: Boolean,
    )

    private data class PendingUp(
        val hadOtherLive: Boolean,
        val elapsedMs: Long,
    )

    data class Decision<K>(
        val bestUnderlying: K?,
        val shouldHandover: Boolean,
    )

    private val capsByNet = LinkedHashMap<K, CapsSnapshot>()
    private val linkByNet = LinkedHashMap<K, LinkSnapshot>()
    private val pendingUp = LinkedHashMap<K, PendingUp>()

    fun reset() {
        capsByNet.clear()
        linkByNet.clear()
        pendingUp.clear()
    }

    fun isKnownVpn(network: K): Boolean? = capsByNet[network]?.isVpn

    fun pickBest(): K? {
        val nets = LinkedHashSet<K>(capsByNet.size + linkByNet.size)
        nets.addAll(capsByNet.keys)
        nets.addAll(linkByNet.keys)
        if (nets.isEmpty()) return null
        val candidates = nets.map { net ->
            val caps = capsByNet[net]
            val lp = linkByNet[net]
            UnderlyingCandidate(
                network = net,
                isVpn = caps?.isVpn == true,
                hasInternet = caps != null && !caps.isVpn && caps.hasInternet,
                hasDefaultRoute = lp?.hasDefaultRoute == true,
                hasAddress = lp?.hasAddress == true,
                transportRank = caps?.transportRank ?: TRANSPORT_RANK_OTHER,
                isValidated = caps != null && !caps.isVpn && caps.isValidated,
            )
        }
        return pickPhysicalUnderlying(active = null, candidates = candidates)
    }

    fun maxOtherInternetRank(exclude: K): Int {
        var best = 0
        for ((net, caps) in capsByNet) {
            if (net == exclude || caps.isVpn || !caps.hasInternet) continue
            if (caps.transportRank > best) best = caps.transportRank
        }
        return best
    }

    fun onInternetAvailable(
        network: K,
        hadOtherLive: Boolean,
        elapsedSinceWatchStartMs: Long,
        debounceMs: Long,
    ): Decision<K> {
        val existing = capsByNet[network]
        if (existing != null && !existing.isVpn && existing.hasInternet) {
            pendingUp.remove(network)
            val handover = shouldHandoverOnNetworkUp(
                newRank = existing.transportRank,
                maxOtherInternetRank = maxOtherInternetRank(network),
                hadOtherLive = hadOtherLive,
                elapsedSinceWatchStartMs = elapsedSinceWatchStartMs,
                debounceMs = debounceMs,
            )
            return Decision(bestUnderlying = pickBest() ?: network, shouldHandover = handover)
        }
        pendingUp[network] = PendingUp(hadOtherLive, elapsedSinceWatchStartMs)
        return Decision(bestUnderlying = pickBest() ?: network, shouldHandover = false)
    }

    fun onCapabilities(
        network: K,
        isVpn: Boolean,
        hasInternet: Boolean,
        transportRank: Int,
        debounceMs: Long,
        isValidated: Boolean = false,
    ): Decision<K> {
        capsByNet[network] = CapsSnapshot(
            isVpn = isVpn,
            hasInternet = hasInternet,
            transportRank = transportRank,
            isValidated = !isVpn && isValidated,
        )
        val pending = if (!isVpn && hasInternet) pendingUp.remove(network) else null
        val handover = pending != null && shouldHandoverOnNetworkUp(
            newRank = transportRank,
            maxOtherInternetRank = maxOtherInternetRank(network),
            hadOtherLive = pending.hadOtherLive,
            elapsedSinceWatchStartMs = pending.elapsedMs,
            debounceMs = debounceMs,
        )
        return Decision(bestUnderlying = pickBest(), shouldHandover = handover)
    }

    fun onLinkProperties(
        network: K,
        hasDefaultRoute: Boolean,
        hasAddress: Boolean,
    ): K? {
        linkByNet[network] = LinkSnapshot(
            hasDefaultRoute = hasDefaultRoute,
            hasAddress = hasAddress,
        )
        return pickBest()
    }

    fun onInternetLost(network: K): K? {
        pendingUp.remove(network)
        capsByNet[network]?.let { prev ->
            if (prev.hasInternet || prev.isValidated) {
                capsByNet[network] = prev.copy(hasInternet = false, isValidated = false)
            }
        }
        return pickBest()
    }

    fun onNetworkLost(network: K): K? {
        pendingUp.remove(network)
        capsByNet.remove(network)
        linkByNet.remove(network)
        return pickBest()
    }
}

internal fun isActiveSessionSeq(seq: Long, currentSeq: Long, cancelledUpToSeq: Long): Boolean =
    seq > cancelledUpToSeq && currentSeq == seq
