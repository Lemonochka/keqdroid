// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Chinese (`zh`).
class AppLocalizationsZh extends AppLocalizations {
  AppLocalizationsZh([String locale = 'zh']) : super(locale);

  @override
  String get appTitle => 'keqdroid';

  @override
  String vpnConnectedTo(Object serverName) {
    return '已连接到：$serverName';
  }

  @override
  String get vpnConnecting => '正在连接…';

  @override
  String get vpnDisconnecting => '正在断开…';

  @override
  String vpnTapToConnect(Object serverName) {
    return '点按以连接到 $serverName';
  }

  @override
  String get vpnSelectServer => '请在下方选择服务器';

  @override
  String get vpnSelectServerFirst => '请先选择服务器';

  @override
  String get updateTitle => '有可用更新';

  @override
  String get updateWhatsNew => '更新内容：';

  @override
  String get updateActionLater => '稍后';

  @override
  String get updateActionNow => '更新';

  @override
  String get updateActionCancel => '取消';

  @override
  String get updateApplying => '正在安装更新…';

  @override
  String get errorSubscriptionTitle => '订阅错误';

  @override
  String get errorConnectionPermission => '连接失败：权限';

  @override
  String get errorConnectionNetwork => '连接失败：网络';

  @override
  String get errorConnectionConfig => '连接失败：配置';

  @override
  String get errorConnectionAuth => '连接失败：认证';

  @override
  String get errorConnectionGeneric => '连接错误';

  @override
  String get errorProviderConfigTitle => '需要服务商进行配置';

  @override
  String get errorProviderNoHostsMessage => '服务商未给此订阅分配主机。';

  @override
  String get errorProviderNoHostsAction => '请打开服务商面板，添加或分配主机，然后刷新订阅。';

  @override
  String errorActionLabel(Object action) {
    return '操作：$action';
  }

  @override
  String get splitTunnelingTitle => '分应用代理';

  @override
  String get splitModeAllApps => '所有应用';

  @override
  String get splitModeSelectedOnly => '仅所选';

  @override
  String get splitModeAllExceptSelected => '除所选之外的全部';

  @override
  String get splitSearchHint => '搜索应用…';

  @override
  String get splitNoAppsFound => '未找到应用';

  @override
  String splitFailedLoadApps(Object error) {
    return '加载应用失败：$error';
  }

  @override
  String splitSelectedAppsCount(int count) {
    return '已选择 $count 个应用';
  }

  @override
  String get splitHideSystemApps => '隐藏系统应用';

  @override
  String get splitShowSystemApps => '显示系统应用';

  @override
  String get splitAddRussianAppsBypass => '将俄罗斯应用加入绕过列表';

  @override
  String get splitClear => '清除';

  @override
  String get splitNoRussianAppsFound => '在已安装应用列表中未找到俄罗斯应用';

  @override
  String get splitRussianAppsAlreadyAdded => '所有俄罗斯应用都已在绕过列表中';

  @override
  String splitAddedRussianApps(int count) {
    return '已将 $count 个俄罗斯应用加入绕过列表';
  }

  @override
  String get navServers => '服务器';

  @override
  String get navSubscriptions => '订阅';

  @override
  String get navSettings => '设置';

  @override
  String get serversEmptyTitle => '暂无服务器';

  @override
  String get serversEmptyHint => '在“订阅”标签页中添加订阅';

  @override
  String get subscriptionsTitle => '订阅';

  @override
  String get subscriptionsAddButton => '添加订阅';

  @override
  String get subscriptionsEmptyTitle => '暂无订阅';

  @override
  String get subscriptionsEmptyHint => '点按 + 以添加订阅 URL';

  @override
  String get settingsTitle => '设置';

  @override
  String get settingsThemeTitle => '外观';

  @override
  String get settingsSplitTitle => '分应用代理';

  @override
  String get settingsRoutingTitle => '路由';

  @override
  String settingsSplitConfigured(int count) {
    return '已配置 $count 个应用';
  }

  @override
  String get settingsRoutingPresetsTitle => '现成列表';

  @override
  String get settingsRoutingPresetRuTitle => '俄罗斯网站';

  @override
  String get settingsRoutingPresetIrTitle => '伊朗网站';

  @override
  String get settingsRoutingPresetAdsTitle => '广告和跟踪器';

  @override
  String get settingsRoutingDirectTitle => '直连';

  @override
  String get settingsRoutingProxyTitle => '代理';

  @override
  String get settingsRoutingBlockTitle => '阻止';

  @override
  String get settingsRoutingFinalTitle => '其他所有';

  @override
  String get settingsRoutingReconnect => '重新连接';

  @override
  String get routingCheatSheetTitle => '怎么写规则';

  @override
  String get routingCheatSheetBody => '路由读作“对象 → 内容 → 去向”。在“自定义网站”中，每一行写一个域名、IP、地理标签或列表链接，去向由路由本身选择：直连、代理或阻止。\n\n## 域名\nvk.com — 这个域名本身及其所有子域名\nru — 所有以 .ru 结尾的域名（只写这个词，不带点）\n.example.com 和 *.example.com — 与 example.com 相同\nfull:example.com — 只匹配这一个主机，不含子域名\nregexp:… — 正则表达式，确实需要复杂匹配时再用\n\n## IP 地址\n1.2.3.4 或 2001:db8::1 — 单个地址\n10.0.0.0/8 — 一整段地址（CIDR）\n\n## GeoIP：按国家\ngeoip:ru — 所有俄罗斯 IP。另有现成的列表：geoip:private（局域网）、geoip:telegram、geoip:discord、geoip:steam、geoip:aws、geoip:refilter。\n\n## GeoSite：现成的列表\ngeosite:google、geosite:netflix、geosite:telegram、geosite:category-ads-all……\n这些不是国家，而是别人已经整理好的服务分类。\n这里几乎没有国家（只有 geolocation-cn 和 geolocation-!cn），所以按国家还是要用 geoip。\n\n## 顺序\n与屏幕一致，从上到下：阻止、指定应用、所有应用。所有应用中，新建的直连路由排在代理路由之上。顺序可以调整：长按路由并上下拖动。您的服务器始终最先直连，否则会形成回环。不匹配任何路由的流量按“其他所有”这一行处理。';

  @override
  String settingsRoutingItemCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 个条目',
      one: '1 个条目',
      zero: '空',
    );
    return '$_temp0';
  }

  @override
  String get routePickEmpty => '没有当前内核可作为独立出站使用的服务器。现成配置只适用于它自己的内核，链式代理仅在 mihomo 下可用。';

  @override
  String settingsRoutingRouteCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 条路由',
      zero: '没有路由',
    );
    return '$_temp0';
  }

  @override
  String get routesSectionBlock => '阻止';

  @override
  String get routesSectionApps => '应用';

  @override
  String get routesSectionAllApps => '所有应用';

  @override
  String get routesHint => '“直连”、“代理”和“阻止”列表现在是路由。点击路由即可修改。';

  @override
  String get routesHintDismiss => '知道了';

  @override
  String get routeNew => '新建路由';

  @override
  String get routeNewSubtitle => '应用、网站或现成列表';

  @override
  String get routeNewSubtitleSites => '网站或现成列表';

  @override
  String get routeEditorTitle => '路由';

  @override
  String get routeWho => '对象';

  @override
  String get routeWhat => '内容';

  @override
  String get routeWhere => '去向';

  @override
  String get routeWhoAllSubtitle => '所有经过 VPN 的流量';

  @override
  String get routeWhoApps => '指定应用';

  @override
  String routeWhoDone(int count) {
    return '完成 · $count';
  }

  @override
  String get routeWhatAll => '所有流量';

  @override
  String get routeWhatAllSubtitle => '应用打开的一切';

  @override
  String get routeWhatSites => '自定义网站';

  @override
  String get routeWhatSitesSubtitle => '域名、IP 和列表链接';

  @override
  String routeWhatPresetValue(String name) {
    return '现成列表 · $name';
  }

  @override
  String routeWhatSitesValue(String entries) {
    return '自定义网站 · $entries';
  }

  @override
  String get routeWhereVpnSubtitle => '通过应用当前连接的服务器';

  @override
  String get routeWhereDirectSubtitle => '绕过 VPN';

  @override
  String get routeWhereBlockSubtitle => '不建立连接';

  @override
  String get routeWhereServers => '其他服务器';

  @override
  String get routeToVpn => '代理';

  @override
  String get routeToDirect => '直连';

  @override
  String get routeToBlock => '阻止';

  @override
  String get routeAllTrafficShort => '所有流量';

  @override
  String get routeDisabledShort => '已关闭';

  @override
  String get routeEnabled => '启用路由';

  @override
  String get routeDeleteConfirm => '删除此路由？';

  @override
  String get routeServerMissing => '服务器已不存在，改走代理';

  @override
  String get routeServerUnsupported => '当前内核无法使用此服务器，改走代理';

  @override
  String get routeProtocol => '协议';

  @override
  String get routeProtocolAny => '任意';

  @override
  String get routeProtocolAnySubtitle => 'TCP 和 UDP';

  @override
  String get routeProtocolTcpSubtitle => '网站、应用、下载';

  @override
  String get routeProtocolUdpSubtitle => '通话、游戏、QUIC';

  @override
  String get routePort => '端口';

  @override
  String get routePortHint => '所有端口';

  @override
  String get routePortHelp => '留空表示所有端口。可填一个、多个或范围：443, 80, 27000-27050';

  @override
  String get routePortsAll => '所有端口';

  @override
  String routePortValue(String port) {
    return '端口 $port';
  }

  @override
  String routePortsValue(String ports) {
    return '端口 $ports';
  }

  @override
  String get routePortsInvalid => '端口不是 1 到 65535 之间的数字，此路由不生效';

  @override
  String get routeAllTrafficNeedsProtocol => '所有应用的全部流量本来就走“其他所有”，请选择协议或端口';

  @override
  String get routeWhatAllProtocolSubtitle => '任意网站，但仅限所选协议';

  @override
  String get routeAppsUnsupported => '当前内核无法区分应用，此路由不生效';

  @override
  String get routeAppsNeedTun => '仅在 TUN 模式下生效';

  @override
  String get routeAppsNeedVpn => '仅在 VPN 模式下生效';

  @override
  String get routingProfileMain => '主方案';

  @override
  String get routingIgnoreProviderRules => '忽略订阅自带的规则';

  @override
  String get routingIgnoreProviderRulesHint => '仅使用自己的路由';

  @override
  String get routingIgnoreFromProvider => '忽略订阅自带的';

  @override
  String get routingIgnoreProviderRulesChip => '规则';

  @override
  String get routingIgnoreProviderDnsChip => 'DNS';

  @override
  String get routingIgnoreProviderDnsHint => '使用应用设置中的 DNS';

  @override
  String get routingProfileScopeAll => '所有订阅和手动添加的服务器';

  @override
  String get routingProfileScopeRest => '其余订阅和手动添加的服务器';

  @override
  String routingProfileRouteCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 条路由',
      zero: '无路由',
    );
    return '$_temp0';
  }

  @override
  String routingProfileFinal(String target) {
    return '其他所有 → $target';
  }

  @override
  String get routingProfileOff => '已关闭：使用主方案';

  @override
  String get routingProfileNoSubscriptions => '未关联任何订阅';

  @override
  String get routingProfileNew => '新建方案';

  @override
  String get routingProfileName => '名称';

  @override
  String get routingProfileForSubscriptions => '用于订阅';

  @override
  String routingProfileSubOnOther(String name) {
    return '当前使用方案“$name”';
  }

  @override
  String get routingProfileStartFrom => '起始内容';

  @override
  String get routingProfileStartCopy => '主方案的副本';

  @override
  String get routingProfileStartCopyHint => '相同的路由，之后再针对订阅调整';

  @override
  String get routingProfileStartEmpty => '空方案';

  @override
  String get routingProfileStartEmptyHint => '仅其他所有走 VPN';

  @override
  String get routingProfileCreate => '创建';

  @override
  String get routingProfileNoSubscriptionsYet => '暂无订阅：方案作用于订阅中的服务器';

  @override
  String get routingProfileRenameTitle => '重命名方案';

  @override
  String get routingProfileSubscriptions => '订阅';

  @override
  String routingProfileDeleteConfirm(String name) {
    return '删除方案“$name”？其订阅将改用主方案。';
  }

  @override
  String routeSplitExcluded(String apps) {
    return '分应用代理让 $apps 绕过 VPN';
  }

  @override
  String get routeRefilterUnmatched => '“其他所有”现在走直连';

  @override
  String settingsRoutingLinkDomains(int count, String formatted) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '来自链接的 $formatted 个域名',
    );
    return '$_temp0';
  }

  @override
  String settingsRoutingCountWithLinks(String items, String links) {
    return '$items，$links';
  }

  @override
  String ruleListDomainCount(int count, String formatted) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$formatted 个域名',
    );
    return '$_temp0';
  }

  @override
  String ruleListLoaded(String host, String domains, String when) {
    return '$host：$domains，$when更新';
  }

  @override
  String ruleListLoadedStale(String host, String domains, String when) {
    return '$host：$domains，$when更新；最新版本下载失败';
  }

  @override
  String ruleListLoading(String host) {
    return '$host：正在下载…';
  }

  @override
  String ruleListFailedNetwork(String host) {
    return '$host：下载失败，将在下次连接时重试';
  }

  @override
  String ruleListFailedInsecure(String host) {
    return '$host：链接必须以 https 开头';
  }

  @override
  String ruleListFailedHttp(String host, int code) {
    return '$host：服务器返回 $code';
  }

  @override
  String ruleListFailedTooLarge(String host) {
    return '$host：文件超过 30 MB';
  }

  @override
  String ruleListFailedEmpty(String host) {
    return '$host：文件中没有域名';
  }

  @override
  String ruleListMemoryWarning(String limit) {
    return '链接中的域名超过 $limit 个：内核会占用明显更多的内存，系统可能会在后台将其关闭。';
  }

  @override
  String settingsAndroidColorsSubtitle(Object mode) {
    return 'Android 颜色 · $mode';
  }

  @override
  String settingsSystemColorsSubtitle(Object mode) {
    return '系统颜色 · $mode';
  }

  @override
  String get themeModeDark => '深色';

  @override
  String get themeModeLight => '浅色';

  @override
  String get themeCustomizationTitle => '外观';

  @override
  String get themeUseDynamicColors => '使用 Android 动态颜色';

  @override
  String get themePaletteHint => '浅色/深色仍可单独切换';

  @override
  String get themeUseSystemColors => '使用系统强调色';

  @override
  String get themeColorThemesTitle => '颜色主题';

  @override
  String get serversColumnsTitle => '多列显示';

  @override
  String get serversColumnsNoRoom => '当前界面大小下放不下';

  @override
  String serversColumnsOnlyFit(int count) {
    return '当前界面大小下只能放 $count 列';
  }

  @override
  String get appearanceServerIconThemeColors => '无国旗的图标使用主题色';

  @override
  String get settingsLanProxyTitle => '局域网代理';

  @override
  String get settingsOff => '关闭';

  @override
  String settingsLanSharingOnIp(Object ip) {
    return '正在 $ip 上共享';
  }

  @override
  String settingsLanFirewallHint(Object ports) {
    return '如果其他设备无法连接，请在防火墙中开放端口 $ports：';
  }

  @override
  String get settingsDeviceIpListTitle => '设备在网络中的 IP 地址：';

  @override
  String get settingsIpCopied => 'IP 已复制';

  @override
  String get settingsSetupAnotherDeviceTitle => '在其他设备上设置：';

  @override
  String get settingsSocks5PortLabel => 'SOCKS5 端口';

  @override
  String get settingsHttpPortLabel => 'HTTP 端口';

  @override
  String get settingsLanUsernameLabel => '用户名';

  @override
  String get settingsLanPasswordLabel => '密码';

  @override
  String get settingsLanAuthHint => '两项都填写时，设备需用它们登录代理。留空则没有密码，局域网内任何人都能使用。';

  @override
  String get settingsLocalPortsTitle => '本地代理端口';

  @override
  String get settingsLocalPortsHint => 'SOCKS5 与 HTTP，默认 2080 / 2081，须不同。下次连接时生效。';

  @override
  String get settingsPortInvalid => '请输入 1 到 65535 之间的端口';

  @override
  String get settingsPortsMustDiffer => 'SOCKS 和 HTTP 端口必须不同';

  @override
  String get settingsTurnOffToChange => '关闭后才能更改此设置';

  @override
  String settingsProxyCopied(Object label, Object address) {
    return '已复制 $label $address';
  }

  @override
  String get settingsXrayCoreTitle => '内核设置';

  @override
  String get settingsXrayCoreSubtitle => 'DNS、Mux、分片、TUN 与日志';

  @override
  String get settingsXrayDnsSection => 'DNS';

  @override
  String get settingsXrayDnsCustom => '自定义 DNS 服务器';

  @override
  String get settingsXrayDnsCustomHint => '每行一个地址（DoH、DoT 或普通）';

  @override
  String get settingsXrayDnsCustomHintXray => '每行一个地址（DoH 或普通），Xray 不支持 DoT';

  @override
  String get settingsXrayDnsServers => 'DNS 服务器';

  @override
  String get settingsXrayDnsSplitDirect => '为直连域名使用独立解析器';

  @override
  String get settingsXrayDnsSplitDirectHint => '对直连列表中的域名使用第一个服务器';

  @override
  String get settingsXrayDnsSplitDirectSystemHint => '直连列表中的域名由系统 DNS 解析';

  @override
  String get settingsXrayDnsHosts => '为域名指定地址';

  @override
  String get settingsXrayDnsPolicy => '为特定域名指定解析器';

  @override
  String get settingsXrayDnsQueryStrategy => '查询策略';

  @override
  String get settingsXrayDnsDisableCache => '禁用 DNS 缓存';

  @override
  String get settingsXrayXmuxSection => 'XMUX (XHTTP)';

  @override
  String get settingsXrayXmuxEnable => '手动设置 XMUX';

  @override
  String get settingsXrayXmuxEnableHint => '否则 Xray 最多保持 3 个连接，每个连接在 600-900 次请求或 30-50 分钟后更换';

  @override
  String get settingsXrayMuxSection => 'Mux';

  @override
  String get settingsXrayMuxEnable => '启用 Mux';

  @override
  String get settingsXrayMuxEnableHint => '多条连接复用一条：握手更少，但下载和测速通常更差。';

  @override
  String get settingsXrayMuxParamsTitle => '每条连接的子连接数';

  @override
  String get settingsXrayMuxParamsHint => '-1 关闭 TCP 复用。TCP 最大 128，UDP 最大 1024（UDP 为 0 时与 TCP 共用连接池）。';

  @override
  String get settingsXrayMuxConcurrency => 'TCP 子连接';

  @override
  String get settingsXrayMuxXudpConcurrency => 'UDP 子连接（XUDP）';

  @override
  String get settingsXrayMuxUdp443Title => 'QUIC (UDP/443)';

  @override
  String get settingsXrayMuxUdp443Reject => '拒绝';

  @override
  String get settingsXrayMuxUdp443Allow => '走 Mux';

  @override
  String get settingsXrayMuxUdp443Skip => '绕过 Mux';

  @override
  String get settingsXrayGeneralSection => '常规';

  @override
  String get settingsXrayLogLevel => '日志级别';

  @override
  String get settingsXrayDomainStrategy => '路由域名策略';

  @override
  String get settingsXrayConcurrentDial => '同时连接所有地址';

  @override
  String get settingsXrayConcurrentDialHint => '当服务器的部分地址被封锁时有用';

  @override
  String get settingsXraySniffing => '识别流量中的域名（嗅探）';

  @override
  String get settingsXraySniffingRouteOnly => '嗅探到的域名仅用于路由';

  @override
  String get settingsXrayDnsDefaultNote => '默认：Cloudflare 和 Google DoH';

  @override
  String get settingsXrayXmuxParamsTitle => '微调';

  @override
  String get settingsXrayXmuxParamsHint => '留空使用 Xray 默认值。数字或范围，例如 16-32。';

  @override
  String get settingsXraySniffingHint => '从入站流量中检测目标协议和域名';

  @override
  String get settingsXraySniffingRouteOnlyHint => '嗅探到的域名只用于选择规则，连接仍走应用给出的地址。';

  @override
  String get settingsXrayUdpPerAddress => '按每个目标地址路由 UDP';

  @override
  String get settingsXrayUdpPerAddressHint => '出口按每个目标地址的规则选择，而不是按套接字的第一个数据包。如果规则把 STUN 服务器和对端分到不同出口，基于 STUN 的 P2P（通话、游戏、BT 下载）可能无法直连。';

  @override
  String get settingsXrayResetDefaults => '重置为默认值';

  @override
  String get settingsXrayResetDone => '已恢复 Xray 内核设置';

  @override
  String get settingsXrayXmuxMaxConcurrency => '最大并发数';

  @override
  String get settingsXrayXmuxMaxConnections => '最大连接数';

  @override
  String get settingsXrayXmuxOneOfTwo => '两项只能填一项';

  @override
  String get settingsXrayXmuxConnectionsIgnored => '已填写最大并发数时不生效';

  @override
  String get settingsXrayXmuxCMaxReuseTimes => '连接复用上限';

  @override
  String get settingsXrayXmuxHMaxRequestTimes => '每个流的最大请求数';

  @override
  String get settingsXrayXmuxHMaxReusableSecs => '流复用时间（秒）';

  @override
  String get settingsXrayXmuxHKeepAlivePeriod => '保活周期（秒）';

  @override
  String get settingsXrayFragmentSection => '分片';

  @override
  String get settingsXrayFragmentEnable => '拆分 TLS ClientHello';

  @override
  String get settingsXrayFragmentEnableHint => '首包分片发送，DPI 读不到 SNI。';

  @override
  String get settingsXrayNoiseSection => 'UDP 噪声';

  @override
  String get settingsXrayNoiseEnable => 'UDP 前发送噪声';

  @override
  String get settingsXrayNoiseEnableHint => '在第一个真实数据包之前先向服务器发送一个垃圾包。适用于 hysteria 和 mkcp，它们没有可切分的 ClientHello。';

  @override
  String get settingsXrayNoiseKindTitle => '发送什么';

  @override
  String get settingsXrayNoiseKindRand => '随机垃圾数据';

  @override
  String get settingsXrayNoiseKindStr => '自定义包：文本';

  @override
  String get settingsXrayNoiseKindHex => '自定义包：hex';

  @override
  String get settingsXrayNoiseKindBase64 => '自定义包：base64';

  @override
  String get settingsXrayNoisePacket => '数据包';

  @override
  String get settingsXrayNoiseRandLength => '长度（字节）';

  @override
  String get settingsXrayNoiseRandBytes => '字节取值（0-255）';

  @override
  String get settingsXrayNoiseDelay => '延迟（毫秒）';

  @override
  String get settingsXrayNoiseReset => '重复（秒）';

  @override
  String get settingsXrayNoiseParamsHint => '一个数字或范围，例如 50-100。留空则交给内核决定。';

  @override
  String get settingsXrayFragmentPacketsTitle => '拆分对象';

  @override
  String get settingsXrayFragmentPacketsTlsHello => '仅 TLS ClientHello';

  @override
  String get settingsXrayFragmentPacketsFirst => '数据流的前几个包';

  @override
  String get settingsXrayFragmentParamsTitle => '分片大小与间隔';

  @override
  String get settingsXrayFragmentParamsHint => '数字或范围，例如 100-200。';

  @override
  String get settingsXrayFragmentLength => '大小（字节）';

  @override
  String get settingsXrayFragmentInterval => '间隔（毫秒）';

  @override
  String get settingsTunSection => 'TUN 模式';

  @override
  String get settingsTunSectionNote => '下次连接时生效。';

  @override
  String get settingsTunStackTitle => '网络栈';

  @override
  String get settingsTunStackSystemHint => '系统协议栈：最快，Windows 上需要防火墙规则。Linux 上开启 ufw 或 firewalld 时改用 gVisor。';

  @override
  String get settingsTunStackGvisorHint => '用户态协议栈：不需要监听器和防火墙规则，稍慢。需要带 gVisor 的内核。';

  @override
  String get settingsTunStackMixedHint => 'TCP 用 system，UDP 用 gVisor。与 system 一样，Windows 上需要防火墙规则，Linux 上开启 ufw 或 firewalld 时改用 gVisor。需要带 gVisor 的内核。';

  @override
  String get settingsTunStackMipsHint => 'mihomo 自带的用户态协议栈，用于替代 gVisor：更轻量，可选 TCP 拥塞控制。仅在 mihomo 内核上可用。';

  @override
  String get settingsTunMtu => 'MTU';

  @override
  String get settingsTunMtuHint => '576–65535，默认 9000';

  @override
  String get settingsTunUdpTimeout => 'UDP 超时（秒）';

  @override
  String get settingsTunUdpTimeoutHint => '空闲 UDP 会话的 NAT 存活时间，默认 300';

  @override
  String get settingsTunStrictRouteTitle => '严格路由';

  @override
  String get settingsTunStrictRouteHint => '防止 DNS 和流量绕过 TUN。在 Windows 上会阻止其他活动 VPN 的 DNS（如 Tailscale MagicDNS）。';

  @override
  String get settingsTunAutoRoute => '自动路由';

  @override
  String get settingsTunAutoRouteHint => '把系统路由加入隧道。关闭后流量不会进入 TUN。';

  @override
  String get settingsTunIpv6Title => 'IPv6';

  @override
  String get settingsTunIpv6Close => '阻止';

  @override
  String get settingsTunIpv6Vpn => '通过 VPN';

  @override
  String get settingsTunIpv6VpnHint => '适用于支持 IPv6 的服务器';

  @override
  String get settingsTunIpv6Bypass => '绕过 VPN';

  @override
  String get settingsTunIpv6BypassHint => '网站会看到您真实的 IPv6 地址';

  @override
  String get settingsVpnModeSection => 'VPN 模式';

  @override
  String get settingsFakeIp => 'Fake IP';

  @override
  String get settingsFakeIpHint => '用假地址即时解析。代理模式下不生效。';

  @override
  String get settingsPingTitle => '延迟测试';

  @override
  String get settingsPingMethodTitle => '测试方式';

  @override
  String get settingsPingMethodTcp => 'TCP Ping';

  @override
  String get settingsPingMethodTcpHint => '快速可达性检查';

  @override
  String get settingsPingMethodIcmp => 'ICMP Ping';

  @override
  String get settingsPingMethodIcmpHint => '向服务器 IP 发送回显（部分服务器会屏蔽）';

  @override
  String get settingsPingMethodUrl => '通过代理的 HTTP';

  @override
  String get settingsPingMethodUrlHint => '通过服务器发送 GET 请求并测量延迟';

  @override
  String get settingsPingKeepAliveTitle => '测量方式';

  @override
  String get settingsPingKeepAlive => '在已建立的连接上测量';

  @override
  String get settingsPingKeepAliveHint => '请求发送两次，只计第二次，不含握手时间。关闭时只发一次，连同预热一起计算，就像第一次打开网页。';

  @override
  String get settingsPingAutoTitle => '何时测速';

  @override
  String get settingsPingAuto => '自动测速';

  @override
  String get settingsPingAutoHint => '打开应用时以及订阅更新后立即测速';

  @override
  String get settingsPingMethodSpeed => '测速';

  @override
  String get settingsPingMethodSpeedHint => '通过服务器下载固定大小的数据，并以 Mbps 显示吞吐量（无需连接 VPN）';

  @override
  String get settingsPingTargetTitle => 'HTTP 测试 URL';

  @override
  String get settingsPingTargetGstatic => 'Google (generate_204)';

  @override
  String get settingsPingTargetCloudflare => 'Cloudflare (trace)';

  @override
  String get settingsPingTargetMicrosoft => 'Microsoft (connect test)';

  @override
  String get settingsPingTargetCustom => '自定义 URL';

  @override
  String get settingsPingCustomUrl => 'URL';

  @override
  String get settingsPingCustomUrlHint => '用于 GET 请求的地址（https:// 或 http://）';

  @override
  String get settingsPingCustomUrlInvalid => '无效或不安全的 URL（不允许 localhost 或私有网络）';

  @override
  String get settingsPingParamsTitle => '检测参数';

  @override
  String get settingsPingTimeout => '检测超时';

  @override
  String settingsPingTimeoutValue(int seconds) {
    return '$seconds 秒';
  }

  @override
  String get settingsPingConcurrency => '并发检测数';

  @override
  String get settingsPingBalancerDepth => '均衡器检测深度';

  @override
  String get settingsPingBalancerDepthAll => '全部';

  @override
  String get balancerRoutesTitle => '路由与均衡器';

  @override
  String get balancerRoutesOther => '其他';

  @override
  String get balancerRoutesCheck => '检测';

  @override
  String get balancerRoutesStop => '停止';

  @override
  String get balancerRoutesSelect => '选择';

  @override
  String get balancerRoutesReset => '重置';

  @override
  String get balancerRoutesDirectWarning => '如果所有路由均不可用，流量将不经过 VPN 直接连接。';

  @override
  String balancerRoutesVia(String proxy) {
    return '经由 $proxy';
  }

  @override
  String get balancerRoutesFragment => '分片';

  @override
  String balancerRoutesTimeout(int seconds) {
    return '超时（$seconds 秒）';
  }

  @override
  String get subscriptionNameLabel => '名称';

  @override
  String get subscriptionNameHint => '我的订阅';

  @override
  String get subscriptionUrlLabel => 'URL';

  @override
  String get subscriptionUrlHint => 'https://example.com/sub?token=...';

  @override
  String get subscriptionsAddSubscription => '添加订阅';

  @override
  String get subscriptionsAddAndFetch => '添加并获取';

  @override
  String get subscriptionsEditSubscription => '编辑订阅';

  @override
  String get subscriptionsCopyUrl => '复制 URL';

  @override
  String get subscriptionsUrlCopied => 'URL 已复制';

  @override
  String get subscriptionsShareButton => '分享（二维码 + 链接）';

  @override
  String get subscriptionsShareAction => '分享';

  @override
  String subscriptionsShareFailed(Object error) {
    return '分享失败：$error';
  }

  @override
  String subscriptionsQrSaved(Object path) {
    return '二维码已保存：$path';
  }

  @override
  String subscriptionsQrSaveFailed(Object error) {
    return '二维码保存失败：$error';
  }

  @override
  String get subscriptionsQrSaveTitle => '保存二维码';

  @override
  String get subscriptionIdentityTitle => '设备标识';

  @override
  String get subscriptionIdentityHint => '面板看到的信息：HWID、User-Agent 和设备请求头。仅对此订阅生效。';

  @override
  String get subscriptionIdentityEnable => '使用自定义标识';

  @override
  String get subscriptionIdentityAppDefault => '应用默认';

  @override
  String get subscriptionIdentityAppDefaultHint => '发送本设备的真实值';

  @override
  String get subscriptionIdentityHwid => 'HWID';

  @override
  String get subscriptionIdentityHwidOff => '高级设置中已关闭“发送设备 HWID”，因此不会发送任何 HWID，包括自定义的。';

  @override
  String get subscriptionIdentityUserAgent => 'User-Agent';

  @override
  String get subscriptionIdentityDeviceOs => '设备系统';

  @override
  String get subscriptionIdentityDeviceModel => '设备型号';

  @override
  String get subscriptionIdentityOsVersion => '系统版本';

  @override
  String get subscriptionIdentitySectionUsed => '已在使用';

  @override
  String get subscriptionIdentitySectionUaAndroid => 'Android 客户端';

  @override
  String get subscriptionIdentitySectionUaApple => 'iPhone 与 iPad 客户端';

  @override
  String get subscriptionIdentitySectionUaDesktop => '桌面客户端';

  @override
  String get subscriptionIdentitySectionUaCores => '内核与纯 http';

  @override
  String get subscriptionIdentitySectionOs => '操作系统';

  @override
  String get subscriptionIdentitySectionApple => 'iPhone 与 iPad';

  @override
  String get subscriptionIdentitySectionDesktop => '桌面';

  @override
  String get subscriptionIdentitySectionAndroidRelease => 'Android 版本';

  @override
  String get subscriptionIdentitySectionAndroidBuild => 'Android 构建号';

  @override
  String get subscriptionIdentitySectionIosRelease => 'iOS 版本';

  @override
  String get subscriptionIdentitySectionIosBuild => 'iOS 构建号';

  @override
  String get subscriptionIdentitySearchOrEnter => '搜索或自行输入';

  @override
  String get subscriptionIdentityUseTyped => '使用此值';

  @override
  String get subscriptionIdentityReset => '重置';

  @override
  String get subscriptionIdentityApply => '应用';

  @override
  String get subscriptionProtocolsTitle => '协议';

  @override
  String get subscriptionProtocolsHint => '关闭的协议在订阅更新时不会加入列表';

  @override
  String subscriptionProtocolsAll(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '全部，$count 个服务器',
    );
    return '$_temp0';
  }

  @override
  String subscriptionProtocolsKept(int kept, int total) {
    String _temp0 = intl.Intl.pluralLogic(
      total,
      locale: localeName,
      other: '$kept / $total 个服务器',
    );
    return '$_temp0';
  }

  @override
  String subscriptionProtocolsServerCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 个服务器',
    );
    return '$_temp0';
  }

  @override
  String get subscriptionProtocolsTakeAll => '全部保留';

  @override
  String get subscriptionsDeleteSubscription => '删除订阅';

  @override
  String subscriptionsDeleteConfirm(Object name) {
    return '确定要删除“$name”吗？\n\n该订阅中的服务器也会一并删除。';
  }

  @override
  String get subscriptionsRetry => '重试';

  @override
  String get subscriptionsCancel => '取消';

  @override
  String get subscriptionsDelete => '删除';

  @override
  String get subscriptionsSave => '保存';

  @override
  String get subscriptionsOff => '关';

  @override
  String get subscriptionsExpired => '已过期';

  @override
  String get subscriptionsEveryHour => '每小时';

  @override
  String subscriptionsEveryHours(int hours) {
    return '每 $hours 小时';
  }

  @override
  String get subscriptionsEveryDay => '每天';

  @override
  String subscriptionsEveryDays(int days) {
    return '每 $days 天';
  }

  @override
  String get subscriptionsAutoUpdateInterval => '自动更新间隔';

  @override
  String subscriptionsCurrentInterval(int hours) {
    return '每 $hours 小时';
  }

  @override
  String subscriptionsIntervalShort(int hours) {
    return '$hours 小时';
  }

  @override
  String get subscriptionsJustNow => '刚刚';

  @override
  String subscriptionsMinutesAgo(int minutes) {
    return '$minutes 分钟前';
  }

  @override
  String subscriptionsHoursAgo(int hours) {
    return '$hours 小时前';
  }

  @override
  String subscriptionsDaysAgo(int days) {
    return '$days 天前';
  }

  @override
  String subscriptionsInDays(int days) {
    return '$days 天后';
  }

  @override
  String subscriptionsInHours(int hours) {
    return '$hours 小时后';
  }

  @override
  String get subscriptionsSoon => '即将';

  @override
  String get serversAddServer => '添加服务器';

  @override
  String get serversPasteLinks => '粘贴链接';

  @override
  String get serversPasteLinksHint => '服务器链接或整份配置';

  @override
  String get serversImportFile => '导入文件';

  @override
  String get serversImportFileHint => '含服务器链接或配置的文件';

  @override
  String get serversAddServerTitle => '添加服务器';

  @override
  String get serversPasteVlessHint => '每行一个链接，或整份配置：Xray、Clash、sing-box、AmneziaWG';

  @override
  String get serversPasteHint => 'vless://… 或 hy2://host:port?auth=…';

  @override
  String get serversAdd => '添加';

  @override
  String get serversManualServers => '手动服务器';

  @override
  String get serversRefreshSubscription => '刷新订阅';

  @override
  String get serversPingAll => '测试全部延迟';

  @override
  String get settingsAdvanced => '高级';

  @override
  String get settingsAdvancedSubtitle => '内核设置、延迟测试、路由、诊断和 HWID';

  @override
  String get serverEditorJsonValid => '有效的 Xray 配置';

  @override
  String get serverEditorClashValid => '有效的 Clash 配置';

  @override
  String get serverEditorModeFields => '字段';

  @override
  String get serverEditorModeText => '文本';

  @override
  String get serverEditorXhttpDetails => 'XHTTP 详细设置';

  @override
  String get serverEditorXhttpPadding => '填充';

  @override
  String get serverEditorXhttpUplink => '上传';

  @override
  String get serverEditorXhttpSession => '会话';

  @override
  String get serverEditorXhttpXmux => 'XMUX 多路复用';

  @override
  String get serverEditorXhttpRest => '其他参数';

  @override
  String get serverEditorXhttpRestInvalid => '不是 JSON 对象，此处的修改不会保存';

  @override
  String get serverEditorXhttpShowAll => '全部参数';

  @override
  String get serverEditorXhttpHideEmpty => '隐藏空项';

  @override
  String get serverEditorClashRest => '其他 Clash 键，原样保留';

  @override
  String get serverEditorJsonFormat => '格式化';

  @override
  String get subscriptionsCardMenu => '更多';

  @override
  String get subscriptionsAutoUpdateOff => '不自动更新';

  @override
  String get subscriptionsProviderPage => '订阅页面';

  @override
  String get subscriptionsSupport => '客服';

  @override
  String get subscriptionsLinkOpenFailed => '无法打开链接';

  @override
  String get settingsAdvancedGroupTraffic => '流量与内核';

  @override
  String get settingsAdvancedGroupSystem => '系统';

  @override
  String get settingsAdvancedGroupDiagnostics => '诊断';

  @override
  String get settingsBackupRestore => '备份与恢复';

  @override
  String get settingsBackupRestoreSubtitle => '导出/导入分应用代理、订阅、服务器和设置';

  @override
  String get settingsSelectAtLeastOne => '请至少选择一个要导出的部分';

  @override
  String get settingsBackupSaved => '备份保存成功';

  @override
  String get settingsSelectLocation => '选择备份的保存位置';

  @override
  String get routerExport => '导出到路由器';

  @override
  String get routerExportHint => '将选中的订阅、服务器和路由保存为 .keqwrt 文件。请通过 HTTPS 打开 LuCI 导入。密码至少需要 12 个字符。';

  @override
  String get routerRepeatPassword => '再次输入密码';

  @override
  String get routerMismatch => '两次输入的密码不一致';

  @override
  String get settingsExportFile => '导出文件';

  @override
  String get settingsImportFile => '从文件导入';

  @override
  String get settingsImportBackup => '导入备份';

  @override
  String get settingsChooseWhatToImport => '所选部分将替换当前数据';

  @override
  String get settingsSplitTunnelingApps => '分应用代理的应用';

  @override
  String get settingsSubscriptions => '订阅';

  @override
  String get settingsServersActive => '服务器（及当前活动服务器）';

  @override
  String get settingsAppSettings => '应用设置';

  @override
  String get settingsImport => '导入';

  @override
  String get settingsExport => '导出';

  @override
  String get settingsPickExportedFile => '选好文件后再挑要恢复的部分';

  @override
  String get settingsWorking => '处理中…';

  @override
  String settingsImportedSections(int count) {
    return '已导入：$count 个部分';
  }

  @override
  String get settingsShareHwidTitle => '发送设备 HWID';

  @override
  String get settingsShareHwidOn => '随订阅请求发送';

  @override
  String get settingsShareHwidOff => '不发送';

  @override
  String get settingsFilterMetadataTitle => '过滤信息类节点';

  @override
  String get settingsFilterMetadataOn => '隐藏流量、到期时间等提示条目';

  @override
  String get settingsFilterMetadataOff => '保留所有具有真实地址的服务器';

  @override
  String get settingsConnectionsLogsTitle => '连接和日志';

  @override
  String get settingsConnectionsLogsSubtitle => '活动连接、应用和内核日志';

  @override
  String get settingsLogsTab => '日志';

  @override
  String get settingsXrayCoreLogs => '内核日志';

  @override
  String get settingsXrayCoreLogsDesc => 'Xray 和 mihomo 在当前或上次会话中的消息';

  @override
  String get settingsRefresh => '刷新';

  @override
  String get settingsCopyLogs => '复制日志';

  @override
  String get settingsAppVersion => '应用版本';

  @override
  String get settingsChecking => '正在检查…';

  @override
  String get settingsCheckFailed => '检查失败';

  @override
  String get settingsUpdateAvailable => '有可用更新';

  @override
  String get settingsUpToDate => '已是最新';

  @override
  String get settingsNewVersionAvailable => '有新版本可用';

  @override
  String get settingsDownloading => '正在下载…';

  @override
  String get settingsCheckForUpdates => '检查更新';

  @override
  String settingsExportFailed(Object error) {
    return '导出失败：$error';
  }

  @override
  String settingsImportFailed(Object error) {
    return '导入失败：$error';
  }

  @override
  String settingsDownloadFailed(Object error) {
    return '下载失败：$error';
  }

  @override
  String settingsCheckFailedError(Object error) {
    return '检查失败：$error';
  }

  @override
  String get settingsLanguageTitle => '语言';

  @override
  String settingsLanguageSubtitle(Object language) {
    return '$language';
  }

  @override
  String get settingsBehaviourTitle => '更新与通知';

  @override
  String settingsBehaviourSubtitle(Object interval) {
    return '更新：$interval';
  }

  @override
  String get behaviourUpdatesSection => '应用更新';

  @override
  String get behaviourUpdatePrompt => '提示新版本';

  @override
  String get behaviourEveryDay => '每天';

  @override
  String get behaviourEvery3Days => '每 3 天';

  @override
  String get behaviourEveryWeek => '每周';

  @override
  String get behaviourAutoSelectSection => '自动选择服务器';

  @override
  String get behaviourAutoSelectSpeed => '响应速度';

  @override
  String get behaviourAutoSelectCalm => '稳健';

  @override
  String get behaviourAutoSelectNormal => '常规';

  @override
  String get behaviourAutoSelectFast => '快速';

  @override
  String get behaviourAutoSelectCalmHint => '降低检查和切换频率，更省电。';

  @override
  String get behaviourAutoSelectNormalHint => '兼顾速度与稳定性，这是默认设置。';

  @override
  String get behaviourAutoSelectFastHint => '更快发现故障并切换服务器，但切换可能更频繁，耗电也会略高。';

  @override
  String get behaviourAutoSelectCustom => '手动设置';

  @override
  String get behaviourAutoSelectCustomSubtitle => '自定义秒数';

  @override
  String get behaviourAutoSelectCustomActive => '当前已启用';

  @override
  String get behaviourAutoSelectCustomHint => '下方为您的自定义数值。选择上方模式可恢复预设。';

  @override
  String get behaviourAutoSelectTimeout => '响应超时';

  @override
  String get behaviourAutoSelectSilence => '前台静默时间';

  @override
  String get behaviourAutoSelectProbe => '后台检查间隔';

  @override
  String get behaviourAutoSelectQuiet => '检查后暂停';

  @override
  String get settingsLanguageSystem => '系统默认';

  @override
  String get settingsLanguageEnglish => 'English';

  @override
  String get settingsLanguageRussian => 'Русский';

  @override
  String get settingsLanguageGerman => 'Deutsch';

  @override
  String get settingsLanguageChinese => '中文';

  @override
  String get settingsLanguageFarsi => 'فارسی';

  @override
  String get settingsLanguageSheetTitle => '选择语言';

  @override
  String get splitAddApp => '添加应用';

  @override
  String get splitAddAppTitle => '添加应用程序';

  @override
  String get splitAddAppHint => '.exe 路径或名称（例如 chrome.exe）';

  @override
  String get splitAddAppPickFile => '浏览…';

  @override
  String get splitAddAppInvalid => '请输入有效的 .exe 名称或路径';

  @override
  String get splitAddAppHintLinux => '程序路径或名称（例如 firefox）';

  @override
  String get splitAddAppInvalidLinux => '请输入程序名称或路径';

  @override
  String splitAddAppAdded(Object name) {
    return '已添加：$name';
  }

  @override
  String get splitProxyModeWarning => '代理模式下不会应用分应用代理，所有流量都经过系统代理。请在侧边栏中把连接模式切换为 TUN，按进程的规则才会生效。';

  @override
  String get settingsLatestVersionInstalled => '已是最新版本';

  @override
  String get serversPingServer => '测试延迟';

  @override
  String get serversCopyAddress => '复制服务器地址';

  @override
  String get serversCopiedToClipboard => '已复制到剪贴板';

  @override
  String get serversCopyConfig => '复制配置';

  @override
  String get serversConfigCopied => '配置已复制';

  @override
  String get serversDeleteServer => '删除服务器';

  @override
  String get desktopConnectionMode => '连接模式';

  @override
  String get desktopModeShort => '模式';

  @override
  String get settingsDesktopTitle => 'Windows';

  @override
  String get settingsDesktopTitleLinux => 'Linux';

  @override
  String get settingsDesktopTitleMacos => 'macOS';

  @override
  String get settingsDesktopSubtitle => '托盘、开机启动、自动连接';

  @override
  String get settingsMinimizeToTray => '关闭时最小化到托盘';

  @override
  String get settingsLaunchAtStartup => '随 Windows 启动';

  @override
  String get settingsLaunchAtLogin => '登录时启动';

  @override
  String get settingsAutostartInTray => '在托盘中启动，不显示窗口';

  @override
  String get settingsAutostartAdminFailed => '未获得管理员权限';

  @override
  String get settingsAutoConnectOnAutostart => '启动时自动连接';

  @override
  String get settingsAutoConnectRequiresAutostart => '请先启用“随 Windows 启动”';

  @override
  String get settingsAutoConnectRequiresLogin => '请先启用“登录时启动”';

  @override
  String get desktopTunServiceTitle => 'TUN 服务';

  @override
  String get desktopTunServiceMessage => 'TUN 模式通过 keqdroid 服务运行。服务只需安装一次：Windows 会请求您的许可，之后开启 TUN 无需再次确认，也无需重启。';

  @override
  String get desktopTunServiceUpdateMessage => '应用已更新，用于 TUN 的 keqdroid 服务也需要一起更新。Windows 会请求您的许可。';

  @override
  String get desktopTunServiceMessageMacos => 'TUN 模式通过 keqdroid 服务运行。服务只需安装一次：macOS 会请求管理员密码，之后开启 TUN 无需再次输入密码，也无需重启。';

  @override
  String get desktopTunServiceUpdateMessageMacos => '应用已更新，用于 TUN 的 keqdroid 服务也需要一起更新。macOS 会请求管理员密码。';

  @override
  String get desktopTunServiceInstall => '安装服务';

  @override
  String get desktopTunServiceUpdate => '更新服务';

  @override
  String get desktopTunServiceCancel => '取消';

  @override
  String get desktopTunServiceFailed => '无法安装服务';

  @override
  String get trayConnect => '连接';

  @override
  String get trayDisconnect => '断开';

  @override
  String get trayOpenApp => '打开应用';

  @override
  String get trayExit => '退出';

  @override
  String get trayPickServer => '选择服务器…';

  @override
  String get trayModeProxy => '代理';

  @override
  String get trayModeTun => 'TUN';

  @override
  String get trayStatusConnected => '已连接';

  @override
  String get trayStatusDisconnected => '未连接';

  @override
  String get trayStatusError => '错误';

  @override
  String get serversSortTitle => '服务器排序';

  @override
  String get serversSortDefault => '默认顺序';

  @override
  String get serversSortPing => '延迟（从低到高）';

  @override
  String get serversSortSpeed => '速度（从高到低）';

  @override
  String get serversSortName => '名称（A → Z）';

  @override
  String get updateActionSkip => '跳过此版本';

  @override
  String updateSizeLabel(Object size) {
    return '大小：$size';
  }

  @override
  String get updateOpenDownload => '打开下载';

  @override
  String get updateNoticeProgressChannel => '更新下载';

  @override
  String get updateNoticeResultChannel => '应用更新';

  @override
  String updateNoticeDownloading(Object version) {
    return '正在下载更新 $version';
  }

  @override
  String updateNoticeReady(Object version) {
    return '更新 $version 已下载';
  }

  @override
  String get updateNoticeReadyHint => '点按以安装';

  @override
  String get updateNoticeFailed => '无法下载更新';

  @override
  String get updateNoticeFailedHint => '点按以重试';

  @override
  String get vpnConnectedGeneric => 'VPN 已连接';

  @override
  String serversImportedSummary(Object added, Object total) {
    return '已添加服务器：$added/$total';
  }

  @override
  String get sidebarJumpTitle => '快速跳转';

  @override
  String get desktopRailCollapse => '收起侧栏';

  @override
  String get desktopRailExpand => '展开侧栏';

  @override
  String get serversScrollToEnd => '跳到列表底部';

  @override
  String get serversScrollToTop => '跳到列表顶部';

  @override
  String get serversJumpToActive => '在列表中显示';

  @override
  String get exitIpLabel => '网站看到的 IP';

  @override
  String get serversAutoSelect => '自动';

  @override
  String get serversAutoSelectTooltip => '由应用选择该订阅中的服务器，并在其不可用时切换';

  @override
  String get serversAutoSkipHint => '自动选择跳过已标记的';

  @override
  String get serversAutoSkipDone => '完成';

  @override
  String get serversAutoSkipKeepOne => '自动选择至少需要一个服务器';

  @override
  String get serversManualGroup => '手动添加的服务器';

  @override
  String get serversTabServers => '服务器';

  @override
  String serversTabGroups(int count) {
    return '策略组 · $count';
  }

  @override
  String get serverGroupsInactive => '选中此订阅的服务器时生效';

  @override
  String get serverGroupPickHint => '仅用于这些网站，其余不变';

  @override
  String serverGroupNow(String name) {
    return '当前 $name';
  }

  @override
  String get serverGroupAuto => '自动选择';

  @override
  String get serverGroupMainHint => '未分到其他策略组的流量都走这里';

  @override
  String serverGroupViaHint(String name) {
    return '在 $name 中选中时生效';
  }

  @override
  String get serverGroupServersHint => '自动选择最快的。选中一台服务器即可固定使用';

  @override
  String get serverGroupAutomatically => '自动';

  @override
  String serverGroupPinned(String name) {
    return '已固定 $name';
  }

  @override
  String get serversEmptyGroupHint => '此订阅中没有服务器';

  @override
  String get statsInLabel => '已下载';

  @override
  String get statsTimeLabel => '时长';

  @override
  String get statsDownloadLabel => '下载速度';

  @override
  String get statsUploadLabel => '上传速度';

  @override
  String get statsSplitVpnTag => 'VPN';

  @override
  String get statsSplitDirectTag => '直连';

  @override
  String get statsSplitVpnLabel => '经由 VPN';

  @override
  String get statsSplitDirectLabel => '直连';

  @override
  String get statsSplitTotalLabel => '已传输';

  @override
  String get qrScanTitle => '扫描二维码';

  @override
  String get qrScanHint => '将相机对准二维码';

  @override
  String get qrScanCameraError => '相机不可用';

  @override
  String get serversScanQrHint => '服务器或订阅链接';

  @override
  String get desktopQrTitle => '二维码';

  @override
  String get desktopQrHint => '来自屏幕或图片';

  @override
  String get desktopQrFromScreen => '来自屏幕';

  @override
  String get desktopQrFromScreenHint => '当前屏幕上打开的二维码';

  @override
  String get desktopQrFromImage => '来自图片';

  @override
  String get desktopQrFromImageHint => '含二维码的 PNG、JPG、WebP 或 BMP';

  @override
  String get desktopQrNotFoundScreen => '屏幕上未找到二维码';

  @override
  String get desktopQrNotFoundImage => '图片中未找到二维码';

  @override
  String get desktopQrCaptureFailed => '无法截取屏幕';

  @override
  String qrSubscriptionAdded(Object name) {
    return '已添加订阅：$name';
  }

  @override
  String get qrNotSubscriptionLink => '二维码不包含订阅链接';

  @override
  String routingProfileImported(Object name) {
    return '已添加路由方案：$name';
  }

  @override
  String get routingProfileFromProvider => '来自订阅';

  @override
  String routingProfileLockedHint(Object setting) {
    return '这些规则随订阅下发。要编辑，请开启“$setting”：方案将改由您管理。';
  }

  @override
  String routingShareSkipped(int count) {
    return '按应用、经其他服务器、限定协议或端口的路由和链接列表不会写入链接：$count';
  }

  @override
  String get tvReceiveTitle => '从手机接收';

  @override
  String get tvReceiveSubtitle => '通过 Wi-Fi 接收手机上的订阅';

  @override
  String get tvReceiveHint => '在手机上的 keqdroid 中扫描此二维码。手机和电视需连接同一 Wi-Fi 网络。';

  @override
  String get tvReceiveWaiting => '正在等待订阅…';

  @override
  String tvReceiveGot(Object name) {
    return '已接收：$name';
  }

  @override
  String tvReceiveFailed(Object error) {
    return '添加失败：$error';
  }

  @override
  String get tvReceiveNoNetwork => '电视未连接网络';

  @override
  String get tvSendTitle => '发送到电视';

  @override
  String get tvSendPick => '要发送哪个订阅？';

  @override
  String get tvSendAction => '发送';

  @override
  String get tvSendDone => '订阅已发送到电视';

  @override
  String get tvSendNothing => '此手机上没有可发送的订阅';

  @override
  String get tvSendUnreachable => '电视无响应。请确认手机和电视连接同一 Wi-Fi 网络，并且电视上的接收页面处于打开状态。';

  @override
  String get tvSendExpired => '此二维码已失效。请在电视上重新打开接收页面并扫描新的二维码。';

  @override
  String tvSendRejected(Object error) {
    return '电视未能添加订阅：$error';
  }

  @override
  String get settingsHotkeysTitle => '快捷键';

  @override
  String get settingsHotkeysSubtitle => '用于连接、模式和服务器的快捷键';

  @override
  String get hotkeysHintGlobal => '快捷键全局生效，即使窗口已隐藏到托盘。所有快捷键在您分配之前均处于禁用状态。';

  @override
  String get hotkeysHintInApp => '在 Linux 上，快捷键仅在应用窗口获得焦点时有效。所有快捷键在您分配之前均处于禁用状态。';

  @override
  String get hotkeysHintPortal => '快捷键全局生效，即使在托盘中也可用。系统会在自己的对话框中确认每个快捷键，如果您在那里选择了其他组合，则以系统中选择的为准。所有快捷键在您分配之前均处于禁用状态。';

  @override
  String get hotkeyActionToggleConnection => '连接 / 断开';

  @override
  String get hotkeyActionToggleTun => '切换 TUN / 代理';

  @override
  String get hotkeyActionBestPing => '切换到延迟最低的服务器';

  @override
  String get hotkeyActionToggleWindow => '显示 / 隐藏窗口';

  @override
  String get hotkeyNotSet => '未设置';

  @override
  String get hotkeyPressKeys => '请按下快捷键…';

  @override
  String get hotkeyRecordingHint => 'Esc 取消，Backspace 清除';

  @override
  String get hotkeyNeedsModifier => '需要修饰键（Ctrl/Alt/Shift/Win）或 F 键';

  @override
  String hotkeyConflictTaken(Object combo) {
    return '快捷键 $combo 已被其他应用占用';
  }

  @override
  String get hotkeyClearTooltip => '清除快捷键';

  @override
  String get hotkeyNoPingData => '暂无延迟数据，请先进行延迟测试';

  @override
  String get clipboardNoSubscriptionLink => '剪贴板中没有订阅链接（http/https）';

  @override
  String get clipboardNoRoutingLink => '剪贴板中没有路由方案链接';

  @override
  String get clipboardBrokenRoutingLink => '路由方案链接已损坏';

  @override
  String get clipboardAdding => '正在添加…';

  @override
  String get splitTunnelingReconnectHint => '更改将在重新连接 VPN 后生效';

  @override
  String serversDeleteConfirm(Object name) {
    return '确定要删除服务器“$name”吗？';
  }

  @override
  String get errorTunAdminMessage => 'Windows 上的 TUN 模式需要管理员权限。';

  @override
  String get errorTunAdminMessageMacos => 'macOS 上的 TUN 模式需要管理员权限。';

  @override
  String get errorTunAdminAction => '在侧栏中再次开启 TUN：应用会提示安装它的服务。或切换到代理模式。';

  @override
  String get errorTunAdapterRefusedTitle => 'Windows 未能创建网络适配器';

  @override
  String get errorTunAdapterRefusedMessage => 'Windows 连续三次未能为 TUN 模式创建网络适配器。这是系统故障，与服务器无关。';

  @override
  String get errorTunAdapterRefusedAction => '请一分钟后重新连接，或重启电脑；在此期间可以使用代理模式。';

  @override
  String get errorPolkitMissingTitle => '需要 polkit';

  @override
  String get errorPolkitMissingMessage => 'TUN 模式通过 pkexec 以 root 启动内核，而系统未安装 polkit。';

  @override
  String get errorPolkitMissingAction => '请安装 polkit 及其认证代理，或以 root 身份启动应用（sudo -E keqdroid），也可以在设置中切换到代理模式。';

  @override
  String get errorPolkitNoAgentTitle => '需要 polkit';

  @override
  String get errorPolkitNoAgentMessage => '请求 root 权限没有得到响应：没有运行 polkit 认证代理。';

  @override
  String get errorPolkitNoAgentAction => '请启动适合您桌面环境的 polkit 代理（polkit-gnome、lxqt-policykit 等），或在设置中切换到代理模式。';

  @override
  String get errorVpnPermissionMessage => '未授予 VPN 权限。';

  @override
  String get errorVpnPermissionAction => '请在系统对话框中允许 VPN 权限，然后重试。';

  @override
  String get errorHwidBindMessage => '服务商要求绑定此设备的 HWID。';

  @override
  String get errorHwidBindAction => '请在服务商面板中绑定此设备，然后刷新订阅。';

  @override
  String get errorDeviceLimitMessage => '由于设备数量限制，服务商拒绝了订阅。';

  @override
  String get errorDeviceLimitAction => '请在服务商面板中移除旧设备或提高设备上限。';

  @override
  String get errorConfigInvalidMessage => '订阅或服务器配置无效。';

  @override
  String get errorConfigInvalidAction => '请检查链接/配置格式，并导入有效的订阅链接。';

  @override
  String get errorAuthDeniedMessage => '服务商拒绝了对订阅的访问。';

  @override
  String get errorAuthDeniedAction => '请检查令牌/凭据，并确认订阅未过期。';

  @override
  String get errorSubUrlInvalidMessage => '订阅链接缺失或已过期。';

  @override
  String get errorSubUrlInvalidAction => '请向服务商索取新链接并在应用中更新。';

  @override
  String get errorSubInsecureHttpMessage => '订阅链接使用明文 http，更新已被阻止。';

  @override
  String get errorSubInsecureHttpAction => '请将链接替换为 https 版本。';

  @override
  String get subInsecureHttpWarning => 'http 链接，更新已被阻止';

  @override
  String get subSwitchToHttps => '改用 https';

  @override
  String get errorNetworkMessage => '目前无法连接服务器。';

  @override
  String get errorNetworkAction => '请检查网络、DNS 和服务器可用性，然后重试。';

  @override
  String get errorUnknownAction => '请重试。若问题重复出现，请检查服务器和应用设置。';

  @override
  String get errorFileDialogMessage => '当前桌面会话没有文件选择器：既没有 XDG 门户后端，也没有 zenity/kdialog。';

  @override
  String get errorFileDialogAction => '请安装 xdg-desktop-portal-gtk（或 zenity），或直接粘贴配置文本代替选择文件。';

  @override
  String get errorFileDialogAndroidMessage => '此设备没有系统文件选择器。';

  @override
  String get errorFileDialogAndroidAction => '请通过“从手机接收”发送订阅或备份，或直接从剪贴板粘贴链接。';

  @override
  String get errorTunAdminTitle => '需要授权';

  @override
  String get errorVpnPermissionTitle => '需要授权';

  @override
  String get errorHwidBindTitle => '需要绑定设备';

  @override
  String get errorDeviceLimitTitle => '已达设备上限';

  @override
  String get errorProviderNoHostsTitle => '需要服务商进行配置';

  @override
  String get errorConfigInvalidTitle => '配置错误';

  @override
  String get errorAuthDeniedTitle => '授权失败';

  @override
  String get errorSubUrlInvalidTitle => '订阅链接无效';

  @override
  String get errorSubInsecureHttpTitle => '订阅链接不安全';

  @override
  String get errorNetworkTitle => '网络错误';

  @override
  String get errorUnknownTitle => '操作失败';

  @override
  String get errorFileDialogTitle => '没有文件选择器';

  @override
  String get serversPin => '置顶服务器';

  @override
  String get serversUnpin => '取消置顶';

  @override
  String get serversRename => '重命名';

  @override
  String get serversRenameTitle => '重命名服务器';

  @override
  String get serversRenameHint => '服务器名称';

  @override
  String get serversRenameReset => '恢复默认';

  @override
  String serversRenameOriginal(Object name) {
    return '原始名称：$name';
  }

  @override
  String get serversEditConfig => '编辑配置';

  @override
  String get serverEditorTitle => '服务器配置';

  @override
  String get serverEditorSectionGeneral => '服务器';

  @override
  String get serverEditorSectionSecurity => '安全';

  @override
  String get serverEditorSectionTransport => '传输';

  @override
  String get serverEditorSectionProtocol => '协议设置';

  @override
  String get serverEditorAddress => '地址';

  @override
  String get serverEditorPort => '端口';

  @override
  String get serverEditorPassword => '密码';

  @override
  String get serverEditorMethod => '加密方式';

  @override
  String get serverEditorEncryption => '加密';

  @override
  String get serverEditorSecurityMode => '安全模式';

  @override
  String get serverEditorFingerprint => '指纹（uTLS）';

  @override
  String get serverEditorAlpn => 'ALPN（逗号分隔）';

  @override
  String get serverEditorAllowInsecure => '允许不安全证书（insecure）';

  @override
  String get serverEditorPbk => '公钥（pbk）';

  @override
  String get serverEditorSid => 'Short ID (sid)';

  @override
  String get serverEditorSpx => 'SpiderX (spx)';

  @override
  String get serverEditorPinnedCert => '固定证书（SHA-256）';

  @override
  String get serverEditorVerifyCertName => '校验证书名称';

  @override
  String get serverEditorPqv => '后量子密钥（ML-DSA-65）';

  @override
  String get serverEditorEarlyData => '前置数据（字节）';

  @override
  String get serverEditorPadding => '填充（字节）';

  @override
  String get serverEditorExtra => 'Extra（JSON）';

  @override
  String get serverEditorAuthority => 'Authority';

  @override
  String get serverEditorSeed => 'Seed';

  @override
  String get serverEditorHttpMethod => 'HTTP 方法';

  @override
  String get serverEditorIssueVision => 'Vision 仅在 TCP 配合 TLS 或 REALITY 时可用。';

  @override
  String get serverEditorIssueFlow => '内核不认识该 flow，会拒绝整份配置。';

  @override
  String get serverEditorIssueRealityTransport => 'REALITY 无法在该传输上运行。';

  @override
  String get serverEditorIssueRealityKey => 'REALITY 需要服务端公钥。';

  @override
  String get serverEditorIssueEncryption => 'Encryption 只能是 none 或 mlkem768x25519plus 密钥。';

  @override
  String get serverEditorIssueNoSecurity => '没有 TLS、REALITY 或 Encryption，内核只允许连接私有地址。';

  @override
  String get serverEditorTransportType => '类型';

  @override
  String get serverEditorPath => '路径';

  @override
  String get serverEditorServiceName => 'gRPC 服务名';

  @override
  String get serverEditorMode => '模式';

  @override
  String get serverEditorHeaderType => '伪装头类型';

  @override
  String get serverEditorAuth => '认证密码';

  @override
  String get serverEditorObfs => '混淆（obfs）';

  @override
  String get serverEditorObfsPassword => '混淆密码';

  @override
  String get serverEditorUp => '上行 Mbps';

  @override
  String get serverEditorDown => '下行 Mbps';

  @override
  String get serverEditorMport => '端口跳跃（mport）';

  @override
  String get serverEditorHopInterval => '跳跃间隔（秒）';

  @override
  String get serverEditorPinSha256 => '证书固定（SHA-256）';

  @override
  String get serverEditorRawConfig => '原始配置';

  @override
  String get serverEditorSearchHint => '查找行…';

  @override
  String get serverEditorSearchPrev => '上一个匹配项';

  @override
  String get serverEditorSearchNext => '下一个匹配项';

  @override
  String get serverEditorRawOnlyNote => '该格式以原始文本方式编辑';

  @override
  String get serverEditorSubscriptionNote => '该服务器来自订阅：更新订阅时将保留您的修改。';

  @override
  String get serverEditorOverriddenNote => '配置已手动修改，订阅更新不再覆盖它。';

  @override
  String get serverEditorRevert => '恢复订阅配置';

  @override
  String get serverEditorSaved => '配置已保存';

  @override
  String get serverEditorReconnecting => '配置已保存，正在重新连接…';

  @override
  String get serverEditorInvalidPort => '端口无效';

  @override
  String get serverEditorServerMissing => '服务器已被删除';

  @override
  String get appearanceTabGeneral => '常规';

  @override
  String get appearanceTabThemes => '主题';

  @override
  String get appearanceAmoled => '纯黑（AMOLED）';

  @override
  String get appearanceAmoledNeedsDark => '需要开启深色主题';

  @override
  String get appearanceHalloween => '显示节日装饰';

  @override
  String get appearanceHalloweenUntil => '持续到 11 月 2 日';

  @override
  String get appearanceHaptics => '振动';

  @override
  String get appearanceShowTraffic => '速度与流量';

  @override
  String get appearanceShowTime => '连接时长';

  @override
  String get appearanceShowTrafficSplit => '分别统计 VPN 与直连流量';

  @override
  String get appearanceWaveLatencyColor => '按延迟为波形着色';

  @override
  String get appearanceFontTitle => '字体';

  @override
  String get appearanceFontSystem => '系统';

  @override
  String get settingsResetConfirmTitle => '重置设置？';

  @override
  String get settingsResetConfirmAction => '重置';

  @override
  String get settingsXrayResetConfirm => '将恢复 Xray 内核、TUN 和本地端口的默认设置。此操作无法撤销。';

  @override
  String get settingsPermissionsTitle => '权限';

  @override
  String get settingsPermissionsSubtitle => '可查看和撤销的应用权限';

  @override
  String get settingsPermNotifTitle => '通知';

  @override
  String get settingsPermNotifDesc => 'VPN 状态栏和订阅更新提醒';

  @override
  String get settingsPermBatteryTitle => '不受限制的后台运行';

  @override
  String get settingsPermBatteryDesc => '不开启时，系统可能不允许从快捷设置功能块启动 VPN';

  @override
  String get settingsPermAutostartTitle => '自启动';

  @override
  String get settingsPermAutostartDesc => '厂商系统设置：未开启时，VPN 可能无法从快捷设置功能块启动，并可能在后台被关闭';

  @override
  String get settingsPermAutostartHint => '找到自启动和后台运行（通常在电池相关设置中）并允许';

  @override
  String get settingsPermStatusGranted => '已授予';

  @override
  String get settingsPermStatusDenied => '已拒绝';

  @override
  String get settingsPermCameraTitle => '相机';

  @override
  String get settingsPermCameraDesc => '扫描配置二维码';

  @override
  String get settingsPermInstallTitle => '安装应用';

  @override
  String get settingsPermInstallDesc => '安装应用更新';

  @override
  String get settingsPermOpenAppSettings => '打开应用设置';

  @override
  String get settingsPermRevokeHint => '可在系统应用设置中撤销任意权限。';

  @override
  String get settingsPermTunHeader => 'TUN 模式（Linux）';

  @override
  String get settingsPermTunHeaderMacos => 'TUN 模式（macOS）';

  @override
  String get settingsPermTunPasswordlessTitle => '免密码 TUN';

  @override
  String get settingsPermTunDisabled => '已关闭免密码 TUN';

  @override
  String get appearanceNotifSectionTitle => '通知';

  @override
  String get appearanceNotifSpeedTitle => '通知中的连接速度';

  @override
  String get appearanceNotifUptimeTitle => '通知中的连接时间';

  @override
  String get appearanceNotifSubUpdatesTitle => '订阅更新通知';

  @override
  String get tunRememberInstalled => '已启用免密码 TUN';

  @override
  String get tunRememberFailed => '无法更改 TUN 授权';

  @override
  String get settingsRoutingPresetRefilterTitle => '俄罗斯封锁的网站（Re-filter）';

  @override
  String get settingsRoutingPresetWhitelistTitle => '俄罗斯移动网络白名单';

  @override
  String get settingsRoutingGeoUnknownTitle => '地理数据库中不存在，将被忽略';

  @override
  String get settingsRoutingGeoPickerTooltip => '插入地理代码';

  @override
  String get settingsRoutingGeoPickerTitle => '内置数据库中的地理代码';

  @override
  String get settingsRoutingGeoPickerSearchHint => '搜索，例如 telegram';

  @override
  String get settingsRoutingGeoPickerEmpty => '未找到匹配的代码';

  @override
  String get settingsRoutingGeoPickerGeosite => '域名（geosite）';

  @override
  String get settingsRoutingGeoPickerGeoip => 'IP 段（geoip）';

  @override
  String get settingsConnectionsTitle => '连接';

  @override
  String get connectionsEmpty => '暂未捕获到连接。';

  @override
  String get connectionsUnavailable => '连接列表不可用。';

  @override
  String get connectionsFilterHint => '按域名、IP、进程或规则筛选';

  @override
  String connectionsCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 个连接',
      zero: '无连接',
    );
    return '$_temp0';
  }

  @override
  String get connectionsPause => '暂停刷新';

  @override
  String get connectionsResume => '继续刷新';

  @override
  String get connectionsPaused => '已暂停';

  @override
  String get connectionsSourceApi => '内核实时数据';

  @override
  String get connectionsSourceLog => '来自内核日志';

  @override
  String get connectionsSourceUnavailable => '无数据源';

  @override
  String get connectionsRuleHint => '只有日志级别为 Info 时，内核才会记录域名和命中的规则。';

  @override
  String get connectionsRuleHintAction => '设为 Info';

  @override
  String get connectionsRuleHintApplied => '内核日志级别已设为 Info，重新连接后生效';

  @override
  String get connectionsRuleDefault => '无规则（默认动作）';

  @override
  String get connectionsRuleViaCore => '由内核决定（需要 Info 日志）';

  @override
  String get connectionsRuleViaCoreUnseen => '由内核决定，日志中没有它的决定';

  @override
  String get connectionsVerdictCore => '内核';

  @override
  String get connectionsVerdictProxy => '代理';

  @override
  String get connectionsVerdictDirect => '直连';

  @override
  String get connectionsVerdictBlock => '已阻止';

  @override
  String get connectionsClosed => '已关闭';

  @override
  String get connectionsAppNamesHint => '应用名称由系统提供，而系统只知道仍在进行的连接，已关闭的连接不会显示名称。';

  @override
  String get connectionsSplitTunnelNote => '被排除在隧道之外的应用不会列出：Android 让它们绕过隧道。带有 outside-vpn 规则的条目表示这类应用自行把连接发进隧道，被内核拒绝。';

  @override
  String get connectionsDetailsIp => 'IP';

  @override
  String get connectionsDetailsApp => '应用';

  @override
  String get connectionsDetailsRule => '规则';

  @override
  String get connectionsDetailsExit => '出口';

  @override
  String get connectionsDetailsInbound => '入口';

  @override
  String get connectionsDetailsSource => '来源';

  @override
  String get connectionsDetailsStarted => '开始';

  @override
  String get connectionsDetailsFirst => '最早';

  @override
  String get connectionsDetailsTraffic => '流量';

  @override
  String connectionsDetailsOpenFor(String time) {
    return '已打开 $time';
  }

  @override
  String connectionsDetailsRouteNamed(String name) {
    return '路由“$name”';
  }

  @override
  String get connectionsDetailsRouteFinal => '没有匹配的路由';

  @override
  String connectionsDetailsExitActive(String protocol) {
    return '$protocol，应用当前连接的服务器';
  }

  @override
  String connectionsDetailsExitRoute(String protocol) {
    return '$protocol，路由指定的服务器';
  }

  @override
  String get connectionsDetailsExitDirect => '绕过 VPN，使用本设备自己的地址';

  @override
  String get connectionsDetailsExitBlock => '连接被丢弃';

  @override
  String get connectionsDetailsCopy => '复制';

  @override
  String connectionsDetailsMembers(int count) {
    return '连接：$count';
  }

  @override
  String connectionsDetailsMore(int count) {
    return '还有 $count 个';
  }

  @override
  String get connectionsDetailsOpen => '打开';

  @override
  String get connectionsDetailsLists => '在内置列表中';

  @override
  String get connectionsDetailsListRouteOn => '路由已启用';

  @override
  String get connectionsDetailsListUnknown => '不在数据库中';

  @override
  String subscriptionsExpiredOn(String when) {
    return '订阅已到期（$when）';
  }

  @override
  String get subscriptionsExpiredHint => '服务商已不再更新服务器列表。请续订以继续使用。';

  @override
  String get subscriptionsExpiringNotifTitle => '订阅即将到期';

  @override
  String subscriptionsExpiringNotifBody(String name, String date) {
    return '“$name”将于 $date 到期，请续订以保持服务器可用。';
  }

  @override
  String get subscriptionsExpiredNotifTitle => '订阅已到期';

  @override
  String subscriptionsExpiredNotifBody(String name, String date) {
    return '“$name”已于 $date 到期。服务商已停止更新服务器列表，请续订以保持服务器可用。';
  }

  @override
  String get chainTitle => '代理链';

  @override
  String get chainNew => '新建代理链';

  @override
  String get chainCreate => '创建代理链';

  @override
  String get chainCreateDesc => '让流量依次经过多台服务器';

  @override
  String get chainGroupTitle => '代理链';

  @override
  String get chainNameLabel => '链名称';

  @override
  String get chainNameHint => '留空则按路线命名';

  @override
  String get chainHint => '流量自上而下。第一个节点是本设备直接连接的服务器，最后一个节点的地址才是网站看到的地址。';

  @override
  String get chainDeviceNode => '本设备';

  @override
  String get chainInternetNode => '互联网';

  @override
  String get chainAddNode => '添加节点';

  @override
  String get chainRemoveNode => '移除节点';

  @override
  String get chainExitNodeHint => '出口节点，网站看到的是它的地址';

  @override
  String get chainNodeMissing => '服务器已不存在，正在使用保存的副本';

  @override
  String get chainSave => '保存代理链';

  @override
  String get chainNeedsTwoNodes => '代理链至少需要两个节点';

  @override
  String get chainPickNode => '选择服务器';

  @override
  String get chainPickSearch => '搜索服务器';

  @override
  String chainPickEmpty(String core) {
    return '没有可由 $core 作为链节点的服务器。可在“关于”中选择其他内核。';
  }

  @override
  String get chainEdit => '编辑代理链';

  @override
  String get chainDelete => '删除代理链';

  @override
  String get chainRouteLabel => '路线';

  @override
  String chainMaxNodes(int max) {
    return '代理链最多 $max 个节点';
  }

  @override
  String chainDeleteConfirm(String name) {
    return '删除代理链“$name”？其中使用的服务器仍会保留在列表中。';
  }

  @override
  String chainNodesCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 个节点',
      zero: '无节点',
    );
    return '$_temp0';
  }

  @override
  String get settingsInternalsTitle => '关于';

  @override
  String get settingsInternalsSubtitle => '版本、内核、地理数据库与当前会话';

  @override
  String get aboutTelegramChat => 'Telegram 群聊';

  @override
  String get aboutDocs => '文档';

  @override
  String get settingsCoreXraySubtitle => '默认内核。运行链接、链式代理和现成的 Xray 配置。';

  @override
  String get settingsCoreMihomoSubtitle => '兼容 Clash 的内核。现成的 xray 配置仍由 Xray 处理。';

  @override
  String get settingsCoreHint => '下次连接时生效，当前会话不会重启。';

  @override
  String get settingsProxyAuthTitle => '代理密码';

  @override
  String get settingsProxyAuthSubtitle => '设备上的任何应用都能使用该代理';

  @override
  String get settingsProxyAuthUser => '用户名';

  @override
  String get settingsProxyAuthPass => '密码';

  @override
  String get settingsTunnelModeSection => '连接模式';

  @override
  String get settingsTunnelModeVpn => 'VPN';

  @override
  String get settingsTunnelModeVpnSubtitle => '设备的全部流量都经过隧道';

  @override
  String get settingsTunnelModeProxy => '代理';

  @override
  String get settingsTunnelModeProxySubtitle => '仅本地代理，不启用系统 VPN';

  @override
  String get settingsCoreSkipClash => '当前服务器是现成的 Clash 配置，无论选择哪个内核，都只能由 mihomo 运行。';

  @override
  String get settingsCoreSkipClashTemplate => '当前服务器的订阅带有 mihomo 分组：在开启“忽略订阅自带的规则”之前，无论选择哪个内核，其服务器都由 mihomo 运行。';

  @override
  String get settingsCoreSkipCustom => '当前服务器是现成的 Xray JSON 配置，因此无论选择哪个内核都由 libxray 运行。mihomo 需要普通链接的订阅。';

  @override
  String get settingsCoreSkipChainXrayOnly => '当前服务器是代理链，其中部分节点 mihomo 无法串联，无论选择哪个内核，都由 Xray 运行。';

  @override
  String get settingsCoreSkipChainMihomoOnly => '当前服务器是代理链，其中有只能由 mihomo 串联的节点（例如 AmneziaWG 配置），无论选择哪个内核，都由 mihomo 运行。';

  @override
  String get settingsCoreSkipAwg => '当前服务器是 AmneziaWG 配置，无论选择哪个内核，都由 mihomo 运行。';

  @override
  String get settingsCoreSkipPlatform => '此平台未附带 mihomo 内核，连接将改用 Xray 内核。';

  @override
  String get settingsCoreSkipLinkXrayOnly => '当前服务器的链接使用了 mihomo 在该协议下不支持的传输方式，无论选择哪个内核，都由 Xray 运行。';

  @override
  String get settingsCoreSkipLinkMihomoOnly => '当前服务器的链接使用了 Xray 26 已移除的传输方式，无论选择哪个内核，都由 mihomo 运行。';

  @override
  String get settingsInternalsCores => '内核';

  @override
  String get settingsInternalsGeo => '地理数据库';

  @override
  String get settingsInternalsSession => '当前会话';

  @override
  String get settingsInternalsExits => '应用为何被关闭';

  @override
  String get settingsInternalsExitsHint => '这些记录由系统自行保存。如果 VPN 在后台断开，请用顶部按钮复制并发送。';

  @override
  String get settingsInternalsExitSystem => '被系统或厂商固件结束';

  @override
  String get settingsInternalsExitMemory => '系统内存不足';

  @override
  String get settingsInternalsExitCrash => '应用崩溃';

  @override
  String get settingsInternalsExitUser => '被手动关闭';

  @override
  String get settingsInternalsExitUserOrUpdate => '被手动关闭或因更新关闭';

  @override
  String get settingsInternalsExitUpdate => '应用更新或权限变更';

  @override
  String get settingsInternalsExitSelf => '应用自行退出';

  @override
  String get settingsInternalsExitVpnOn => '当时 VPN 已开启';

  @override
  String get appLogTitle => '应用日志';

  @override
  String get appLogSubtitle => '按应用各部分查看发生了什么、哪里出了错';

  @override
  String get appLogSourceApp => '应用';

  @override
  String get appLogSourceAppDesc => '界面、订阅、连接';

  @override
  String get appLogSourceNative => '原生部分';

  @override
  String get appLogSourceNativeDesc => 'VPN 服务、快捷设置功能块、连接窗口';

  @override
  String get appLogSourceExitsDesc => '系统记录：应用何时、为何被关闭';

  @override
  String appLogProblems(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 个问题',
      zero: '没有问题',
    );
    return '$_temp0';
  }

  @override
  String get appLogOnlyProblems => '仅显示问题';

  @override
  String get appLogEmpty => '暂无内容';

  @override
  String get appLogCopyAll => '复制完整日志';

  @override
  String get appLogShareFile => '以文件形式发送日志';

  @override
  String get settingsInternalsBuild => '应用与设备';

  @override
  String get settingsInternalsCopyAll => '复制报告';

  @override
  String get settingsInternalsCopied => '报告已复制';

  @override
  String get settingsInternalsNoCores => '该平台未附带内核';

  @override
  String get settingsInternalsCoreMissing => '未找到';

  @override
  String get settingsInternalsVersionFromEngines => '由源码构建';

  @override
  String get settingsInternalsRoleCore => '代理引擎与 TUN';

  @override
  String get settingsInternalsRoleProxy => '代理引擎';

  @override
  String get settingsInternalsRoleTun => 'TUN 设备';

  @override
  String settingsInternalsGeoCodes(int count) {
    return '代码数：$count';
  }

  @override
  String get settingsInternalsGeoTrimmed => '国家数据库为精简版';

  @override
  String get settingsInternalsGeoTrimmedHint => '只含应用自身预设需要的代码；使用其他国家的规则会被丢弃。';

  @override
  String get settingsInternalsGeoDownload => '下载完整数据库';

  @override
  String settingsInternalsGeoDownloadFailed(String error) {
    return '下载失败：$error';
  }

  @override
  String get settingsInternalsStatus => '状态';

  @override
  String get settingsInternalsStatusError => '错误';

  @override
  String get settingsInternalsEngine => '引擎';

  @override
  String get settingsInternalsMode => '模式';

  @override
  String get settingsInternalsPorts => '本地端口';

  @override
  String get settingsInternalsClashPort => 'Clash API 端口';

  @override
  String get settingsInternalsUptime => '已运行';

  @override
  String get settingsInternalsCorePids => '内核进程';

  @override
  String get settingsInternalsElevated => '管理员权限';

  @override
  String get settingsInternalsYes => '是';

  @override
  String get settingsInternalsNo => '否';

  @override
  String get settingsInternalsAppVersion => '应用版本';

  @override
  String get settingsInternalsPackage => '包名';

  @override
  String get settingsInternalsOs => '系统';

  @override
  String get settingsInternalsAbi => '架构';

  @override
  String get settingsInternalsDart => 'Dart';

  @override
  String get settingsInternalsBuildMode => '构建';

  @override
  String get settingsInternalsUnavailable => '—';

  @override
  String get appearanceCustomColorTitle => '自定义颜色';

  @override
  String get appearanceCustomColorSheetTitle => '自定义颜色';

  @override
  String get appearanceCustomColorHue => '色相';

  @override
  String get appearanceCustomColorSaturation => '饱和度';

  @override
  String get appearanceCustomColorBrightness => '明度';

  @override
  String get appearanceCustomColorHex => 'HEX 代码';

  @override
  String get appearanceCustomColorInvalid => '六位十六进制数字，例如 7B2CBF';

  @override
  String get appearanceCustomColorApply => '应用';

  @override
  String get appearanceCustomColorVariant => '调色方式';

  @override
  String get appearanceCustomColorVariantCalm => '柔和';

  @override
  String get appearanceCustomColorVariantVibrant => '鲜艳';

  @override
  String get appearanceCustomColorVariantExact => '精确';

  @override
  String get appearanceCustomColorVariantHint => '饱和度和明度只在“精确”下起作用，另外两种会自行调配。';

  @override
  String get appearanceUiScaleTitle => '界面大小';

  @override
  String get appearanceUiScaleSubtitle => '缩放整个界面，在系统缩放之上生效';

  @override
  String get appearanceIconShapeTitle => '图标形状';

  @override
  String get appearanceIconShapeCircle => '圆形';

  @override
  String get subscriptionCardThemeTitle => '背景';

  @override
  String get subscriptionCardThemeNone => '无';

  @override
  String get subscriptionCardThemeInServers => '在服务器列表中显示';

  @override
  String get subscriptionCardLookTitle => '卡片外观';

  @override
  String get subscriptionCardVeilTitle => '图片压暗';

  @override
  String get subscriptionCardVeilNone => '关';

  @override
  String get subscriptionCardVeilLight => '轻';

  @override
  String get subscriptionCardVeilMedium => '中';

  @override
  String get subscriptionCardVeilStrong => '重';

  @override
  String get subscriptionCardAutoSelect => '显示“自动”按钮';

  @override
  String get subscriptionCardAutoSelectHint => '由应用自动选择和切换服务器';

  @override
  String get subscriptionCardContentTitle => '显示内容';

  @override
  String get subscriptionCardPresetFull => '完整';

  @override
  String get subscriptionCardPresetCompact => '紧凑';

  @override
  String get subscriptionCardPresetMinimal => '极简';

  @override
  String get subscriptionCardPresetCustom => '自定义';

  @override
  String get subscriptionCardElementAnnounce => '服务商公告';

  @override
  String get subscriptionCardElementUsage => '流量';

  @override
  String get subscriptionCardElementMeta => '到期与更新时间';

  @override
  String get subscriptionCardElementActions => '按钮';

  @override
  String get subscriptionCardContentHint => '警告始终显示：订阅过期、不安全链接、更新失败。';

  @override
  String get appearanceIconShapeSquare => '方形';

  @override
  String get appearanceIconShapeArch => '拱形';

  @override
  String get appearanceSectionServers => '服务器列表';

  @override
  String get appearanceSectionUnderButton => '连接按钮下方';

  @override
  String get appearanceSectionConnectPanel => '主屏幕';

  @override
  String get appearanceConnectPanelLegacy => '经典';

  @override
  String get appearanceConnectPanelModern => '现代';

  @override
  String get appearanceBarMainland => '大陆';

  @override
  String get appearanceBarIslands => '岛屿';

  @override
  String get appearancePartTop => '屏幕顶部';

  @override
  String get appearancePartBottom => '底部栏';

  @override
  String get appearanceSectionFeel => '触摸反馈';

  @override
  String get appearanceIconShapeClover => '四叶草';

  @override
  String get appearanceIconShapeCookie => '曲奇';

  @override
  String get appearanceIconShapeFlower => '花朵';

  @override
  String get appearanceIconShapeSlanted => '斜角';

  @override
  String get appearanceIconShapePill => '胶囊';

  @override
  String get appearanceIconShapeGem => '宝石';

  @override
  String get appearanceIconShapeSunny => '太阳';

  @override
  String get appearanceIconShapePuffy => '云朵';

  @override
  String get appearanceIconShapePebble => '鹅卵石';

  @override
  String get cardImageRejectAspect => '图片对卡片来说太高了，请选择宽幅图片，约 3:2 到 5:1。';

  @override
  String cardImageRejectSmall(int width) {
    return '图片太小：宽度至少 $width px。';
  }

  @override
  String cardImageRejectLarge(int width) {
    return '图片太大：宽度最多 $width px。';
  }

  @override
  String get cardImageRejectUnreadable => '无法读取该图片。';

  @override
  String get backupTransferTitle => '传到另一台设备';

  @override
  String get backupTransferOpen => '转移到另一台设备';

  @override
  String get backupTransferReceive => '接收备份';

  @override
  String get backupTransferReceiveHint => '来自同一网络中的另一台设备';

  @override
  String get backupTransferGive => '发送备份';

  @override
  String get backupTransferGiveHint => '发给同一网络中的另一台设备';

  @override
  String get backupTransferScan => '扫描二维码';

  @override
  String get backupTransferScanHint => '另一台设备屏幕上的二维码';

  @override
  String get backupTransferHowTo => '在另一台设备上打开“备份与恢复”并扫描此二维码。两台设备需连接同一 Wi-Fi 网络。';

  @override
  String get backupTransferWaitingReceive => '正在等待备份…';

  @override
  String get backupTransferWaitingGive => '正在等待对方取走备份…';

  @override
  String get backupTransferGiven => '备份已被取走';

  @override
  String get backupTransferNoNetwork => '此设备未连接网络';

  @override
  String get backupTransferSendTitle => '发送备份';

  @override
  String backupTransferSendMessage(Object host) {
    return '此设备的备份将发送到 $host，在那里选择要恢复的内容。';
  }

  @override
  String get backupTransferSendAction => '发送';

  @override
  String get backupTransferSent => '备份已发送';

  @override
  String get backupTransferFetchTitle => '接收备份';

  @override
  String backupTransferFetching(Object host) {
    return '正在从 $host 获取备份…';
  }

  @override
  String get backupTransferRetry => '重试';

  @override
  String get backupTransferNotOurCode => '这不是 keqdroid 的备份二维码';

  @override
  String get backupTransferUnreachable => '设备无响应。两台设备需连接同一 Wi-Fi 网络，电脑上还需在防火墙中允许 keqdroid';

  @override
  String get backupTransferExpired => '此二维码已被使用或已关闭。请在另一台设备上重新打开';

  @override
  String backupTransferRejected(Object error) {
    return '无法传输备份：$error';
  }

  @override
  String get backupFromReleaseBuild => '此备份由 keqdroid 正式版生成，而当前版本没有它的密钥';

  @override
  String get subscriptionMoveUp => '上移';

  @override
  String get subscriptionMoveDown => '下移';

  @override
  String get subscriptionLockOrder => '锁定顺序';

  @override
  String get routingBypassStalledTitle => '绕过卡住的网站';

  @override
  String get routingBypassStalledSubtitle => '当运营商中断直连加载时改走 VPN';

  @override
  String get settingsRoutingPresetTorrentTitle => 'BT 下载';

  @override
  String get settingsRoutingPresetBanksGovTitle => '银行与政务服务';

  @override
  String get settingsRoutingPresetAiTitle => 'AI 服务';

  @override
  String get settingsRoutingPresetMessengersTitle => '即时通讯';

  @override
  String get settingsRoutingPresetStreamingTitle => '视频与音乐';

  @override
  String get settingsRoutingPresetGamesTitle => '游戏';
}
