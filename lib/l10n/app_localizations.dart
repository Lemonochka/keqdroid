import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' as intl;

import 'app_localizations_de.dart';
import 'app_localizations_en.dart';
import 'app_localizations_fa.dart';
import 'app_localizations_ru.dart';
import 'app_localizations_zh.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppLocalizations
/// returned by `AppLocalizations.of(context)`.
///
/// Applications need to include `AppLocalizations.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'l10n/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: AppLocalizations.localizationsDelegates,
///   supportedLocales: AppLocalizations.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the AppLocalizations.supportedLocales
/// property.
abstract class AppLocalizations {
  AppLocalizations(String locale) : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static AppLocalizations? of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations);
  }

  static const LocalizationsDelegate<AppLocalizations> delegate = _AppLocalizationsDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegate, GlobalCupertinoLocalizations.delegate,
  /// and GlobalWidgetsLocalizations.delegate.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates = <LocalizationsDelegate<dynamic>>[
    delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
  ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[
    Locale('de'),
    Locale('en'),
    Locale('fa'),
    Locale('ru'),
    Locale('zh')
  ];

  /// No description provided for @appTitle.
  ///
  /// In en, this message translates to:
  /// **'keqdroid'**
  String get appTitle;

  /// No description provided for @vpnConnectedTo.
  ///
  /// In en, this message translates to:
  /// **'Connected to: {serverName}'**
  String vpnConnectedTo(Object serverName);

  /// No description provided for @vpnConnecting.
  ///
  /// In en, this message translates to:
  /// **'Connecting...'**
  String get vpnConnecting;

  /// No description provided for @vpnDisconnecting.
  ///
  /// In en, this message translates to:
  /// **'Disconnecting...'**
  String get vpnDisconnecting;

  /// No description provided for @vpnTapToConnect.
  ///
  /// In en, this message translates to:
  /// **'Tap to connect to {serverName}'**
  String vpnTapToConnect(Object serverName);

  /// No description provided for @vpnSelectServer.
  ///
  /// In en, this message translates to:
  /// **'Select a server below'**
  String get vpnSelectServer;

  /// No description provided for @vpnSelectServerFirst.
  ///
  /// In en, this message translates to:
  /// **'Select a server first'**
  String get vpnSelectServerFirst;

  /// No description provided for @updateTitle.
  ///
  /// In en, this message translates to:
  /// **'Update Available'**
  String get updateTitle;

  /// No description provided for @updateWhatsNew.
  ///
  /// In en, this message translates to:
  /// **'What\'s new:'**
  String get updateWhatsNew;

  /// No description provided for @updateActionLater.
  ///
  /// In en, this message translates to:
  /// **'Later'**
  String get updateActionLater;

  /// No description provided for @updateActionNow.
  ///
  /// In en, this message translates to:
  /// **'Update'**
  String get updateActionNow;

  /// No description provided for @updateActionCancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get updateActionCancel;

  /// No description provided for @updateApplying.
  ///
  /// In en, this message translates to:
  /// **'Applying update...'**
  String get updateApplying;

  /// No description provided for @errorSubscriptionTitle.
  ///
  /// In en, this message translates to:
  /// **'Subscription error'**
  String get errorSubscriptionTitle;

  /// No description provided for @errorConnectionPermission.
  ///
  /// In en, this message translates to:
  /// **'Connection failed: permission'**
  String get errorConnectionPermission;

  /// No description provided for @errorConnectionNetwork.
  ///
  /// In en, this message translates to:
  /// **'Connection failed: network'**
  String get errorConnectionNetwork;

  /// No description provided for @errorConnectionConfig.
  ///
  /// In en, this message translates to:
  /// **'Connection failed: config'**
  String get errorConnectionConfig;

  /// No description provided for @errorConnectionAuth.
  ///
  /// In en, this message translates to:
  /// **'Connection failed: auth'**
  String get errorConnectionAuth;

  /// No description provided for @errorConnectionGeneric.
  ///
  /// In en, this message translates to:
  /// **'Connection error'**
  String get errorConnectionGeneric;

  /// No description provided for @errorProviderConfigTitle.
  ///
  /// In en, this message translates to:
  /// **'Provider configuration required'**
  String get errorProviderConfigTitle;

  /// No description provided for @errorProviderNoHostsMessage.
  ///
  /// In en, this message translates to:
  /// **'Provider has no hosts assigned to this subscription.'**
  String get errorProviderNoHostsMessage;

  /// No description provided for @errorProviderNoHostsAction.
  ///
  /// In en, this message translates to:
  /// **'Open provider panel, add or assign hosts, then refresh subscription.'**
  String get errorProviderNoHostsAction;

  /// No description provided for @errorActionLabel.
  ///
  /// In en, this message translates to:
  /// **'Action: {action}'**
  String errorActionLabel(Object action);

  /// No description provided for @splitTunnelingTitle.
  ///
  /// In en, this message translates to:
  /// **'Split Tunneling'**
  String get splitTunnelingTitle;

  /// No description provided for @splitModeAllApps.
  ///
  /// In en, this message translates to:
  /// **'All apps'**
  String get splitModeAllApps;

  /// No description provided for @splitModeSelectedOnly.
  ///
  /// In en, this message translates to:
  /// **'Selected only'**
  String get splitModeSelectedOnly;

  /// No description provided for @splitModeAllExceptSelected.
  ///
  /// In en, this message translates to:
  /// **'All except selected'**
  String get splitModeAllExceptSelected;

  /// No description provided for @splitSearchHint.
  ///
  /// In en, this message translates to:
  /// **'Search apps...'**
  String get splitSearchHint;

  /// No description provided for @splitNoAppsFound.
  ///
  /// In en, this message translates to:
  /// **'No apps found'**
  String get splitNoAppsFound;

  /// No description provided for @splitFailedLoadApps.
  ///
  /// In en, this message translates to:
  /// **'Failed to load apps: {error}'**
  String splitFailedLoadApps(Object error);

  /// No description provided for @splitSelectedAppsCount.
  ///
  /// In en, this message translates to:
  /// **'{count} app(s) selected'**
  String splitSelectedAppsCount(int count);

  /// No description provided for @splitHideSystemApps.
  ///
  /// In en, this message translates to:
  /// **'Hide system apps'**
  String get splitHideSystemApps;

  /// No description provided for @splitShowSystemApps.
  ///
  /// In en, this message translates to:
  /// **'Show system apps'**
  String get splitShowSystemApps;

  /// No description provided for @splitAddRussianAppsBypass.
  ///
  /// In en, this message translates to:
  /// **'Add Russian apps to bypass'**
  String get splitAddRussianAppsBypass;

  /// No description provided for @splitClear.
  ///
  /// In en, this message translates to:
  /// **'Clear'**
  String get splitClear;

  /// No description provided for @splitNoRussianAppsFound.
  ///
  /// In en, this message translates to:
  /// **'No Russian apps found in the installed apps list'**
  String get splitNoRussianAppsFound;

  /// No description provided for @splitRussianAppsAlreadyAdded.
  ///
  /// In en, this message translates to:
  /// **'All Russian apps already in bypass list'**
  String get splitRussianAppsAlreadyAdded;

  /// No description provided for @splitAddedRussianApps.
  ///
  /// In en, this message translates to:
  /// **'Added {count} Russian app(s) to bypass list'**
  String splitAddedRussianApps(int count);

  /// No description provided for @navServers.
  ///
  /// In en, this message translates to:
  /// **'Servers'**
  String get navServers;

  /// No description provided for @navSubscriptions.
  ///
  /// In en, this message translates to:
  /// **'Subscriptions'**
  String get navSubscriptions;

  /// No description provided for @navSettings.
  ///
  /// In en, this message translates to:
  /// **'Settings'**
  String get navSettings;

  /// No description provided for @serversEmptyTitle.
  ///
  /// In en, this message translates to:
  /// **'No servers yet'**
  String get serversEmptyTitle;

  /// No description provided for @serversEmptyHint.
  ///
  /// In en, this message translates to:
  /// **'Add a subscription in the Subscriptions tab'**
  String get serversEmptyHint;

  /// No description provided for @subscriptionsTitle.
  ///
  /// In en, this message translates to:
  /// **'Subscriptions'**
  String get subscriptionsTitle;

  /// No description provided for @subscriptionsAddButton.
  ///
  /// In en, this message translates to:
  /// **'Add subscription'**
  String get subscriptionsAddButton;

  /// No description provided for @subscriptionsEmptyTitle.
  ///
  /// In en, this message translates to:
  /// **'No subscriptions'**
  String get subscriptionsEmptyTitle;

  /// No description provided for @subscriptionsEmptyHint.
  ///
  /// In en, this message translates to:
  /// **'Tap + to add a subscription URL'**
  String get subscriptionsEmptyHint;

  /// No description provided for @settingsTitle.
  ///
  /// In en, this message translates to:
  /// **'Settings'**
  String get settingsTitle;

  /// No description provided for @settingsThemeTitle.
  ///
  /// In en, this message translates to:
  /// **'Appearance'**
  String get settingsThemeTitle;

  /// No description provided for @settingsSplitTitle.
  ///
  /// In en, this message translates to:
  /// **'Split Tunneling'**
  String get settingsSplitTitle;

  /// No description provided for @settingsRoutingTitle.
  ///
  /// In en, this message translates to:
  /// **'Routing'**
  String get settingsRoutingTitle;

  /// No description provided for @settingsSplitConfigured.
  ///
  /// In en, this message translates to:
  /// **'{count} apps configured'**
  String settingsSplitConfigured(int count);

  /// No description provided for @settingsRoutingPresetsTitle.
  ///
  /// In en, this message translates to:
  /// **'Ready-made lists'**
  String get settingsRoutingPresetsTitle;

  /// No description provided for @settingsRoutingPresetRuTitle.
  ///
  /// In en, this message translates to:
  /// **'Russian sites'**
  String get settingsRoutingPresetRuTitle;

  /// No description provided for @settingsRoutingPresetIrTitle.
  ///
  /// In en, this message translates to:
  /// **'Iranian sites'**
  String get settingsRoutingPresetIrTitle;

  /// No description provided for @settingsRoutingPresetAdsTitle.
  ///
  /// In en, this message translates to:
  /// **'Ads & trackers'**
  String get settingsRoutingPresetAdsTitle;

  /// No description provided for @settingsRoutingDirectTitle.
  ///
  /// In en, this message translates to:
  /// **'Direct'**
  String get settingsRoutingDirectTitle;

  /// No description provided for @settingsRoutingProxyTitle.
  ///
  /// In en, this message translates to:
  /// **'Via VPN'**
  String get settingsRoutingProxyTitle;

  /// No description provided for @settingsRoutingBlockTitle.
  ///
  /// In en, this message translates to:
  /// **'Block'**
  String get settingsRoutingBlockTitle;

  /// No description provided for @settingsRoutingFinalTitle.
  ///
  /// In en, this message translates to:
  /// **'Everything else'**
  String get settingsRoutingFinalTitle;

  /// No description provided for @settingsRoutingReconnect.
  ///
  /// In en, this message translates to:
  /// **'Reconnect'**
  String get settingsRoutingReconnect;

  /// No description provided for @routingCheatSheetTitle.
  ///
  /// In en, this message translates to:
  /// **'How to write rules'**
  String get routingCheatSheetTitle;

  /// No description provided for @routingCheatSheetBody.
  ///
  /// In en, this message translates to:
  /// **'A route reads “who → what → where”. In Custom sites each line is a domain, an IP, a geo tag or a link to a list, and where they go is the route’s own choice: direct, via VPN or blocked.\n\n## Domains\nvk.com — the domain itself and all its subdomains\nru — anything ending in .ru (a bare word, no dot)\n.example.com and *.example.com — the same as example.com\nfull:example.com — exactly this host, no subdomains\nregexp:… — a regex, if you really need to get fancy\n\n## IP addresses\n1.2.3.4 or 2001:db8::1 — a single address\n10.0.0.0/8 — a whole range (CIDR)\n\n## GeoIP: by country\ngeoip:ru — every Russian IP. Plus ready-made lists: geoip:private (local network), geoip:telegram, geoip:discord, geoip:steam, geoip:aws, geoip:refilter.\n\n## GeoSite: ready-made lists\ngeosite:google, geosite:netflix, geosite:telegram, geosite:category-ads-all…\nThese aren\'t countries but service categories someone already put together for you.\nHardly any countries here (just geolocation-cn and geolocation-!cn), so by-country is geoip\'s job.\n\n## Order\nTop to bottom, as on the screen: blocking, specific apps, all apps. Among all apps, a new Direct route lands above Via VPN. You can change the order: press and hold a route, then drag it up or down. Your server always goes direct before anything else, or you would get a loop. Whatever matches no route follows the Everything else row.'**
  String get routingCheatSheetBody;

  /// No description provided for @settingsRoutingItemCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{empty} =1{1 entry} other{{count} entries}}'**
  String settingsRoutingItemCount(int count);

  /// No description provided for @routePickEmpty.
  ///
  /// In en, this message translates to:
  /// **'No servers the current core can run as a separate outbound. A ready-made config fits only its own core, and chains fit only mihomo.'**
  String get routePickEmpty;

  /// No description provided for @settingsRoutingRouteCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{no routes} =1{1 route} other{{count} routes}}'**
  String settingsRoutingRouteCount(int count);

  /// No description provided for @routesSectionBlock.
  ///
  /// In en, this message translates to:
  /// **'Blocking'**
  String get routesSectionBlock;

  /// No description provided for @routesSectionApps.
  ///
  /// In en, this message translates to:
  /// **'Apps'**
  String get routesSectionApps;

  /// No description provided for @routesSectionAllApps.
  ///
  /// In en, this message translates to:
  /// **'All apps'**
  String get routesSectionAllApps;

  /// No description provided for @routesHint.
  ///
  /// In en, this message translates to:
  /// **'The Direct, Via VPN and Block lists are now routes. Tap a route to change it.'**
  String get routesHint;

  /// No description provided for @routesHintDismiss.
  ///
  /// In en, this message translates to:
  /// **'Got it'**
  String get routesHintDismiss;

  /// No description provided for @routeNew.
  ///
  /// In en, this message translates to:
  /// **'New route'**
  String get routeNew;

  /// No description provided for @routeNewSubtitle.
  ///
  /// In en, this message translates to:
  /// **'An app, sites or a ready-made list'**
  String get routeNewSubtitle;

  /// No description provided for @routeNewSubtitleSites.
  ///
  /// In en, this message translates to:
  /// **'Sites or a ready-made list'**
  String get routeNewSubtitleSites;

  /// No description provided for @routeEditorTitle.
  ///
  /// In en, this message translates to:
  /// **'Route'**
  String get routeEditorTitle;

  /// No description provided for @routeWho.
  ///
  /// In en, this message translates to:
  /// **'Who'**
  String get routeWho;

  /// No description provided for @routeWhat.
  ///
  /// In en, this message translates to:
  /// **'What'**
  String get routeWhat;

  /// No description provided for @routeWhere.
  ///
  /// In en, this message translates to:
  /// **'Where'**
  String get routeWhere;

  /// No description provided for @routeWhoAllSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Everything that goes through the VPN'**
  String get routeWhoAllSubtitle;

  /// No description provided for @routeWhoApps.
  ///
  /// In en, this message translates to:
  /// **'Specific apps'**
  String get routeWhoApps;

  /// No description provided for @routeWhoDone.
  ///
  /// In en, this message translates to:
  /// **'Done · {count}'**
  String routeWhoDone(int count);

  /// No description provided for @routeWhatAll.
  ///
  /// In en, this message translates to:
  /// **'All traffic'**
  String get routeWhatAll;

  /// No description provided for @routeWhatAllSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Everything the app opens'**
  String get routeWhatAllSubtitle;

  /// No description provided for @routeWhatSites.
  ///
  /// In en, this message translates to:
  /// **'Custom sites'**
  String get routeWhatSites;

  /// No description provided for @routeWhatSitesSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Domains, IPs and links to lists'**
  String get routeWhatSitesSubtitle;

  /// No description provided for @routeWhatPresetValue.
  ///
  /// In en, this message translates to:
  /// **'Ready-made list · {name}'**
  String routeWhatPresetValue(String name);

  /// No description provided for @routeWhatSitesValue.
  ///
  /// In en, this message translates to:
  /// **'Custom sites · {entries}'**
  String routeWhatSitesValue(String entries);

  /// No description provided for @routeWhereVpnSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Through the server the app is connected to'**
  String get routeWhereVpnSubtitle;

  /// No description provided for @routeWhereDirectSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Bypassing the VPN'**
  String get routeWhereDirectSubtitle;

  /// No description provided for @routeWhereBlockSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Connections are not opened'**
  String get routeWhereBlockSubtitle;

  /// No description provided for @routeWhereServers.
  ///
  /// In en, this message translates to:
  /// **'Another server'**
  String get routeWhereServers;

  /// No description provided for @routeToVpn.
  ///
  /// In en, this message translates to:
  /// **'via VPN'**
  String get routeToVpn;

  /// No description provided for @routeToDirect.
  ///
  /// In en, this message translates to:
  /// **'direct'**
  String get routeToDirect;

  /// No description provided for @routeToBlock.
  ///
  /// In en, this message translates to:
  /// **'block'**
  String get routeToBlock;

  /// No description provided for @routeAllTrafficShort.
  ///
  /// In en, this message translates to:
  /// **'all traffic'**
  String get routeAllTrafficShort;

  /// No description provided for @routeDisabledShort.
  ///
  /// In en, this message translates to:
  /// **'off'**
  String get routeDisabledShort;

  /// No description provided for @routeEnabled.
  ///
  /// In en, this message translates to:
  /// **'Route enabled'**
  String get routeEnabled;

  /// No description provided for @routeDeleteConfirm.
  ///
  /// In en, this message translates to:
  /// **'Delete this route?'**
  String get routeDeleteConfirm;

  /// No description provided for @routeServerMissing.
  ///
  /// In en, this message translates to:
  /// **'server is gone, goes via VPN'**
  String get routeServerMissing;

  /// No description provided for @routeServerUnsupported.
  ///
  /// In en, this message translates to:
  /// **'the current core can\'t use this server, goes via VPN'**
  String get routeServerUnsupported;

  /// No description provided for @routeProtocol.
  ///
  /// In en, this message translates to:
  /// **'Protocol'**
  String get routeProtocol;

  /// No description provided for @routeProtocolAny.
  ///
  /// In en, this message translates to:
  /// **'Any'**
  String get routeProtocolAny;

  /// No description provided for @routeProtocolAnySubtitle.
  ///
  /// In en, this message translates to:
  /// **'TCP and UDP'**
  String get routeProtocolAnySubtitle;

  /// No description provided for @routeProtocolTcpSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Websites, apps, downloads'**
  String get routeProtocolTcpSubtitle;

  /// No description provided for @routeProtocolUdpSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Calls, games, QUIC'**
  String get routeProtocolUdpSubtitle;

  /// No description provided for @routePort.
  ///
  /// In en, this message translates to:
  /// **'Port'**
  String get routePort;

  /// No description provided for @routePortHint.
  ///
  /// In en, this message translates to:
  /// **'All ports'**
  String get routePortHint;

  /// No description provided for @routePortHelp.
  ///
  /// In en, this message translates to:
  /// **'Empty means all ports. One, several or a range: 443, 80, 27000-27050'**
  String get routePortHelp;

  /// No description provided for @routePortsAll.
  ///
  /// In en, this message translates to:
  /// **'all ports'**
  String get routePortsAll;

  /// No description provided for @routePortValue.
  ///
  /// In en, this message translates to:
  /// **'port {port}'**
  String routePortValue(String port);

  /// No description provided for @routePortsValue.
  ///
  /// In en, this message translates to:
  /// **'ports {ports}'**
  String routePortsValue(String ports);

  /// No description provided for @routePortsInvalid.
  ///
  /// In en, this message translates to:
  /// **'the port is not a number from 1 to 65535, the route does nothing'**
  String get routePortsInvalid;

  /// No description provided for @routeAllTrafficNeedsProtocol.
  ///
  /// In en, this message translates to:
  /// **'all traffic of all apps already goes by Everything else, pick a protocol or a port'**
  String get routeAllTrafficNeedsProtocol;

  /// No description provided for @routeWhatAllProtocolSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Any site, only over the chosen protocol'**
  String get routeWhatAllProtocolSubtitle;

  /// No description provided for @routeAppsUnsupported.
  ///
  /// In en, this message translates to:
  /// **'the current core can\'t tell apps apart, the route does nothing'**
  String get routeAppsUnsupported;

  /// No description provided for @routeAppsNeedTun.
  ///
  /// In en, this message translates to:
  /// **'works only in TUN mode'**
  String get routeAppsNeedTun;

  /// No description provided for @routeAppsNeedVpn.
  ///
  /// In en, this message translates to:
  /// **'works only in VPN mode'**
  String get routeAppsNeedVpn;

  /// No description provided for @routingProfileMain.
  ///
  /// In en, this message translates to:
  /// **'Main'**
  String get routingProfileMain;

  /// No description provided for @routingIgnoreProviderRules.
  ///
  /// In en, this message translates to:
  /// **'Ignore provider rules'**
  String get routingIgnoreProviderRules;

  /// No description provided for @routingIgnoreProviderRulesHint.
  ///
  /// In en, this message translates to:
  /// **'Only your routes apply'**
  String get routingIgnoreProviderRulesHint;

  /// No description provided for @routingIgnoreFromProvider.
  ///
  /// In en, this message translates to:
  /// **'Ignore from provider'**
  String get routingIgnoreFromProvider;

  /// No description provided for @routingIgnoreProviderRulesChip.
  ///
  /// In en, this message translates to:
  /// **'Rules'**
  String get routingIgnoreProviderRulesChip;

  /// No description provided for @routingIgnoreProviderDnsChip.
  ///
  /// In en, this message translates to:
  /// **'DNS'**
  String get routingIgnoreProviderDnsChip;

  /// No description provided for @routingIgnoreProviderDnsHint.
  ///
  /// In en, this message translates to:
  /// **'The DNS from the app settings applies'**
  String get routingIgnoreProviderDnsHint;

  /// No description provided for @routingProfileScopeAll.
  ///
  /// In en, this message translates to:
  /// **'All subscriptions and your own servers'**
  String get routingProfileScopeAll;

  /// No description provided for @routingProfileScopeRest.
  ///
  /// In en, this message translates to:
  /// **'Other subscriptions and your own servers'**
  String get routingProfileScopeRest;

  /// No description provided for @routingProfileRouteCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{no routes} =1{1 route} other{{count} routes}}'**
  String routingProfileRouteCount(int count);

  /// No description provided for @routingProfileFinal.
  ///
  /// In en, this message translates to:
  /// **'everything else → {target}'**
  String routingProfileFinal(String target);

  /// No description provided for @routingProfileOff.
  ///
  /// In en, this message translates to:
  /// **'Off: the main profile applies'**
  String get routingProfileOff;

  /// No description provided for @routingProfileNoSubscriptions.
  ///
  /// In en, this message translates to:
  /// **'Not linked to any subscription'**
  String get routingProfileNoSubscriptions;

  /// No description provided for @routingProfileNew.
  ///
  /// In en, this message translates to:
  /// **'New profile'**
  String get routingProfileNew;

  /// No description provided for @routingProfileName.
  ///
  /// In en, this message translates to:
  /// **'Name'**
  String get routingProfileName;

  /// No description provided for @routingProfileForSubscriptions.
  ///
  /// In en, this message translates to:
  /// **'For subscriptions'**
  String get routingProfileForSubscriptions;

  /// No description provided for @routingProfileSubOnOther.
  ///
  /// In en, this message translates to:
  /// **'now on profile “{name}”'**
  String routingProfileSubOnOther(String name);

  /// No description provided for @routingProfileStartFrom.
  ///
  /// In en, this message translates to:
  /// **'Start from'**
  String get routingProfileStartFrom;

  /// No description provided for @routingProfileStartCopy.
  ///
  /// In en, this message translates to:
  /// **'A copy of the main profile'**
  String get routingProfileStartCopy;

  /// No description provided for @routingProfileStartCopyHint.
  ///
  /// In en, this message translates to:
  /// **'The same routes, then adjust them for the subscription'**
  String get routingProfileStartCopyHint;

  /// No description provided for @routingProfileStartEmpty.
  ///
  /// In en, this message translates to:
  /// **'An empty profile'**
  String get routingProfileStartEmpty;

  /// No description provided for @routingProfileStartEmptyHint.
  ///
  /// In en, this message translates to:
  /// **'Only everything else through the VPN'**
  String get routingProfileStartEmptyHint;

  /// No description provided for @routingProfileCreate.
  ///
  /// In en, this message translates to:
  /// **'Create'**
  String get routingProfileCreate;

  /// No description provided for @routingProfileNoSubscriptionsYet.
  ///
  /// In en, this message translates to:
  /// **'No subscriptions yet: a profile applies to the servers of subscriptions'**
  String get routingProfileNoSubscriptionsYet;

  /// No description provided for @routingProfileRenameTitle.
  ///
  /// In en, this message translates to:
  /// **'Rename profile'**
  String get routingProfileRenameTitle;

  /// No description provided for @routingProfileSubscriptions.
  ///
  /// In en, this message translates to:
  /// **'Subscriptions'**
  String get routingProfileSubscriptions;

  /// No description provided for @routingProfileDeleteConfirm.
  ///
  /// In en, this message translates to:
  /// **'Delete the profile “{name}”? Its subscriptions go back to the main profile.'**
  String routingProfileDeleteConfirm(String name);

  /// No description provided for @routeSplitExcluded.
  ///
  /// In en, this message translates to:
  /// **'split tunneling sends {apps} around the VPN'**
  String routeSplitExcluded(String apps);

  /// No description provided for @routeRefilterUnmatched.
  ///
  /// In en, this message translates to:
  /// **'Everything else now goes direct'**
  String get routeRefilterUnmatched;

  /// No description provided for @settingsRoutingLinkDomains.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 domain from links} other{{formatted} domains from links}}'**
  String settingsRoutingLinkDomains(int count, String formatted);

  /// No description provided for @settingsRoutingCountWithLinks.
  ///
  /// In en, this message translates to:
  /// **'{items}, {links}'**
  String settingsRoutingCountWithLinks(String items, String links);

  /// No description provided for @ruleListDomainCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 domain} other{{formatted} domains}}'**
  String ruleListDomainCount(int count, String formatted);

  /// No description provided for @ruleListLoaded.
  ///
  /// In en, this message translates to:
  /// **'{host} — {domains}, updated {when}'**
  String ruleListLoaded(String host, String domains, String when);

  /// No description provided for @ruleListLoadedStale.
  ///
  /// In en, this message translates to:
  /// **'{host} — {domains}, updated {when}; the latest copy did not download'**
  String ruleListLoadedStale(String host, String domains, String when);

  /// No description provided for @ruleListLoading.
  ///
  /// In en, this message translates to:
  /// **'{host} — downloading…'**
  String ruleListLoading(String host);

  /// No description provided for @ruleListFailedNetwork.
  ///
  /// In en, this message translates to:
  /// **'{host} — not downloaded, will retry on the next connection'**
  String ruleListFailedNetwork(String host);

  /// No description provided for @ruleListFailedInsecure.
  ///
  /// In en, this message translates to:
  /// **'{host} — the link must start with https'**
  String ruleListFailedInsecure(String host);

  /// No description provided for @ruleListFailedHttp.
  ///
  /// In en, this message translates to:
  /// **'{host} — the server replied {code}'**
  String ruleListFailedHttp(String host, int code);

  /// No description provided for @ruleListFailedTooLarge.
  ///
  /// In en, this message translates to:
  /// **'{host} — the file is larger than 30 MB'**
  String ruleListFailedTooLarge(String host);

  /// No description provided for @ruleListFailedEmpty.
  ///
  /// In en, this message translates to:
  /// **'{host} — no domains in the file'**
  String ruleListFailedEmpty(String host);

  /// No description provided for @ruleListMemoryWarning.
  ///
  /// In en, this message translates to:
  /// **'More than {limit} domains from links: the core will need much more memory, and the system may close it in the background.'**
  String ruleListMemoryWarning(String limit);

  /// No description provided for @settingsAndroidColorsSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Android colors · {mode}'**
  String settingsAndroidColorsSubtitle(Object mode);

  /// No description provided for @settingsSystemColorsSubtitle.
  ///
  /// In en, this message translates to:
  /// **'System colors · {mode}'**
  String settingsSystemColorsSubtitle(Object mode);

  /// No description provided for @themeModeDark.
  ///
  /// In en, this message translates to:
  /// **'Dark'**
  String get themeModeDark;

  /// No description provided for @themeModeLight.
  ///
  /// In en, this message translates to:
  /// **'Light'**
  String get themeModeLight;

  /// No description provided for @themeCustomizationTitle.
  ///
  /// In en, this message translates to:
  /// **'Appearance'**
  String get themeCustomizationTitle;

  /// No description provided for @themeUseDynamicColors.
  ///
  /// In en, this message translates to:
  /// **'Use Android dynamic colors'**
  String get themeUseDynamicColors;

  /// No description provided for @themePaletteHint.
  ///
  /// In en, this message translates to:
  /// **'Light or dark mode can be selected separately'**
  String get themePaletteHint;

  /// No description provided for @themeUseSystemColors.
  ///
  /// In en, this message translates to:
  /// **'Use system accent colors'**
  String get themeUseSystemColors;

  /// No description provided for @themeColorThemesTitle.
  ///
  /// In en, this message translates to:
  /// **'Color themes'**
  String get themeColorThemesTitle;

  /// No description provided for @serversColumnsTitle.
  ///
  /// In en, this message translates to:
  /// **'Multiple columns'**
  String get serversColumnsTitle;

  /// No description provided for @serversColumnsNoRoom.
  ///
  /// In en, this message translates to:
  /// **'Don\'t fit at this interface size'**
  String get serversColumnsNoRoom;

  /// No description provided for @serversColumnsOnlyFit.
  ///
  /// In en, this message translates to:
  /// **'Only {count} fit at this interface size'**
  String serversColumnsOnlyFit(int count);

  /// No description provided for @appearanceServerIconThemeColors.
  ///
  /// In en, this message translates to:
  /// **'Flagless server icons in theme colours'**
  String get appearanceServerIconThemeColors;

  /// No description provided for @settingsLanProxyTitle.
  ///
  /// In en, this message translates to:
  /// **'LAN Proxy'**
  String get settingsLanProxyTitle;

  /// No description provided for @settingsOff.
  ///
  /// In en, this message translates to:
  /// **'Off'**
  String get settingsOff;

  /// No description provided for @settingsLanSharingOnIp.
  ///
  /// In en, this message translates to:
  /// **'Sharing on {ip}'**
  String settingsLanSharingOnIp(Object ip);

  /// No description provided for @settingsLanFirewallHint.
  ///
  /// In en, this message translates to:
  /// **'If other devices cannot connect, open ports {ports} in the firewall:'**
  String settingsLanFirewallHint(Object ports);

  /// No description provided for @settingsDeviceIpListTitle.
  ///
  /// In en, this message translates to:
  /// **'Device IP addresses on the network:'**
  String get settingsDeviceIpListTitle;

  /// No description provided for @settingsIpCopied.
  ///
  /// In en, this message translates to:
  /// **'IP copied'**
  String get settingsIpCopied;

  /// No description provided for @settingsSetupAnotherDeviceTitle.
  ///
  /// In en, this message translates to:
  /// **'Setup on another device:'**
  String get settingsSetupAnotherDeviceTitle;

  /// No description provided for @settingsSocks5PortLabel.
  ///
  /// In en, this message translates to:
  /// **'SOCKS5 port'**
  String get settingsSocks5PortLabel;

  /// No description provided for @settingsHttpPortLabel.
  ///
  /// In en, this message translates to:
  /// **'HTTP port'**
  String get settingsHttpPortLabel;

  /// No description provided for @settingsLanUsernameLabel.
  ///
  /// In en, this message translates to:
  /// **'Username'**
  String get settingsLanUsernameLabel;

  /// No description provided for @settingsLanPasswordLabel.
  ///
  /// In en, this message translates to:
  /// **'Password'**
  String get settingsLanPasswordLabel;

  /// No description provided for @settingsLanAuthHint.
  ///
  /// In en, this message translates to:
  /// **'With both fields set, devices sign in to the proxy with them. Left empty, there is no password and anyone on your network can use it.'**
  String get settingsLanAuthHint;

  /// No description provided for @settingsLocalPortsTitle.
  ///
  /// In en, this message translates to:
  /// **'Local proxy ports'**
  String get settingsLocalPortsTitle;

  /// No description provided for @settingsLocalPortsHint.
  ///
  /// In en, this message translates to:
  /// **'SOCKS5 and HTTP, default 2080 / 2081, must differ. Applied on next connection.'**
  String get settingsLocalPortsHint;

  /// No description provided for @settingsPortInvalid.
  ///
  /// In en, this message translates to:
  /// **'Enter a port between 1 and 65535'**
  String get settingsPortInvalid;

  /// No description provided for @settingsPortsMustDiffer.
  ///
  /// In en, this message translates to:
  /// **'SOCKS and HTTP ports must differ'**
  String get settingsPortsMustDiffer;

  /// No description provided for @settingsTurnOffToChange.
  ///
  /// In en, this message translates to:
  /// **'Turn off to change setting'**
  String get settingsTurnOffToChange;

  /// No description provided for @settingsProxyCopied.
  ///
  /// In en, this message translates to:
  /// **'{label} {address} copied'**
  String settingsProxyCopied(Object label, Object address);

  /// No description provided for @settingsXrayCoreTitle.
  ///
  /// In en, this message translates to:
  /// **'Core settings'**
  String get settingsXrayCoreTitle;

  /// No description provided for @settingsXrayCoreSubtitle.
  ///
  /// In en, this message translates to:
  /// **'DNS, Mux, fragmentation, TUN and logs'**
  String get settingsXrayCoreSubtitle;

  /// No description provided for @settingsXrayDnsSection.
  ///
  /// In en, this message translates to:
  /// **'DNS'**
  String get settingsXrayDnsSection;

  /// No description provided for @settingsXrayDnsCustom.
  ///
  /// In en, this message translates to:
  /// **'Custom DNS servers'**
  String get settingsXrayDnsCustom;

  /// No description provided for @settingsXrayDnsCustomHint.
  ///
  /// In en, this message translates to:
  /// **'One address per line (DoH, DoT, or plain)'**
  String get settingsXrayDnsCustomHint;

  /// No description provided for @settingsXrayDnsCustomHintXray.
  ///
  /// In en, this message translates to:
  /// **'One address per line (DoH or plain), Xray has no DoT'**
  String get settingsXrayDnsCustomHintXray;

  /// No description provided for @settingsXrayDnsServers.
  ///
  /// In en, this message translates to:
  /// **'DNS servers'**
  String get settingsXrayDnsServers;

  /// No description provided for @settingsXrayDnsSplitDirect.
  ///
  /// In en, this message translates to:
  /// **'Split resolver for direct domains'**
  String get settingsXrayDnsSplitDirect;

  /// No description provided for @settingsXrayDnsSplitDirectHint.
  ///
  /// In en, this message translates to:
  /// **'Uses first server for domains from direct list'**
  String get settingsXrayDnsSplitDirectHint;

  /// No description provided for @settingsXrayDnsSplitDirectSystemHint.
  ///
  /// In en, this message translates to:
  /// **'Domains from the direct list are resolved by the system DNS'**
  String get settingsXrayDnsSplitDirectSystemHint;

  /// No description provided for @settingsXrayDnsHosts.
  ///
  /// In en, this message translates to:
  /// **'Own addresses for domains'**
  String get settingsXrayDnsHosts;

  /// No description provided for @settingsXrayDnsPolicy.
  ///
  /// In en, this message translates to:
  /// **'Resolver for specific domains'**
  String get settingsXrayDnsPolicy;

  /// No description provided for @settingsXrayDnsQueryStrategy.
  ///
  /// In en, this message translates to:
  /// **'Query strategy'**
  String get settingsXrayDnsQueryStrategy;

  /// No description provided for @settingsXrayDnsDisableCache.
  ///
  /// In en, this message translates to:
  /// **'Disable DNS cache'**
  String get settingsXrayDnsDisableCache;

  /// No description provided for @settingsXrayXmuxSection.
  ///
  /// In en, this message translates to:
  /// **'XMUX (XHTTP)'**
  String get settingsXrayXmuxSection;

  /// No description provided for @settingsXrayXmuxEnable.
  ///
  /// In en, this message translates to:
  /// **'Custom XMUX values'**
  String get settingsXrayXmuxEnable;

  /// No description provided for @settingsXrayXmuxEnableHint.
  ///
  /// In en, this message translates to:
  /// **'Otherwise Xray keeps up to 3 connections and replaces each after 600-900 requests or 30-50 minutes'**
  String get settingsXrayXmuxEnableHint;

  /// No description provided for @settingsXrayMuxSection.
  ///
  /// In en, this message translates to:
  /// **'Mux'**
  String get settingsXrayMuxSection;

  /// No description provided for @settingsXrayMuxEnable.
  ///
  /// In en, this message translates to:
  /// **'Enable Mux'**
  String get settingsXrayMuxEnable;

  /// No description provided for @settingsXrayMuxEnableHint.
  ///
  /// In en, this message translates to:
  /// **'Many connections inside one: fewer handshakes, but usually worse on downloads and speed tests.'**
  String get settingsXrayMuxEnableHint;

  /// No description provided for @settingsXrayMuxParamsTitle.
  ///
  /// In en, this message translates to:
  /// **'Streams per connection'**
  String get settingsXrayMuxParamsTitle;

  /// No description provided for @settingsXrayMuxParamsHint.
  ///
  /// In en, this message translates to:
  /// **'-1 turns off TCP multiplexing. TCP up to 128, UDP up to 1024 (0 for UDP shares the TCP pool).'**
  String get settingsXrayMuxParamsHint;

  /// No description provided for @settingsXrayMuxConcurrency.
  ///
  /// In en, this message translates to:
  /// **'TCP streams'**
  String get settingsXrayMuxConcurrency;

  /// No description provided for @settingsXrayMuxXudpConcurrency.
  ///
  /// In en, this message translates to:
  /// **'UDP streams (XUDP)'**
  String get settingsXrayMuxXudpConcurrency;

  /// No description provided for @settingsXrayMuxUdp443Title.
  ///
  /// In en, this message translates to:
  /// **'QUIC (UDP/443)'**
  String get settingsXrayMuxUdp443Title;

  /// No description provided for @settingsXrayMuxUdp443Reject.
  ///
  /// In en, this message translates to:
  /// **'Reject'**
  String get settingsXrayMuxUdp443Reject;

  /// No description provided for @settingsXrayMuxUdp443Allow.
  ///
  /// In en, this message translates to:
  /// **'Send through Mux'**
  String get settingsXrayMuxUdp443Allow;

  /// No description provided for @settingsXrayMuxUdp443Skip.
  ///
  /// In en, this message translates to:
  /// **'Bypass Mux'**
  String get settingsXrayMuxUdp443Skip;

  /// No description provided for @settingsXrayGeneralSection.
  ///
  /// In en, this message translates to:
  /// **'General'**
  String get settingsXrayGeneralSection;

  /// No description provided for @settingsXrayLogLevel.
  ///
  /// In en, this message translates to:
  /// **'Log level'**
  String get settingsXrayLogLevel;

  /// No description provided for @settingsXrayDomainStrategy.
  ///
  /// In en, this message translates to:
  /// **'Routing domain strategy'**
  String get settingsXrayDomainStrategy;

  /// No description provided for @settingsXrayConcurrentDial.
  ///
  /// In en, this message translates to:
  /// **'Dial every address at once'**
  String get settingsXrayConcurrentDial;

  /// No description provided for @settingsXrayConcurrentDialHint.
  ///
  /// In en, this message translates to:
  /// **'Helps when some of the server\'s addresses are blocked'**
  String get settingsXrayConcurrentDialHint;

  /// No description provided for @settingsXraySniffing.
  ///
  /// In en, this message translates to:
  /// **'Detect domains in traffic (sniffing)'**
  String get settingsXraySniffing;

  /// No description provided for @settingsXraySniffingRouteOnly.
  ///
  /// In en, this message translates to:
  /// **'Sniffed domain for routing only'**
  String get settingsXraySniffingRouteOnly;

  /// No description provided for @settingsXrayDnsDefaultNote.
  ///
  /// In en, this message translates to:
  /// **'Default: Cloudflare and Google DoH'**
  String get settingsXrayDnsDefaultNote;

  /// No description provided for @settingsXrayXmuxParamsTitle.
  ///
  /// In en, this message translates to:
  /// **'Tuning'**
  String get settingsXrayXmuxParamsTitle;

  /// No description provided for @settingsXrayXmuxParamsHint.
  ///
  /// In en, this message translates to:
  /// **'Blank uses the Xray default. A number or a range, e.g. 16-32.'**
  String get settingsXrayXmuxParamsHint;

  /// No description provided for @settingsXraySniffingHint.
  ///
  /// In en, this message translates to:
  /// **'Detect destination protocol and domain from inbound traffic'**
  String get settingsXraySniffingHint;

  /// No description provided for @settingsXraySniffingRouteOnlyHint.
  ///
  /// In en, this message translates to:
  /// **'The sniffed domain only picks the routing rule; the connection still goes to the address the app gave.'**
  String get settingsXraySniffingRouteOnlyHint;

  /// No description provided for @settingsXrayUdpPerAddress.
  ///
  /// In en, this message translates to:
  /// **'Route UDP by each destination address'**
  String get settingsXrayUdpPerAddress;

  /// No description provided for @settingsXrayUdpPerAddressHint.
  ///
  /// In en, this message translates to:
  /// **'The exit follows the rules for every destination address, not the first packet of a socket. P2P over STUN (calls, games, torrents) may not connect directly when the rules send the STUN server and the peer to different exits.'**
  String get settingsXrayUdpPerAddressHint;

  /// No description provided for @settingsXrayResetDefaults.
  ///
  /// In en, this message translates to:
  /// **'Reset to defaults'**
  String get settingsXrayResetDefaults;

  /// No description provided for @settingsXrayResetDone.
  ///
  /// In en, this message translates to:
  /// **'Xray core settings restored'**
  String get settingsXrayResetDone;

  /// No description provided for @settingsXrayXmuxMaxConcurrency.
  ///
  /// In en, this message translates to:
  /// **'Max concurrency'**
  String get settingsXrayXmuxMaxConcurrency;

  /// No description provided for @settingsXrayXmuxMaxConnections.
  ///
  /// In en, this message translates to:
  /// **'Max connections'**
  String get settingsXrayXmuxMaxConnections;

  /// No description provided for @settingsXrayXmuxOneOfTwo.
  ///
  /// In en, this message translates to:
  /// **'Only one of the two'**
  String get settingsXrayXmuxOneOfTwo;

  /// No description provided for @settingsXrayXmuxConnectionsIgnored.
  ///
  /// In en, this message translates to:
  /// **'Ignored while max concurrency is set'**
  String get settingsXrayXmuxConnectionsIgnored;

  /// No description provided for @settingsXrayXmuxCMaxReuseTimes.
  ///
  /// In en, this message translates to:
  /// **'Connection reuse limit'**
  String get settingsXrayXmuxCMaxReuseTimes;

  /// No description provided for @settingsXrayXmuxHMaxRequestTimes.
  ///
  /// In en, this message translates to:
  /// **'Max requests per stream'**
  String get settingsXrayXmuxHMaxRequestTimes;

  /// No description provided for @settingsXrayXmuxHMaxReusableSecs.
  ///
  /// In en, this message translates to:
  /// **'Stream reuse time (sec)'**
  String get settingsXrayXmuxHMaxReusableSecs;

  /// No description provided for @settingsXrayXmuxHKeepAlivePeriod.
  ///
  /// In en, this message translates to:
  /// **'Keep-alive period (sec)'**
  String get settingsXrayXmuxHKeepAlivePeriod;

  /// No description provided for @settingsXrayFragmentSection.
  ///
  /// In en, this message translates to:
  /// **'Fragmentation'**
  String get settingsXrayFragmentSection;

  /// No description provided for @settingsXrayFragmentEnable.
  ///
  /// In en, this message translates to:
  /// **'Split the TLS ClientHello'**
  String get settingsXrayFragmentEnable;

  /// No description provided for @settingsXrayFragmentEnableHint.
  ///
  /// In en, this message translates to:
  /// **'The first packet goes out in pieces, so DPI cannot read the SNI.'**
  String get settingsXrayFragmentEnableHint;

  /// No description provided for @settingsXrayNoiseSection.
  ///
  /// In en, this message translates to:
  /// **'UDP noise'**
  String get settingsXrayNoiseSection;

  /// No description provided for @settingsXrayNoiseEnable.
  ///
  /// In en, this message translates to:
  /// **'Send noise before UDP'**
  String get settingsXrayNoiseEnable;

  /// No description provided for @settingsXrayNoiseEnableHint.
  ///
  /// In en, this message translates to:
  /// **'A junk packet goes to the server before the first real one. For hysteria and mkcp, where there is no ClientHello to cut.'**
  String get settingsXrayNoiseEnableHint;

  /// No description provided for @settingsXrayNoiseKindTitle.
  ///
  /// In en, this message translates to:
  /// **'What to send'**
  String get settingsXrayNoiseKindTitle;

  /// No description provided for @settingsXrayNoiseKindRand.
  ///
  /// In en, this message translates to:
  /// **'Random junk'**
  String get settingsXrayNoiseKindRand;

  /// No description provided for @settingsXrayNoiseKindStr.
  ///
  /// In en, this message translates to:
  /// **'Own packet: text'**
  String get settingsXrayNoiseKindStr;

  /// No description provided for @settingsXrayNoiseKindHex.
  ///
  /// In en, this message translates to:
  /// **'Own packet: hex'**
  String get settingsXrayNoiseKindHex;

  /// No description provided for @settingsXrayNoiseKindBase64.
  ///
  /// In en, this message translates to:
  /// **'Own packet: base64'**
  String get settingsXrayNoiseKindBase64;

  /// No description provided for @settingsXrayNoisePacket.
  ///
  /// In en, this message translates to:
  /// **'Packet'**
  String get settingsXrayNoisePacket;

  /// No description provided for @settingsXrayNoiseRandLength.
  ///
  /// In en, this message translates to:
  /// **'Length, bytes'**
  String get settingsXrayNoiseRandLength;

  /// No description provided for @settingsXrayNoiseRandBytes.
  ///
  /// In en, this message translates to:
  /// **'Byte values (0-255)'**
  String get settingsXrayNoiseRandBytes;

  /// No description provided for @settingsXrayNoiseDelay.
  ///
  /// In en, this message translates to:
  /// **'Delay, ms'**
  String get settingsXrayNoiseDelay;

  /// No description provided for @settingsXrayNoiseReset.
  ///
  /// In en, this message translates to:
  /// **'Repeat, sec'**
  String get settingsXrayNoiseReset;

  /// No description provided for @settingsXrayNoiseParamsHint.
  ///
  /// In en, this message translates to:
  /// **'A number or a range, e.g. 50-100. Blank leaves it to the core.'**
  String get settingsXrayNoiseParamsHint;

  /// No description provided for @settingsXrayFragmentPacketsTitle.
  ///
  /// In en, this message translates to:
  /// **'What to split'**
  String get settingsXrayFragmentPacketsTitle;

  /// No description provided for @settingsXrayFragmentPacketsTlsHello.
  ///
  /// In en, this message translates to:
  /// **'TLS ClientHello only'**
  String get settingsXrayFragmentPacketsTlsHello;

  /// No description provided for @settingsXrayFragmentPacketsFirst.
  ///
  /// In en, this message translates to:
  /// **'First packets of the stream'**
  String get settingsXrayFragmentPacketsFirst;

  /// No description provided for @settingsXrayFragmentParamsTitle.
  ///
  /// In en, this message translates to:
  /// **'Piece size and delay'**
  String get settingsXrayFragmentParamsTitle;

  /// No description provided for @settingsXrayFragmentParamsHint.
  ///
  /// In en, this message translates to:
  /// **'A number or a range, e.g. 100-200.'**
  String get settingsXrayFragmentParamsHint;

  /// No description provided for @settingsXrayFragmentLength.
  ///
  /// In en, this message translates to:
  /// **'Size, bytes'**
  String get settingsXrayFragmentLength;

  /// No description provided for @settingsXrayFragmentInterval.
  ///
  /// In en, this message translates to:
  /// **'Delay, ms'**
  String get settingsXrayFragmentInterval;

  /// No description provided for @settingsTunSection.
  ///
  /// In en, this message translates to:
  /// **'TUN mode'**
  String get settingsTunSection;

  /// No description provided for @settingsTunSectionNote.
  ///
  /// In en, this message translates to:
  /// **'Applied on next connection.'**
  String get settingsTunSectionNote;

  /// No description provided for @settingsTunStackTitle.
  ///
  /// In en, this message translates to:
  /// **'Network stack'**
  String get settingsTunStackTitle;

  /// No description provided for @settingsTunStackSystemHint.
  ///
  /// In en, this message translates to:
  /// **'OS stack: the fastest, needs a firewall rule on Windows. On Linux with ufw or firewalld on, gVisor runs instead.'**
  String get settingsTunStackSystemHint;

  /// No description provided for @settingsTunStackGvisorHint.
  ///
  /// In en, this message translates to:
  /// **'Userspace stack: no listener, no firewall rules, slightly slower. Needs a core built with gVisor.'**
  String get settingsTunStackGvisorHint;

  /// No description provided for @settingsTunStackMixedHint.
  ///
  /// In en, this message translates to:
  /// **'system for TCP, gVisor for UDP. Like system, needs a firewall rule on Windows, and on Linux with ufw or firewalld on gVisor runs instead. Needs a core built with gVisor.'**
  String get settingsTunStackMixedHint;

  /// No description provided for @settingsTunStackMipsHint.
  ///
  /// In en, this message translates to:
  /// **'Mihomo\'s own userspace stack instead of gVisor: lighter, with selectable TCP congestion control. Only on the mihomo core.'**
  String get settingsTunStackMipsHint;

  /// No description provided for @settingsTunMtu.
  ///
  /// In en, this message translates to:
  /// **'MTU'**
  String get settingsTunMtu;

  /// No description provided for @settingsTunMtuHint.
  ///
  /// In en, this message translates to:
  /// **'576–65535, default 9000'**
  String get settingsTunMtuHint;

  /// No description provided for @settingsTunUdpTimeout.
  ///
  /// In en, this message translates to:
  /// **'UDP timeout (sec)'**
  String get settingsTunUdpTimeout;

  /// No description provided for @settingsTunUdpTimeoutHint.
  ///
  /// In en, this message translates to:
  /// **'NAT lifetime of idle UDP sessions, default 300'**
  String get settingsTunUdpTimeoutHint;

  /// No description provided for @settingsTunStrictRouteTitle.
  ///
  /// In en, this message translates to:
  /// **'Strict route'**
  String get settingsTunStrictRouteTitle;

  /// No description provided for @settingsTunStrictRouteHint.
  ///
  /// In en, this message translates to:
  /// **'Prevents DNS and traffic from leaking around the tunnel. On Windows it blocks the DNS of another active VPN (e.g. Tailscale MagicDNS).'**
  String get settingsTunStrictRouteHint;

  /// No description provided for @settingsTunAutoRoute.
  ///
  /// In en, this message translates to:
  /// **'Auto route'**
  String get settingsTunAutoRoute;

  /// No description provided for @settingsTunAutoRouteHint.
  ///
  /// In en, this message translates to:
  /// **'Adds system routes into the tunnel. Without it nothing reaches TUN.'**
  String get settingsTunAutoRouteHint;

  /// No description provided for @settingsTunIpv6Title.
  ///
  /// In en, this message translates to:
  /// **'IPv6'**
  String get settingsTunIpv6Title;

  /// No description provided for @settingsTunIpv6Close.
  ///
  /// In en, this message translates to:
  /// **'Block'**
  String get settingsTunIpv6Close;

  /// No description provided for @settingsTunIpv6Vpn.
  ///
  /// In en, this message translates to:
  /// **'Through the VPN'**
  String get settingsTunIpv6Vpn;

  /// No description provided for @settingsTunIpv6VpnHint.
  ///
  /// In en, this message translates to:
  /// **'Works with servers that have IPv6'**
  String get settingsTunIpv6VpnHint;

  /// No description provided for @settingsTunIpv6Bypass.
  ///
  /// In en, this message translates to:
  /// **'Around the VPN'**
  String get settingsTunIpv6Bypass;

  /// No description provided for @settingsTunIpv6BypassHint.
  ///
  /// In en, this message translates to:
  /// **'Sites see your real IPv6 address'**
  String get settingsTunIpv6BypassHint;

  /// No description provided for @settingsVpnModeSection.
  ///
  /// In en, this message translates to:
  /// **'VPN mode'**
  String get settingsVpnModeSection;

  /// No description provided for @settingsFakeIp.
  ///
  /// In en, this message translates to:
  /// **'Fake IP'**
  String get settingsFakeIp;

  /// No description provided for @settingsFakeIpHint.
  ///
  /// In en, this message translates to:
  /// **'Instant resolution via fake addresses. Not used in Proxy mode.'**
  String get settingsFakeIpHint;

  /// No description provided for @settingsPingTitle.
  ///
  /// In en, this message translates to:
  /// **'Server ping'**
  String get settingsPingTitle;

  /// No description provided for @settingsPingMethodTitle.
  ///
  /// In en, this message translates to:
  /// **'Ping method'**
  String get settingsPingMethodTitle;

  /// No description provided for @settingsPingMethodTcp.
  ///
  /// In en, this message translates to:
  /// **'TCP ping'**
  String get settingsPingMethodTcp;

  /// No description provided for @settingsPingMethodTcpHint.
  ///
  /// In en, this message translates to:
  /// **'Fast reachability check'**
  String get settingsPingMethodTcpHint;

  /// No description provided for @settingsPingMethodIcmp.
  ///
  /// In en, this message translates to:
  /// **'ICMP ping'**
  String get settingsPingMethodIcmp;

  /// No description provided for @settingsPingMethodIcmpHint.
  ///
  /// In en, this message translates to:
  /// **'Echo to server IP (some servers block it)'**
  String get settingsPingMethodIcmpHint;

  /// No description provided for @settingsPingMethodUrl.
  ///
  /// In en, this message translates to:
  /// **'HTTP via proxy'**
  String get settingsPingMethodUrl;

  /// No description provided for @settingsPingMethodUrlHint.
  ///
  /// In en, this message translates to:
  /// **'Measures GET latency through the server'**
  String get settingsPingMethodUrlHint;

  /// No description provided for @settingsPingKeepAliveTitle.
  ///
  /// In en, this message translates to:
  /// **'How it\'s measured'**
  String get settingsPingKeepAliveTitle;

  /// No description provided for @settingsPingKeepAlive.
  ///
  /// In en, this message translates to:
  /// **'Measure on a warm connection'**
  String get settingsPingKeepAlive;

  /// No description provided for @settingsPingKeepAliveHint.
  ///
  /// In en, this message translates to:
  /// **'The request goes out twice and the second one counts, so the handshake stays out of the number. Off: a single request with the warm-up, like opening a site for the first time.'**
  String get settingsPingKeepAliveHint;

  /// No description provided for @settingsPingAutoTitle.
  ///
  /// In en, this message translates to:
  /// **'When to ping'**
  String get settingsPingAutoTitle;

  /// No description provided for @settingsPingAuto.
  ///
  /// In en, this message translates to:
  /// **'Ping automatically'**
  String get settingsPingAuto;

  /// No description provided for @settingsPingAutoHint.
  ///
  /// In en, this message translates to:
  /// **'When the app opens and right after a subscription updates'**
  String get settingsPingAutoHint;

  /// No description provided for @settingsPingMethodSpeed.
  ///
  /// In en, this message translates to:
  /// **'Speed test'**
  String get settingsPingMethodSpeed;

  /// No description provided for @settingsPingMethodSpeedHint.
  ///
  /// In en, this message translates to:
  /// **'Downloads a fixed payload through the server and shows throughput in Mbps (works without VPN)'**
  String get settingsPingMethodSpeedHint;

  /// No description provided for @settingsPingTargetTitle.
  ///
  /// In en, this message translates to:
  /// **'HTTP test URL'**
  String get settingsPingTargetTitle;

  /// No description provided for @settingsPingTargetGstatic.
  ///
  /// In en, this message translates to:
  /// **'Google (generate_204)'**
  String get settingsPingTargetGstatic;

  /// No description provided for @settingsPingTargetCloudflare.
  ///
  /// In en, this message translates to:
  /// **'Cloudflare (trace)'**
  String get settingsPingTargetCloudflare;

  /// No description provided for @settingsPingTargetMicrosoft.
  ///
  /// In en, this message translates to:
  /// **'Microsoft (connect test)'**
  String get settingsPingTargetMicrosoft;

  /// No description provided for @settingsPingTargetCustom.
  ///
  /// In en, this message translates to:
  /// **'Custom URL'**
  String get settingsPingTargetCustom;

  /// No description provided for @settingsPingCustomUrl.
  ///
  /// In en, this message translates to:
  /// **'URL'**
  String get settingsPingCustomUrl;

  /// No description provided for @settingsPingCustomUrlHint.
  ///
  /// In en, this message translates to:
  /// **'https:// or http:// address for GET request'**
  String get settingsPingCustomUrlHint;

  /// No description provided for @settingsPingCustomUrlInvalid.
  ///
  /// In en, this message translates to:
  /// **'Invalid or unsafe URL (no localhost or private networks)'**
  String get settingsPingCustomUrlInvalid;

  /// No description provided for @settingsPingParamsTitle.
  ///
  /// In en, this message translates to:
  /// **'Check parameters'**
  String get settingsPingParamsTitle;

  /// No description provided for @settingsPingTimeout.
  ///
  /// In en, this message translates to:
  /// **'Check timeout'**
  String get settingsPingTimeout;

  /// No description provided for @settingsPingTimeoutValue.
  ///
  /// In en, this message translates to:
  /// **'{seconds} s'**
  String settingsPingTimeoutValue(int seconds);

  /// No description provided for @settingsPingConcurrency.
  ///
  /// In en, this message translates to:
  /// **'Concurrent checks'**
  String get settingsPingConcurrency;

  /// No description provided for @settingsPingBalancerDepth.
  ///
  /// In en, this message translates to:
  /// **'Balancer check depth'**
  String get settingsPingBalancerDepth;

  /// No description provided for @settingsPingBalancerDepthAll.
  ///
  /// In en, this message translates to:
  /// **'All'**
  String get settingsPingBalancerDepthAll;

  /// No description provided for @balancerRoutesTitle.
  ///
  /// In en, this message translates to:
  /// **'Routes and balancers'**
  String get balancerRoutesTitle;

  /// No description provided for @balancerRoutesOther.
  ///
  /// In en, this message translates to:
  /// **'Other'**
  String get balancerRoutesOther;

  /// No description provided for @balancerRoutesCheck.
  ///
  /// In en, this message translates to:
  /// **'Check'**
  String get balancerRoutesCheck;

  /// No description provided for @balancerRoutesStop.
  ///
  /// In en, this message translates to:
  /// **'Stop'**
  String get balancerRoutesStop;

  /// No description provided for @balancerRoutesSelect.
  ///
  /// In en, this message translates to:
  /// **'Select'**
  String get balancerRoutesSelect;

  /// No description provided for @balancerRoutesReset.
  ///
  /// In en, this message translates to:
  /// **'Reset'**
  String get balancerRoutesReset;

  /// No description provided for @balancerRoutesDirectWarning.
  ///
  /// In en, this message translates to:
  /// **'If all routes are unavailable, traffic will go direct without VPN.'**
  String get balancerRoutesDirectWarning;

  /// No description provided for @balancerRoutesVia.
  ///
  /// In en, this message translates to:
  /// **'Via {proxy}'**
  String balancerRoutesVia(String proxy);

  /// No description provided for @balancerRoutesFragment.
  ///
  /// In en, this message translates to:
  /// **'fragment'**
  String get balancerRoutesFragment;

  /// No description provided for @balancerRoutesTimeout.
  ///
  /// In en, this message translates to:
  /// **'Timeout ({seconds} s)'**
  String balancerRoutesTimeout(int seconds);

  /// No description provided for @subscriptionNameLabel.
  ///
  /// In en, this message translates to:
  /// **'Name'**
  String get subscriptionNameLabel;

  /// No description provided for @subscriptionNameHint.
  ///
  /// In en, this message translates to:
  /// **'My Subscription'**
  String get subscriptionNameHint;

  /// No description provided for @subscriptionUrlLabel.
  ///
  /// In en, this message translates to:
  /// **'URL'**
  String get subscriptionUrlLabel;

  /// No description provided for @subscriptionUrlHint.
  ///
  /// In en, this message translates to:
  /// **'https://example.com/sub?token=...'**
  String get subscriptionUrlHint;

  /// No description provided for @subscriptionsAddSubscription.
  ///
  /// In en, this message translates to:
  /// **'Add Subscription'**
  String get subscriptionsAddSubscription;

  /// No description provided for @subscriptionsAddAndFetch.
  ///
  /// In en, this message translates to:
  /// **'Add & Fetch'**
  String get subscriptionsAddAndFetch;

  /// No description provided for @subscriptionsEditSubscription.
  ///
  /// In en, this message translates to:
  /// **'Edit subscription'**
  String get subscriptionsEditSubscription;

  /// No description provided for @subscriptionsCopyUrl.
  ///
  /// In en, this message translates to:
  /// **'Copy URL'**
  String get subscriptionsCopyUrl;

  /// No description provided for @subscriptionsUrlCopied.
  ///
  /// In en, this message translates to:
  /// **'URL copied'**
  String get subscriptionsUrlCopied;

  /// No description provided for @subscriptionsShareButton.
  ///
  /// In en, this message translates to:
  /// **'Share (QR + link)'**
  String get subscriptionsShareButton;

  /// No description provided for @subscriptionsShareAction.
  ///
  /// In en, this message translates to:
  /// **'Share'**
  String get subscriptionsShareAction;

  /// No description provided for @subscriptionsShareFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not share: {error}'**
  String subscriptionsShareFailed(Object error);

  /// No description provided for @subscriptionsQrSaved.
  ///
  /// In en, this message translates to:
  /// **'QR code saved: {path}'**
  String subscriptionsQrSaved(Object path);

  /// No description provided for @subscriptionsQrSaveFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not save the QR code: {error}'**
  String subscriptionsQrSaveFailed(Object error);

  /// No description provided for @subscriptionsQrSaveTitle.
  ///
  /// In en, this message translates to:
  /// **'Save QR code'**
  String get subscriptionsQrSaveTitle;

  /// No description provided for @subscriptionIdentityTitle.
  ///
  /// In en, this message translates to:
  /// **'Device identity'**
  String get subscriptionIdentityTitle;

  /// No description provided for @subscriptionIdentityHint.
  ///
  /// In en, this message translates to:
  /// **'What this panel sees: HWID, User-Agent and device headers. Applies to this subscription only.'**
  String get subscriptionIdentityHint;

  /// No description provided for @subscriptionIdentityEnable.
  ///
  /// In en, this message translates to:
  /// **'Use a custom identity'**
  String get subscriptionIdentityEnable;

  /// No description provided for @subscriptionIdentityAppDefault.
  ///
  /// In en, this message translates to:
  /// **'App default'**
  String get subscriptionIdentityAppDefault;

  /// No description provided for @subscriptionIdentityAppDefaultHint.
  ///
  /// In en, this message translates to:
  /// **'Send this device\'s real value'**
  String get subscriptionIdentityAppDefaultHint;

  /// No description provided for @subscriptionIdentityHwid.
  ///
  /// In en, this message translates to:
  /// **'HWID'**
  String get subscriptionIdentityHwid;

  /// No description provided for @subscriptionIdentityHwidOff.
  ///
  /// In en, this message translates to:
  /// **'Sharing the device HWID is turned off in Advanced settings, so no HWID is sent, custom or not.'**
  String get subscriptionIdentityHwidOff;

  /// No description provided for @subscriptionIdentityUserAgent.
  ///
  /// In en, this message translates to:
  /// **'User-Agent'**
  String get subscriptionIdentityUserAgent;

  /// No description provided for @subscriptionIdentityDeviceOs.
  ///
  /// In en, this message translates to:
  /// **'Device OS'**
  String get subscriptionIdentityDeviceOs;

  /// No description provided for @subscriptionIdentityDeviceModel.
  ///
  /// In en, this message translates to:
  /// **'Device model'**
  String get subscriptionIdentityDeviceModel;

  /// No description provided for @subscriptionIdentityOsVersion.
  ///
  /// In en, this message translates to:
  /// **'OS version'**
  String get subscriptionIdentityOsVersion;

  /// No description provided for @subscriptionIdentitySectionUsed.
  ///
  /// In en, this message translates to:
  /// **'Already in use'**
  String get subscriptionIdentitySectionUsed;

  /// No description provided for @subscriptionIdentitySectionUaAndroid.
  ///
  /// In en, this message translates to:
  /// **'Android clients'**
  String get subscriptionIdentitySectionUaAndroid;

  /// No description provided for @subscriptionIdentitySectionUaApple.
  ///
  /// In en, this message translates to:
  /// **'iPhone & iPad clients'**
  String get subscriptionIdentitySectionUaApple;

  /// No description provided for @subscriptionIdentitySectionUaDesktop.
  ///
  /// In en, this message translates to:
  /// **'Desktop clients'**
  String get subscriptionIdentitySectionUaDesktop;

  /// No description provided for @subscriptionIdentitySectionUaCores.
  ///
  /// In en, this message translates to:
  /// **'Cores & plain http'**
  String get subscriptionIdentitySectionUaCores;

  /// No description provided for @subscriptionIdentitySectionOs.
  ///
  /// In en, this message translates to:
  /// **'OS'**
  String get subscriptionIdentitySectionOs;

  /// No description provided for @subscriptionIdentitySectionApple.
  ///
  /// In en, this message translates to:
  /// **'iPhone & iPad'**
  String get subscriptionIdentitySectionApple;

  /// No description provided for @subscriptionIdentitySectionDesktop.
  ///
  /// In en, this message translates to:
  /// **'Desktop'**
  String get subscriptionIdentitySectionDesktop;

  /// No description provided for @subscriptionIdentitySectionAndroidRelease.
  ///
  /// In en, this message translates to:
  /// **'Android releases'**
  String get subscriptionIdentitySectionAndroidRelease;

  /// No description provided for @subscriptionIdentitySectionAndroidBuild.
  ///
  /// In en, this message translates to:
  /// **'Android builds'**
  String get subscriptionIdentitySectionAndroidBuild;

  /// No description provided for @subscriptionIdentitySectionIosRelease.
  ///
  /// In en, this message translates to:
  /// **'iOS releases'**
  String get subscriptionIdentitySectionIosRelease;

  /// No description provided for @subscriptionIdentitySectionIosBuild.
  ///
  /// In en, this message translates to:
  /// **'iOS builds'**
  String get subscriptionIdentitySectionIosBuild;

  /// No description provided for @subscriptionIdentitySearchOrEnter.
  ///
  /// In en, this message translates to:
  /// **'Search or type your own'**
  String get subscriptionIdentitySearchOrEnter;

  /// No description provided for @subscriptionIdentityUseTyped.
  ///
  /// In en, this message translates to:
  /// **'Use this value'**
  String get subscriptionIdentityUseTyped;

  /// No description provided for @subscriptionIdentityReset.
  ///
  /// In en, this message translates to:
  /// **'Reset'**
  String get subscriptionIdentityReset;

  /// No description provided for @subscriptionIdentityApply.
  ///
  /// In en, this message translates to:
  /// **'Apply'**
  String get subscriptionIdentityApply;

  /// No description provided for @subscriptionProtocolsTitle.
  ///
  /// In en, this message translates to:
  /// **'Protocols'**
  String get subscriptionProtocolsTitle;

  /// No description provided for @subscriptionProtocolsHint.
  ///
  /// In en, this message translates to:
  /// **'Turned-off ones won\'t get into the list when the subscription updates'**
  String get subscriptionProtocolsHint;

  /// No description provided for @subscriptionProtocolsAll.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{All, 1 server} other{All, {count} servers}}'**
  String subscriptionProtocolsAll(int count);

  /// No description provided for @subscriptionProtocolsKept.
  ///
  /// In en, this message translates to:
  /// **'{total, plural, =1{{kept} of 1 server} other{{kept} of {total} servers}}'**
  String subscriptionProtocolsKept(int kept, int total);

  /// No description provided for @subscriptionProtocolsServerCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 server} other{{count} servers}}'**
  String subscriptionProtocolsServerCount(int count);

  /// No description provided for @subscriptionProtocolsTakeAll.
  ///
  /// In en, this message translates to:
  /// **'Take all'**
  String get subscriptionProtocolsTakeAll;

  /// No description provided for @subscriptionsDeleteSubscription.
  ///
  /// In en, this message translates to:
  /// **'Delete subscription'**
  String get subscriptionsDeleteSubscription;

  /// No description provided for @subscriptionsDeleteConfirm.
  ///
  /// In en, this message translates to:
  /// **'Are you sure you want to delete \"{name}\"?\n\nThis will also remove all associated servers.'**
  String subscriptionsDeleteConfirm(Object name);

  /// No description provided for @subscriptionsRetry.
  ///
  /// In en, this message translates to:
  /// **'Retry'**
  String get subscriptionsRetry;

  /// No description provided for @subscriptionsCancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get subscriptionsCancel;

  /// No description provided for @subscriptionsDelete.
  ///
  /// In en, this message translates to:
  /// **'Delete'**
  String get subscriptionsDelete;

  /// No description provided for @subscriptionsSave.
  ///
  /// In en, this message translates to:
  /// **'Save'**
  String get subscriptionsSave;

  /// No description provided for @subscriptionsOff.
  ///
  /// In en, this message translates to:
  /// **'OFF'**
  String get subscriptionsOff;

  /// No description provided for @subscriptionsExpired.
  ///
  /// In en, this message translates to:
  /// **'Expired'**
  String get subscriptionsExpired;

  /// No description provided for @subscriptionsEveryHour.
  ///
  /// In en, this message translates to:
  /// **'Every hour'**
  String get subscriptionsEveryHour;

  /// No description provided for @subscriptionsEveryHours.
  ///
  /// In en, this message translates to:
  /// **'Every {hours} hours'**
  String subscriptionsEveryHours(int hours);

  /// No description provided for @subscriptionsEveryDay.
  ///
  /// In en, this message translates to:
  /// **'Every day'**
  String get subscriptionsEveryDay;

  /// No description provided for @subscriptionsEveryDays.
  ///
  /// In en, this message translates to:
  /// **'Every {days} days'**
  String subscriptionsEveryDays(int days);

  /// No description provided for @subscriptionsAutoUpdateInterval.
  ///
  /// In en, this message translates to:
  /// **'Auto-update interval'**
  String get subscriptionsAutoUpdateInterval;

  /// No description provided for @subscriptionsCurrentInterval.
  ///
  /// In en, this message translates to:
  /// **'every {hours}h'**
  String subscriptionsCurrentInterval(int hours);

  /// Compact interval label for the chip on the subscription card
  ///
  /// In en, this message translates to:
  /// **'{hours}h'**
  String subscriptionsIntervalShort(int hours);

  /// No description provided for @subscriptionsJustNow.
  ///
  /// In en, this message translates to:
  /// **'just now'**
  String get subscriptionsJustNow;

  /// No description provided for @subscriptionsMinutesAgo.
  ///
  /// In en, this message translates to:
  /// **'{minutes}m ago'**
  String subscriptionsMinutesAgo(int minutes);

  /// No description provided for @subscriptionsHoursAgo.
  ///
  /// In en, this message translates to:
  /// **'{hours}h ago'**
  String subscriptionsHoursAgo(int hours);

  /// No description provided for @subscriptionsDaysAgo.
  ///
  /// In en, this message translates to:
  /// **'{days}d ago'**
  String subscriptionsDaysAgo(int days);

  /// No description provided for @subscriptionsInDays.
  ///
  /// In en, this message translates to:
  /// **'in {days}d'**
  String subscriptionsInDays(int days);

  /// No description provided for @subscriptionsInHours.
  ///
  /// In en, this message translates to:
  /// **'in {hours}h'**
  String subscriptionsInHours(int hours);

  /// No description provided for @subscriptionsSoon.
  ///
  /// In en, this message translates to:
  /// **'soon'**
  String get subscriptionsSoon;

  /// No description provided for @serversAddServer.
  ///
  /// In en, this message translates to:
  /// **'Add server'**
  String get serversAddServer;

  /// No description provided for @serversPasteLinks.
  ///
  /// In en, this message translates to:
  /// **'Paste link(s)'**
  String get serversPasteLinks;

  /// No description provided for @serversPasteLinksHint.
  ///
  /// In en, this message translates to:
  /// **'Server links or a whole config'**
  String get serversPasteLinksHint;

  /// No description provided for @serversImportFile.
  ///
  /// In en, this message translates to:
  /// **'Import file'**
  String get serversImportFile;

  /// No description provided for @serversImportFileHint.
  ///
  /// In en, this message translates to:
  /// **'A file with server links or a config'**
  String get serversImportFileHint;

  /// No description provided for @serversAddServerTitle.
  ///
  /// In en, this message translates to:
  /// **'Add Server'**
  String get serversAddServerTitle;

  /// No description provided for @serversPasteVlessHint.
  ///
  /// In en, this message translates to:
  /// **'One link per line, or a whole config: Xray, Clash, sing-box, AmneziaWG'**
  String get serversPasteVlessHint;

  /// No description provided for @serversPasteHint.
  ///
  /// In en, this message translates to:
  /// **'vless://… or hy2://host:port?auth=…'**
  String get serversPasteHint;

  /// No description provided for @serversAdd.
  ///
  /// In en, this message translates to:
  /// **'Add'**
  String get serversAdd;

  /// No description provided for @serversManualServers.
  ///
  /// In en, this message translates to:
  /// **'Manual servers'**
  String get serversManualServers;

  /// No description provided for @serversRefreshSubscription.
  ///
  /// In en, this message translates to:
  /// **'Refresh subscription'**
  String get serversRefreshSubscription;

  /// No description provided for @serversPingAll.
  ///
  /// In en, this message translates to:
  /// **'Ping all'**
  String get serversPingAll;

  /// No description provided for @settingsAdvanced.
  ///
  /// In en, this message translates to:
  /// **'Advanced'**
  String get settingsAdvanced;

  /// No description provided for @settingsAdvancedSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Core settings, ping, routing, diagnostics and HWID'**
  String get settingsAdvancedSubtitle;

  /// No description provided for @serverEditorJsonValid.
  ///
  /// In en, this message translates to:
  /// **'Valid Xray config'**
  String get serverEditorJsonValid;

  /// No description provided for @serverEditorClashValid.
  ///
  /// In en, this message translates to:
  /// **'Valid Clash config'**
  String get serverEditorClashValid;

  /// No description provided for @serverEditorModeFields.
  ///
  /// In en, this message translates to:
  /// **'Fields'**
  String get serverEditorModeFields;

  /// No description provided for @serverEditorModeText.
  ///
  /// In en, this message translates to:
  /// **'Text'**
  String get serverEditorModeText;

  /// No description provided for @serverEditorXhttpDetails.
  ///
  /// In en, this message translates to:
  /// **'XHTTP details'**
  String get serverEditorXhttpDetails;

  /// No description provided for @serverEditorXhttpPadding.
  ///
  /// In en, this message translates to:
  /// **'Padding'**
  String get serverEditorXhttpPadding;

  /// No description provided for @serverEditorXhttpUplink.
  ///
  /// In en, this message translates to:
  /// **'Upload'**
  String get serverEditorXhttpUplink;

  /// No description provided for @serverEditorXhttpSession.
  ///
  /// In en, this message translates to:
  /// **'Session'**
  String get serverEditorXhttpSession;

  /// No description provided for @serverEditorXhttpXmux.
  ///
  /// In en, this message translates to:
  /// **'Multiplexing XMUX'**
  String get serverEditorXhttpXmux;

  /// No description provided for @serverEditorXhttpRest.
  ///
  /// In en, this message translates to:
  /// **'Other parameters'**
  String get serverEditorXhttpRest;

  /// No description provided for @serverEditorXhttpRestInvalid.
  ///
  /// In en, this message translates to:
  /// **'Not a JSON object, changes here are not saved'**
  String get serverEditorXhttpRestInvalid;

  /// No description provided for @serverEditorXhttpShowAll.
  ///
  /// In en, this message translates to:
  /// **'All parameters'**
  String get serverEditorXhttpShowAll;

  /// No description provided for @serverEditorXhttpHideEmpty.
  ///
  /// In en, this message translates to:
  /// **'Hide empty'**
  String get serverEditorXhttpHideEmpty;

  /// No description provided for @serverEditorClashRest.
  ///
  /// In en, this message translates to:
  /// **'Other Clash keys, as they are'**
  String get serverEditorClashRest;

  /// No description provided for @serverEditorJsonFormat.
  ///
  /// In en, this message translates to:
  /// **'Format'**
  String get serverEditorJsonFormat;

  /// No description provided for @subscriptionsCardMenu.
  ///
  /// In en, this message translates to:
  /// **'More'**
  String get subscriptionsCardMenu;

  /// No description provided for @subscriptionsAutoUpdateOff.
  ///
  /// In en, this message translates to:
  /// **'Do not update automatically'**
  String get subscriptionsAutoUpdateOff;

  /// No description provided for @subscriptionsProviderPage.
  ///
  /// In en, this message translates to:
  /// **'Subscription page'**
  String get subscriptionsProviderPage;

  /// No description provided for @subscriptionsSupport.
  ///
  /// In en, this message translates to:
  /// **'Support'**
  String get subscriptionsSupport;

  /// No description provided for @subscriptionsLinkOpenFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not open the link'**
  String get subscriptionsLinkOpenFailed;

  /// No description provided for @settingsAdvancedGroupTraffic.
  ///
  /// In en, this message translates to:
  /// **'Traffic and core'**
  String get settingsAdvancedGroupTraffic;

  /// No description provided for @settingsAdvancedGroupSystem.
  ///
  /// In en, this message translates to:
  /// **'System'**
  String get settingsAdvancedGroupSystem;

  /// No description provided for @settingsAdvancedGroupDiagnostics.
  ///
  /// In en, this message translates to:
  /// **'Diagnostics'**
  String get settingsAdvancedGroupDiagnostics;

  /// No description provided for @settingsBackupRestore.
  ///
  /// In en, this message translates to:
  /// **'Backup & restore'**
  String get settingsBackupRestore;

  /// No description provided for @settingsBackupRestoreSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Export/import split tunneling, subscriptions, servers and settings'**
  String get settingsBackupRestoreSubtitle;

  /// No description provided for @settingsSelectAtLeastOne.
  ///
  /// In en, this message translates to:
  /// **'Select at least one section to export'**
  String get settingsSelectAtLeastOne;

  /// No description provided for @settingsBackupSaved.
  ///
  /// In en, this message translates to:
  /// **'Backup saved successfully'**
  String get settingsBackupSaved;

  /// No description provided for @settingsSelectLocation.
  ///
  /// In en, this message translates to:
  /// **'Select location to save backup'**
  String get settingsSelectLocation;

  /// No description provided for @routerExport.
  ///
  /// In en, this message translates to:
  /// **'For router'**
  String get routerExport;

  /// No description provided for @routerExportHint.
  ///
  /// In en, this message translates to:
  /// **'Save selected subscriptions, servers and routes to a .keqwrt file. Open LuCI over HTTPS to import it. Choose a password of at least 12 characters.'**
  String get routerExportHint;

  /// No description provided for @routerRepeatPassword.
  ///
  /// In en, this message translates to:
  /// **'Repeat password'**
  String get routerRepeatPassword;

  /// No description provided for @routerMismatch.
  ///
  /// In en, this message translates to:
  /// **'Passwords do not match'**
  String get routerMismatch;

  /// No description provided for @settingsExportFile.
  ///
  /// In en, this message translates to:
  /// **'Export file'**
  String get settingsExportFile;

  /// No description provided for @settingsImportFile.
  ///
  /// In en, this message translates to:
  /// **'Import from file'**
  String get settingsImportFile;

  /// No description provided for @settingsImportBackup.
  ///
  /// In en, this message translates to:
  /// **'Import backup'**
  String get settingsImportBackup;

  /// No description provided for @settingsChooseWhatToImport.
  ///
  /// In en, this message translates to:
  /// **'Selected sections replace your current data'**
  String get settingsChooseWhatToImport;

  /// No description provided for @settingsSplitTunnelingApps.
  ///
  /// In en, this message translates to:
  /// **'Split tunneling apps'**
  String get settingsSplitTunnelingApps;

  /// No description provided for @settingsSubscriptions.
  ///
  /// In en, this message translates to:
  /// **'Subscriptions'**
  String get settingsSubscriptions;

  /// No description provided for @settingsServersActive.
  ///
  /// In en, this message translates to:
  /// **'Servers (and active server)'**
  String get settingsServersActive;

  /// No description provided for @settingsAppSettings.
  ///
  /// In en, this message translates to:
  /// **'App settings'**
  String get settingsAppSettings;

  /// No description provided for @settingsImport.
  ///
  /// In en, this message translates to:
  /// **'Import'**
  String get settingsImport;

  /// No description provided for @settingsExport.
  ///
  /// In en, this message translates to:
  /// **'Export'**
  String get settingsExport;

  /// No description provided for @settingsPickExportedFile.
  ///
  /// In en, this message translates to:
  /// **'You pick what to restore after choosing the file'**
  String get settingsPickExportedFile;

  /// No description provided for @settingsWorking.
  ///
  /// In en, this message translates to:
  /// **'Working...'**
  String get settingsWorking;

  /// No description provided for @settingsImportedSections.
  ///
  /// In en, this message translates to:
  /// **'Imported: {count} section(s)'**
  String settingsImportedSections(int count);

  /// No description provided for @settingsShareHwidTitle.
  ///
  /// In en, this message translates to:
  /// **'Share device HWID'**
  String get settingsShareHwidTitle;

  /// No description provided for @settingsShareHwidOn.
  ///
  /// In en, this message translates to:
  /// **'Sent with subscription requests'**
  String get settingsShareHwidOn;

  /// No description provided for @settingsShareHwidOff.
  ///
  /// In en, this message translates to:
  /// **'Not shared'**
  String get settingsShareHwidOff;

  /// No description provided for @settingsFilterMetadataTitle.
  ///
  /// In en, this message translates to:
  /// **'Filter info-only servers'**
  String get settingsFilterMetadataTitle;

  /// No description provided for @settingsFilterMetadataOn.
  ///
  /// In en, this message translates to:
  /// **'Hide traffic, expiry, and service entries'**
  String get settingsFilterMetadataOn;

  /// No description provided for @settingsFilterMetadataOff.
  ///
  /// In en, this message translates to:
  /// **'Keep all servers with a real address'**
  String get settingsFilterMetadataOff;

  /// No description provided for @settingsConnectionsLogsTitle.
  ///
  /// In en, this message translates to:
  /// **'Connections and logs'**
  String get settingsConnectionsLogsTitle;

  /// No description provided for @settingsConnectionsLogsSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Active connections, app and core logs'**
  String get settingsConnectionsLogsSubtitle;

  /// No description provided for @settingsLogsTab.
  ///
  /// In en, this message translates to:
  /// **'Logs'**
  String get settingsLogsTab;

  /// No description provided for @settingsXrayCoreLogs.
  ///
  /// In en, this message translates to:
  /// **'Core logs'**
  String get settingsXrayCoreLogs;

  /// No description provided for @settingsXrayCoreLogsDesc.
  ///
  /// In en, this message translates to:
  /// **'Xray and mihomo messages from the current or previous session'**
  String get settingsXrayCoreLogsDesc;

  /// No description provided for @settingsRefresh.
  ///
  /// In en, this message translates to:
  /// **'Refresh'**
  String get settingsRefresh;

  /// No description provided for @settingsCopyLogs.
  ///
  /// In en, this message translates to:
  /// **'Copy logs'**
  String get settingsCopyLogs;

  /// No description provided for @settingsAppVersion.
  ///
  /// In en, this message translates to:
  /// **'App version'**
  String get settingsAppVersion;

  /// No description provided for @settingsChecking.
  ///
  /// In en, this message translates to:
  /// **'Checking...'**
  String get settingsChecking;

  /// No description provided for @settingsCheckFailed.
  ///
  /// In en, this message translates to:
  /// **'Check failed'**
  String get settingsCheckFailed;

  /// No description provided for @settingsUpdateAvailable.
  ///
  /// In en, this message translates to:
  /// **'Update available'**
  String get settingsUpdateAvailable;

  /// No description provided for @settingsUpToDate.
  ///
  /// In en, this message translates to:
  /// **'Up to date'**
  String get settingsUpToDate;

  /// No description provided for @settingsNewVersionAvailable.
  ///
  /// In en, this message translates to:
  /// **'New version available'**
  String get settingsNewVersionAvailable;

  /// No description provided for @settingsDownloading.
  ///
  /// In en, this message translates to:
  /// **'Downloading...'**
  String get settingsDownloading;

  /// No description provided for @settingsCheckForUpdates.
  ///
  /// In en, this message translates to:
  /// **'Check for updates'**
  String get settingsCheckForUpdates;

  /// No description provided for @settingsExportFailed.
  ///
  /// In en, this message translates to:
  /// **'Export failed: {error}'**
  String settingsExportFailed(Object error);

  /// No description provided for @settingsImportFailed.
  ///
  /// In en, this message translates to:
  /// **'Import failed: {error}'**
  String settingsImportFailed(Object error);

  /// No description provided for @settingsDownloadFailed.
  ///
  /// In en, this message translates to:
  /// **'Download failed: {error}'**
  String settingsDownloadFailed(Object error);

  /// No description provided for @settingsCheckFailedError.
  ///
  /// In en, this message translates to:
  /// **'Check failed: {error}'**
  String settingsCheckFailedError(Object error);

  /// No description provided for @settingsLanguageTitle.
  ///
  /// In en, this message translates to:
  /// **'Language'**
  String get settingsLanguageTitle;

  /// No description provided for @settingsLanguageSubtitle.
  ///
  /// In en, this message translates to:
  /// **'{language}'**
  String settingsLanguageSubtitle(Object language);

  /// No description provided for @settingsBehaviourTitle.
  ///
  /// In en, this message translates to:
  /// **'Updates and notifications'**
  String get settingsBehaviourTitle;

  /// No description provided for @settingsBehaviourSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Updates: {interval}'**
  String settingsBehaviourSubtitle(Object interval);

  /// No description provided for @behaviourUpdatesSection.
  ///
  /// In en, this message translates to:
  /// **'App updates'**
  String get behaviourUpdatesSection;

  /// No description provided for @behaviourUpdatePrompt.
  ///
  /// In en, this message translates to:
  /// **'Tell me about a new version'**
  String get behaviourUpdatePrompt;

  /// No description provided for @behaviourEveryDay.
  ///
  /// In en, this message translates to:
  /// **'Every day'**
  String get behaviourEveryDay;

  /// No description provided for @behaviourEvery3Days.
  ///
  /// In en, this message translates to:
  /// **'Every 3 days'**
  String get behaviourEvery3Days;

  /// No description provided for @behaviourEveryWeek.
  ///
  /// In en, this message translates to:
  /// **'Every week'**
  String get behaviourEveryWeek;

  /// No description provided for @behaviourAutoSelectSection.
  ///
  /// In en, this message translates to:
  /// **'Auto server selection'**
  String get behaviourAutoSelectSection;

  /// No description provided for @behaviourAutoSelectSpeed.
  ///
  /// In en, this message translates to:
  /// **'Reaction speed'**
  String get behaviourAutoSelectSpeed;

  /// No description provided for @behaviourAutoSelectCalm.
  ///
  /// In en, this message translates to:
  /// **'Calm'**
  String get behaviourAutoSelectCalm;

  /// No description provided for @behaviourAutoSelectNormal.
  ///
  /// In en, this message translates to:
  /// **'Normal'**
  String get behaviourAutoSelectNormal;

  /// No description provided for @behaviourAutoSelectFast.
  ///
  /// In en, this message translates to:
  /// **'Fast'**
  String get behaviourAutoSelectFast;

  /// No description provided for @behaviourAutoSelectCalmHint.
  ///
  /// In en, this message translates to:
  /// **'Checks less often and switches less aggressively to save battery.'**
  String get behaviourAutoSelectCalmHint;

  /// No description provided for @behaviourAutoSelectNormalHint.
  ///
  /// In en, this message translates to:
  /// **'Balanced speed and stability. This is the default.'**
  String get behaviourAutoSelectNormalHint;

  /// No description provided for @behaviourAutoSelectFastHint.
  ///
  /// In en, this message translates to:
  /// **'Notices stalls sooner and switches away faster. May switch more often and use slightly more battery.'**
  String get behaviourAutoSelectFastHint;

  /// No description provided for @behaviourAutoSelectCustom.
  ///
  /// In en, this message translates to:
  /// **'Set manually'**
  String get behaviourAutoSelectCustom;

  /// No description provided for @behaviourAutoSelectCustomSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Your own values in seconds'**
  String get behaviourAutoSelectCustomSubtitle;

  /// No description provided for @behaviourAutoSelectCustomActive.
  ///
  /// In en, this message translates to:
  /// **'Active now'**
  String get behaviourAutoSelectCustomActive;

  /// No description provided for @behaviourAutoSelectCustomHint.
  ///
  /// In en, this message translates to:
  /// **'Your values below are active. Picking a mode above restores its defaults.'**
  String get behaviourAutoSelectCustomHint;

  /// No description provided for @behaviourAutoSelectTimeout.
  ///
  /// In en, this message translates to:
  /// **'Response timeout'**
  String get behaviourAutoSelectTimeout;

  /// No description provided for @behaviourAutoSelectSilence.
  ///
  /// In en, this message translates to:
  /// **'Silence while app is open'**
  String get behaviourAutoSelectSilence;

  /// No description provided for @behaviourAutoSelectProbe.
  ///
  /// In en, this message translates to:
  /// **'Background check'**
  String get behaviourAutoSelectProbe;

  /// No description provided for @behaviourAutoSelectQuiet.
  ///
  /// In en, this message translates to:
  /// **'Pause after a check'**
  String get behaviourAutoSelectQuiet;

  /// No description provided for @settingsLanguageSystem.
  ///
  /// In en, this message translates to:
  /// **'System default'**
  String get settingsLanguageSystem;

  /// No description provided for @settingsLanguageEnglish.
  ///
  /// In en, this message translates to:
  /// **'English'**
  String get settingsLanguageEnglish;

  /// No description provided for @settingsLanguageRussian.
  ///
  /// In en, this message translates to:
  /// **'Русский'**
  String get settingsLanguageRussian;

  /// No description provided for @settingsLanguageGerman.
  ///
  /// In en, this message translates to:
  /// **'Deutsch'**
  String get settingsLanguageGerman;

  /// No description provided for @settingsLanguageChinese.
  ///
  /// In en, this message translates to:
  /// **'中文'**
  String get settingsLanguageChinese;

  /// No description provided for @settingsLanguageFarsi.
  ///
  /// In en, this message translates to:
  /// **'فارسی'**
  String get settingsLanguageFarsi;

  /// No description provided for @settingsLanguageSheetTitle.
  ///
  /// In en, this message translates to:
  /// **'Choose language'**
  String get settingsLanguageSheetTitle;

  /// No description provided for @splitAddApp.
  ///
  /// In en, this message translates to:
  /// **'Add app'**
  String get splitAddApp;

  /// No description provided for @splitAddAppTitle.
  ///
  /// In en, this message translates to:
  /// **'Add application'**
  String get splitAddAppTitle;

  /// No description provided for @splitAddAppHint.
  ///
  /// In en, this message translates to:
  /// **'Path to .exe or name (e.g. chrome.exe)'**
  String get splitAddAppHint;

  /// No description provided for @splitAddAppPickFile.
  ///
  /// In en, this message translates to:
  /// **'Browse…'**
  String get splitAddAppPickFile;

  /// No description provided for @splitAddAppInvalid.
  ///
  /// In en, this message translates to:
  /// **'Enter a valid .exe name or path'**
  String get splitAddAppInvalid;

  /// No description provided for @splitAddAppHintLinux.
  ///
  /// In en, this message translates to:
  /// **'Path to the program or its name (e.g. firefox)'**
  String get splitAddAppHintLinux;

  /// No description provided for @splitAddAppInvalidLinux.
  ///
  /// In en, this message translates to:
  /// **'Enter a program name or path'**
  String get splitAddAppInvalidLinux;

  /// No description provided for @splitAddAppAdded.
  ///
  /// In en, this message translates to:
  /// **'Added: {name}'**
  String splitAddAppAdded(Object name);

  /// No description provided for @splitProxyModeWarning.
  ///
  /// In en, this message translates to:
  /// **'Split tunneling is not applied in Proxy mode: all traffic goes through the system proxy. Switch the connection mode to TUN (in the side panel) so per-process rules work.'**
  String get splitProxyModeWarning;

  /// No description provided for @settingsLatestVersionInstalled.
  ///
  /// In en, this message translates to:
  /// **'You have the latest version'**
  String get settingsLatestVersionInstalled;

  /// No description provided for @serversPingServer.
  ///
  /// In en, this message translates to:
  /// **'Ping server'**
  String get serversPingServer;

  /// No description provided for @serversCopyAddress.
  ///
  /// In en, this message translates to:
  /// **'Copy server address'**
  String get serversCopyAddress;

  /// No description provided for @serversCopiedToClipboard.
  ///
  /// In en, this message translates to:
  /// **'Copied to clipboard'**
  String get serversCopiedToClipboard;

  /// No description provided for @serversCopyConfig.
  ///
  /// In en, this message translates to:
  /// **'Copy configuration'**
  String get serversCopyConfig;

  /// No description provided for @serversConfigCopied.
  ///
  /// In en, this message translates to:
  /// **'Configuration copied'**
  String get serversConfigCopied;

  /// No description provided for @serversDeleteServer.
  ///
  /// In en, this message translates to:
  /// **'Delete server'**
  String get serversDeleteServer;

  /// No description provided for @desktopConnectionMode.
  ///
  /// In en, this message translates to:
  /// **'Connection mode'**
  String get desktopConnectionMode;

  /// No description provided for @desktopModeShort.
  ///
  /// In en, this message translates to:
  /// **'Mode'**
  String get desktopModeShort;

  /// No description provided for @settingsDesktopTitle.
  ///
  /// In en, this message translates to:
  /// **'Windows'**
  String get settingsDesktopTitle;

  /// No description provided for @settingsDesktopTitleLinux.
  ///
  /// In en, this message translates to:
  /// **'Linux'**
  String get settingsDesktopTitleLinux;

  /// No description provided for @settingsDesktopTitleMacos.
  ///
  /// In en, this message translates to:
  /// **'macOS'**
  String get settingsDesktopTitleMacos;

  /// No description provided for @settingsDesktopSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Tray, autostart, auto-connect'**
  String get settingsDesktopSubtitle;

  /// No description provided for @settingsMinimizeToTray.
  ///
  /// In en, this message translates to:
  /// **'Minimize to tray on close'**
  String get settingsMinimizeToTray;

  /// No description provided for @settingsLaunchAtStartup.
  ///
  /// In en, this message translates to:
  /// **'Start with Windows'**
  String get settingsLaunchAtStartup;

  /// No description provided for @settingsLaunchAtLogin.
  ///
  /// In en, this message translates to:
  /// **'Start at login'**
  String get settingsLaunchAtLogin;

  /// No description provided for @settingsAutostartInTray.
  ///
  /// In en, this message translates to:
  /// **'Start in the tray, without a window'**
  String get settingsAutostartInTray;

  /// No description provided for @settingsAutostartAdminFailed.
  ///
  /// In en, this message translates to:
  /// **'Administrator rights were not granted'**
  String get settingsAutostartAdminFailed;

  /// No description provided for @settingsAutoConnectOnAutostart.
  ///
  /// In en, this message translates to:
  /// **'Connect on autostart'**
  String get settingsAutoConnectOnAutostart;

  /// No description provided for @settingsAutoConnectRequiresAutostart.
  ///
  /// In en, this message translates to:
  /// **'Enable \"Start with Windows\" first'**
  String get settingsAutoConnectRequiresAutostart;

  /// No description provided for @settingsAutoConnectRequiresLogin.
  ///
  /// In en, this message translates to:
  /// **'Enable \"Start at login\" first'**
  String get settingsAutoConnectRequiresLogin;

  /// No description provided for @desktopTunServiceTitle.
  ///
  /// In en, this message translates to:
  /// **'Service for TUN'**
  String get desktopTunServiceTitle;

  /// No description provided for @desktopTunServiceMessage.
  ///
  /// In en, this message translates to:
  /// **'TUN mode runs through the keqdroid service. It is installed once: Windows asks for permission, and after that TUN turns on without it and without a restart.'**
  String get desktopTunServiceMessage;

  /// No description provided for @desktopTunServiceUpdateMessage.
  ///
  /// In en, this message translates to:
  /// **'The app was updated, and the keqdroid service for TUN needs updating too. Windows asks for permission.'**
  String get desktopTunServiceUpdateMessage;

  /// No description provided for @desktopTunServiceMessageMacos.
  ///
  /// In en, this message translates to:
  /// **'TUN mode runs through the keqdroid service. It is installed once: macOS asks for an administrator password, and after that TUN turns on without it and without a restart.'**
  String get desktopTunServiceMessageMacos;

  /// No description provided for @desktopTunServiceUpdateMessageMacos.
  ///
  /// In en, this message translates to:
  /// **'The app was updated, and the keqdroid service for TUN needs updating too. macOS asks for an administrator password.'**
  String get desktopTunServiceUpdateMessageMacos;

  /// No description provided for @desktopTunServiceInstall.
  ///
  /// In en, this message translates to:
  /// **'Install the service'**
  String get desktopTunServiceInstall;

  /// No description provided for @desktopTunServiceUpdate.
  ///
  /// In en, this message translates to:
  /// **'Update the service'**
  String get desktopTunServiceUpdate;

  /// No description provided for @desktopTunServiceCancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get desktopTunServiceCancel;

  /// No description provided for @desktopTunServiceFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not install the service'**
  String get desktopTunServiceFailed;

  /// No description provided for @trayConnect.
  ///
  /// In en, this message translates to:
  /// **'Connect'**
  String get trayConnect;

  /// No description provided for @trayDisconnect.
  ///
  /// In en, this message translates to:
  /// **'Disconnect'**
  String get trayDisconnect;

  /// No description provided for @trayOpenApp.
  ///
  /// In en, this message translates to:
  /// **'Open app'**
  String get trayOpenApp;

  /// No description provided for @trayExit.
  ///
  /// In en, this message translates to:
  /// **'Exit'**
  String get trayExit;

  /// No description provided for @trayPickServer.
  ///
  /// In en, this message translates to:
  /// **'Select server…'**
  String get trayPickServer;

  /// No description provided for @trayModeProxy.
  ///
  /// In en, this message translates to:
  /// **'Proxy'**
  String get trayModeProxy;

  /// No description provided for @trayModeTun.
  ///
  /// In en, this message translates to:
  /// **'TUN'**
  String get trayModeTun;

  /// No description provided for @trayStatusConnected.
  ///
  /// In en, this message translates to:
  /// **'Connected'**
  String get trayStatusConnected;

  /// No description provided for @trayStatusDisconnected.
  ///
  /// In en, this message translates to:
  /// **'Disconnected'**
  String get trayStatusDisconnected;

  /// No description provided for @trayStatusError.
  ///
  /// In en, this message translates to:
  /// **'Error'**
  String get trayStatusError;

  /// No description provided for @serversSortTitle.
  ///
  /// In en, this message translates to:
  /// **'Sort servers'**
  String get serversSortTitle;

  /// No description provided for @serversSortDefault.
  ///
  /// In en, this message translates to:
  /// **'Default order'**
  String get serversSortDefault;

  /// No description provided for @serversSortPing.
  ///
  /// In en, this message translates to:
  /// **'Ping (low → high)'**
  String get serversSortPing;

  /// No description provided for @serversSortSpeed.
  ///
  /// In en, this message translates to:
  /// **'Speed (high → low)'**
  String get serversSortSpeed;

  /// No description provided for @serversSortName.
  ///
  /// In en, this message translates to:
  /// **'Name (A → Z)'**
  String get serversSortName;

  /// No description provided for @updateActionSkip.
  ///
  /// In en, this message translates to:
  /// **'Skip this version'**
  String get updateActionSkip;

  /// No description provided for @updateSizeLabel.
  ///
  /// In en, this message translates to:
  /// **'Size: {size}'**
  String updateSizeLabel(Object size);

  /// No description provided for @updateOpenDownload.
  ///
  /// In en, this message translates to:
  /// **'Open download'**
  String get updateOpenDownload;

  /// No description provided for @updateNoticeProgressChannel.
  ///
  /// In en, this message translates to:
  /// **'Update download'**
  String get updateNoticeProgressChannel;

  /// No description provided for @updateNoticeResultChannel.
  ///
  /// In en, this message translates to:
  /// **'App updates'**
  String get updateNoticeResultChannel;

  /// No description provided for @updateNoticeDownloading.
  ///
  /// In en, this message translates to:
  /// **'Downloading update {version}'**
  String updateNoticeDownloading(Object version);

  /// No description provided for @updateNoticeReady.
  ///
  /// In en, this message translates to:
  /// **'Update {version} downloaded'**
  String updateNoticeReady(Object version);

  /// No description provided for @updateNoticeReadyHint.
  ///
  /// In en, this message translates to:
  /// **'Tap to install'**
  String get updateNoticeReadyHint;

  /// No description provided for @updateNoticeFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t download the update'**
  String get updateNoticeFailed;

  /// No description provided for @updateNoticeFailedHint.
  ///
  /// In en, this message translates to:
  /// **'Tap to try again'**
  String get updateNoticeFailedHint;

  /// No description provided for @vpnConnectedGeneric.
  ///
  /// In en, this message translates to:
  /// **'VPN connected'**
  String get vpnConnectedGeneric;

  /// No description provided for @serversImportedSummary.
  ///
  /// In en, this message translates to:
  /// **'Servers added: {added} of {total}'**
  String serversImportedSummary(Object added, Object total);

  /// No description provided for @sidebarJumpTitle.
  ///
  /// In en, this message translates to:
  /// **'Jump to'**
  String get sidebarJumpTitle;

  /// No description provided for @desktopRailCollapse.
  ///
  /// In en, this message translates to:
  /// **'Collapse panel'**
  String get desktopRailCollapse;

  /// No description provided for @desktopRailExpand.
  ///
  /// In en, this message translates to:
  /// **'Expand panel'**
  String get desktopRailExpand;

  /// No description provided for @serversScrollToEnd.
  ///
  /// In en, this message translates to:
  /// **'Jump to end'**
  String get serversScrollToEnd;

  /// No description provided for @serversScrollToTop.
  ///
  /// In en, this message translates to:
  /// **'Jump to top'**
  String get serversScrollToTop;

  /// No description provided for @serversJumpToActive.
  ///
  /// In en, this message translates to:
  /// **'Show in list'**
  String get serversJumpToActive;

  /// No description provided for @exitIpLabel.
  ///
  /// In en, this message translates to:
  /// **'IP that websites see'**
  String get exitIpLabel;

  /// No description provided for @serversAutoSelect.
  ///
  /// In en, this message translates to:
  /// **'Auto'**
  String get serversAutoSelect;

  /// No description provided for @serversAutoSelectTooltip.
  ///
  /// In en, this message translates to:
  /// **'The app picks the server in this subscription and switches when it stops working'**
  String get serversAutoSelectTooltip;

  /// No description provided for @serversAutoSkipHint.
  ///
  /// In en, this message translates to:
  /// **'Auto skips the marked ones'**
  String get serversAutoSkipHint;

  /// No description provided for @serversAutoSkipDone.
  ///
  /// In en, this message translates to:
  /// **'Done'**
  String get serversAutoSkipDone;

  /// No description provided for @serversAutoSkipKeepOne.
  ///
  /// In en, this message translates to:
  /// **'Auto needs at least one server'**
  String get serversAutoSkipKeepOne;

  /// No description provided for @serversManualGroup.
  ///
  /// In en, this message translates to:
  /// **'Manual servers'**
  String get serversManualGroup;

  /// No description provided for @serversTabServers.
  ///
  /// In en, this message translates to:
  /// **'Servers'**
  String get serversTabServers;

  /// No description provided for @serversTabGroups.
  ///
  /// In en, this message translates to:
  /// **'Groups · {count}'**
  String serversTabGroups(int count);

  /// No description provided for @serverGroupsInactive.
  ///
  /// In en, this message translates to:
  /// **'Work while a server of this subscription is selected'**
  String get serverGroupsInactive;

  /// No description provided for @serverGroupPickHint.
  ///
  /// In en, this message translates to:
  /// **'Only for these sites, everything else stays as it is'**
  String get serverGroupPickHint;

  /// No description provided for @serverGroupNow.
  ///
  /// In en, this message translates to:
  /// **'now {name}'**
  String serverGroupNow(String name);

  /// No description provided for @serverGroupAuto.
  ///
  /// In en, this message translates to:
  /// **'picks by itself'**
  String get serverGroupAuto;

  /// No description provided for @serverGroupMainHint.
  ///
  /// In en, this message translates to:
  /// **'Everything not sent to other groups goes here'**
  String get serverGroupMainHint;

  /// No description provided for @serverGroupViaHint.
  ///
  /// In en, this message translates to:
  /// **'Works when chosen in {name}'**
  String serverGroupViaHint(String name);

  /// No description provided for @serverGroupServersHint.
  ///
  /// In en, this message translates to:
  /// **'Picks the fastest by itself. Pick a server to stay on it'**
  String get serverGroupServersHint;

  /// No description provided for @serverGroupAutomatically.
  ///
  /// In en, this message translates to:
  /// **'Automatically'**
  String get serverGroupAutomatically;

  /// No description provided for @serverGroupPinned.
  ///
  /// In en, this message translates to:
  /// **'pinned {name}'**
  String serverGroupPinned(String name);

  /// No description provided for @serversEmptyGroupHint.
  ///
  /// In en, this message translates to:
  /// **'No servers in this subscription'**
  String get serversEmptyGroupHint;

  /// No description provided for @statsInLabel.
  ///
  /// In en, this message translates to:
  /// **'In'**
  String get statsInLabel;

  /// No description provided for @statsTimeLabel.
  ///
  /// In en, this message translates to:
  /// **'Time'**
  String get statsTimeLabel;

  /// No description provided for @statsDownloadLabel.
  ///
  /// In en, this message translates to:
  /// **'Download speed'**
  String get statsDownloadLabel;

  /// No description provided for @statsUploadLabel.
  ///
  /// In en, this message translates to:
  /// **'Upload speed'**
  String get statsUploadLabel;

  /// No description provided for @statsSplitVpnTag.
  ///
  /// In en, this message translates to:
  /// **'VPN'**
  String get statsSplitVpnTag;

  /// No description provided for @statsSplitDirectTag.
  ///
  /// In en, this message translates to:
  /// **'direct'**
  String get statsSplitDirectTag;

  /// No description provided for @statsSplitVpnLabel.
  ///
  /// In en, this message translates to:
  /// **'Through the VPN'**
  String get statsSplitVpnLabel;

  /// No description provided for @statsSplitDirectLabel.
  ///
  /// In en, this message translates to:
  /// **'Bypassing the VPN'**
  String get statsSplitDirectLabel;

  /// No description provided for @statsSplitTotalLabel.
  ///
  /// In en, this message translates to:
  /// **'Transferred'**
  String get statsSplitTotalLabel;

  /// No description provided for @qrScanTitle.
  ///
  /// In en, this message translates to:
  /// **'Scan QR code'**
  String get qrScanTitle;

  /// No description provided for @qrScanHint.
  ///
  /// In en, this message translates to:
  /// **'Point the camera at a QR code'**
  String get qrScanHint;

  /// No description provided for @qrScanCameraError.
  ///
  /// In en, this message translates to:
  /// **'Camera unavailable'**
  String get qrScanCameraError;

  /// No description provided for @serversScanQrHint.
  ///
  /// In en, this message translates to:
  /// **'Server link or subscription link'**
  String get serversScanQrHint;

  /// No description provided for @desktopQrTitle.
  ///
  /// In en, this message translates to:
  /// **'QR code'**
  String get desktopQrTitle;

  /// No description provided for @desktopQrHint.
  ///
  /// In en, this message translates to:
  /// **'From the screen or a picture'**
  String get desktopQrHint;

  /// No description provided for @desktopQrFromScreen.
  ///
  /// In en, this message translates to:
  /// **'From the screen'**
  String get desktopQrFromScreen;

  /// No description provided for @desktopQrFromScreenHint.
  ///
  /// In en, this message translates to:
  /// **'A code that is open on the screen right now'**
  String get desktopQrFromScreenHint;

  /// No description provided for @desktopQrFromImage.
  ///
  /// In en, this message translates to:
  /// **'From a picture'**
  String get desktopQrFromImage;

  /// No description provided for @desktopQrFromImageHint.
  ///
  /// In en, this message translates to:
  /// **'PNG, JPG, WebP or BMP with a QR code'**
  String get desktopQrFromImageHint;

  /// No description provided for @desktopQrNotFoundScreen.
  ///
  /// In en, this message translates to:
  /// **'No QR code found on the screen'**
  String get desktopQrNotFoundScreen;

  /// No description provided for @desktopQrNotFoundImage.
  ///
  /// In en, this message translates to:
  /// **'No QR code found in the picture'**
  String get desktopQrNotFoundImage;

  /// No description provided for @desktopQrCaptureFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not capture the screen'**
  String get desktopQrCaptureFailed;

  /// No description provided for @qrSubscriptionAdded.
  ///
  /// In en, this message translates to:
  /// **'Subscription added: {name}'**
  String qrSubscriptionAdded(Object name);

  /// No description provided for @qrNotSubscriptionLink.
  ///
  /// In en, this message translates to:
  /// **'QR code doesn\'t contain a subscription link'**
  String get qrNotSubscriptionLink;

  /// No description provided for @routingProfileImported.
  ///
  /// In en, this message translates to:
  /// **'Routing profile added: {name}'**
  String routingProfileImported(Object name);

  /// No description provided for @routingProfileFromProvider.
  ///
  /// In en, this message translates to:
  /// **'From the provider'**
  String get routingProfileFromProvider;

  /// No description provided for @routingProfileLockedHint.
  ///
  /// In en, this message translates to:
  /// **'The provider sends these rules. To edit them, turn on “{setting}”: the profile becomes yours.'**
  String routingProfileLockedHint(Object setting);

  /// No description provided for @routingShareSkipped.
  ///
  /// In en, this message translates to:
  /// **'Routes for chosen apps, through another server, with a protocol or a port and with links to lists won\'t go into the link: {count}'**
  String routingShareSkipped(int count);

  /// No description provided for @tvReceiveTitle.
  ///
  /// In en, this message translates to:
  /// **'Receive from phone'**
  String get tvReceiveTitle;

  /// No description provided for @tvReceiveSubtitle.
  ///
  /// In en, this message translates to:
  /// **'A subscription from your phone over Wi-Fi'**
  String get tvReceiveSubtitle;

  /// No description provided for @tvReceiveHint.
  ///
  /// In en, this message translates to:
  /// **'Scan the code in keqdroid on your phone. The phone and the TV must be on the same Wi-Fi network.'**
  String get tvReceiveHint;

  /// No description provided for @tvReceiveWaiting.
  ///
  /// In en, this message translates to:
  /// **'Waiting for a subscription…'**
  String get tvReceiveWaiting;

  /// No description provided for @tvReceiveGot.
  ///
  /// In en, this message translates to:
  /// **'Received: {name}'**
  String tvReceiveGot(Object name);

  /// No description provided for @tvReceiveFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t add it: {error}'**
  String tvReceiveFailed(Object error);

  /// No description provided for @tvReceiveNoNetwork.
  ///
  /// In en, this message translates to:
  /// **'The TV isn\'t connected to a network'**
  String get tvReceiveNoNetwork;

  /// No description provided for @tvSendTitle.
  ///
  /// In en, this message translates to:
  /// **'Send to TV'**
  String get tvSendTitle;

  /// No description provided for @tvSendPick.
  ///
  /// In en, this message translates to:
  /// **'Which subscription do you want to send?'**
  String get tvSendPick;

  /// No description provided for @tvSendAction.
  ///
  /// In en, this message translates to:
  /// **'Send'**
  String get tvSendAction;

  /// No description provided for @tvSendDone.
  ///
  /// In en, this message translates to:
  /// **'Subscription sent to the TV'**
  String get tvSendDone;

  /// No description provided for @tvSendNothing.
  ///
  /// In en, this message translates to:
  /// **'There are no subscriptions on this phone to send'**
  String get tvSendNothing;

  /// No description provided for @tvSendUnreachable.
  ///
  /// In en, this message translates to:
  /// **'The TV isn\'t responding. Check that the phone and the TV are on the same Wi-Fi network and the receive screen is open on the TV.'**
  String get tvSendUnreachable;

  /// No description provided for @tvSendExpired.
  ///
  /// In en, this message translates to:
  /// **'This code has expired. Reopen the receive screen on the TV and scan the new code.'**
  String get tvSendExpired;

  /// No description provided for @tvSendRejected.
  ///
  /// In en, this message translates to:
  /// **'The TV didn\'t add the subscription: {error}'**
  String tvSendRejected(Object error);

  /// No description provided for @settingsHotkeysTitle.
  ///
  /// In en, this message translates to:
  /// **'Hotkeys'**
  String get settingsHotkeysTitle;

  /// No description provided for @settingsHotkeysSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Shortcuts for connection, mode and servers'**
  String get settingsHotkeysSubtitle;

  /// No description provided for @hotkeysHintGlobal.
  ///
  /// In en, this message translates to:
  /// **'Hotkeys work system-wide, even when the window is hidden in the tray. All hotkeys are disabled until you assign them.'**
  String get hotkeysHintGlobal;

  /// No description provided for @hotkeysHintInApp.
  ///
  /// In en, this message translates to:
  /// **'On Linux hotkeys work while the app window is focused. All hotkeys are disabled until you assign them.'**
  String get hotkeysHintInApp;

  /// No description provided for @hotkeysHintPortal.
  ///
  /// In en, this message translates to:
  /// **'Hotkeys work system-wide, even from the tray. The system confirms each shortcut in its own dialog, and if you pick a different one there, that one works. All hotkeys are disabled until you assign them.'**
  String get hotkeysHintPortal;

  /// No description provided for @hotkeyActionToggleConnection.
  ///
  /// In en, this message translates to:
  /// **'Connect / disconnect'**
  String get hotkeyActionToggleConnection;

  /// No description provided for @hotkeyActionToggleTun.
  ///
  /// In en, this message translates to:
  /// **'Switch TUN / Proxy'**
  String get hotkeyActionToggleTun;

  /// No description provided for @hotkeyActionBestPing.
  ///
  /// In en, this message translates to:
  /// **'Switch to the best-ping server'**
  String get hotkeyActionBestPing;

  /// No description provided for @hotkeyActionToggleWindow.
  ///
  /// In en, this message translates to:
  /// **'Show / hide window'**
  String get hotkeyActionToggleWindow;

  /// No description provided for @hotkeyNotSet.
  ///
  /// In en, this message translates to:
  /// **'Not set'**
  String get hotkeyNotSet;

  /// No description provided for @hotkeyPressKeys.
  ///
  /// In en, this message translates to:
  /// **'Press a shortcut…'**
  String get hotkeyPressKeys;

  /// No description provided for @hotkeyRecordingHint.
  ///
  /// In en, this message translates to:
  /// **'Esc cancels, Backspace clears'**
  String get hotkeyRecordingHint;

  /// No description provided for @hotkeyNeedsModifier.
  ///
  /// In en, this message translates to:
  /// **'Use a modifier (Ctrl/Alt/Shift/Win) or an F-key'**
  String get hotkeyNeedsModifier;

  /// No description provided for @hotkeyConflictTaken.
  ///
  /// In en, this message translates to:
  /// **'Shortcut {combo} is already taken by another app'**
  String hotkeyConflictTaken(Object combo);

  /// No description provided for @hotkeyClearTooltip.
  ///
  /// In en, this message translates to:
  /// **'Clear shortcut'**
  String get hotkeyClearTooltip;

  /// No description provided for @hotkeyNoPingData.
  ///
  /// In en, this message translates to:
  /// **'No ping results yet, run a ping test first'**
  String get hotkeyNoPingData;

  /// No description provided for @clipboardNoSubscriptionLink.
  ///
  /// In en, this message translates to:
  /// **'Clipboard has no subscription link (http/https)'**
  String get clipboardNoSubscriptionLink;

  /// No description provided for @clipboardNoRoutingLink.
  ///
  /// In en, this message translates to:
  /// **'Clipboard has no routing profile link'**
  String get clipboardNoRoutingLink;

  /// No description provided for @clipboardBrokenRoutingLink.
  ///
  /// In en, this message translates to:
  /// **'Routing profile link is broken'**
  String get clipboardBrokenRoutingLink;

  /// No description provided for @clipboardAdding.
  ///
  /// In en, this message translates to:
  /// **'Adding…'**
  String get clipboardAdding;

  /// No description provided for @splitTunnelingReconnectHint.
  ///
  /// In en, this message translates to:
  /// **'Changes apply after reconnecting the VPN'**
  String get splitTunnelingReconnectHint;

  /// No description provided for @serversDeleteConfirm.
  ///
  /// In en, this message translates to:
  /// **'Are you sure you want to delete \"{name}\"?'**
  String serversDeleteConfirm(Object name);

  /// No description provided for @errorTunAdminMessage.
  ///
  /// In en, this message translates to:
  /// **'TUN mode on Windows needs Administrator rights.'**
  String get errorTunAdminMessage;

  /// No description provided for @errorTunAdminMessageMacos.
  ///
  /// In en, this message translates to:
  /// **'TUN mode on macOS needs administrator rights.'**
  String get errorTunAdminMessageMacos;

  /// No description provided for @errorTunAdminAction.
  ///
  /// In en, this message translates to:
  /// **'Turn TUN on again in the sidebar: the app offers to install its service. Or switch to Proxy mode.'**
  String get errorTunAdminAction;

  /// No description provided for @errorTunAdapterRefusedTitle.
  ///
  /// In en, this message translates to:
  /// **'Windows Refused the Adapter'**
  String get errorTunAdapterRefusedTitle;

  /// No description provided for @errorTunAdapterRefusedMessage.
  ///
  /// In en, this message translates to:
  /// **'Windows refused the TUN adapter three times in a row. The server is fine.'**
  String get errorTunAdapterRefusedMessage;

  /// No description provided for @errorTunAdapterRefusedAction.
  ///
  /// In en, this message translates to:
  /// **'Connect again in a minute or restart the computer. Proxy mode still works.'**
  String get errorTunAdapterRefusedAction;

  /// No description provided for @errorPolkitMissingTitle.
  ///
  /// In en, this message translates to:
  /// **'Polkit Required'**
  String get errorPolkitMissingTitle;

  /// No description provided for @errorPolkitMissingMessage.
  ///
  /// In en, this message translates to:
  /// **'TUN mode starts the core as root through pkexec, and polkit is not installed.'**
  String get errorPolkitMissingMessage;

  /// No description provided for @errorPolkitMissingAction.
  ///
  /// In en, this message translates to:
  /// **'Install polkit together with an authentication agent, run the app as root (sudo -E keqdroid), or switch to Proxy mode in settings.'**
  String get errorPolkitMissingAction;

  /// No description provided for @errorPolkitNoAgentTitle.
  ///
  /// In en, this message translates to:
  /// **'Polkit Required'**
  String get errorPolkitNoAgentTitle;

  /// No description provided for @errorPolkitNoAgentMessage.
  ///
  /// In en, this message translates to:
  /// **'Nothing answered the request for root: no polkit authentication agent is running.'**
  String get errorPolkitNoAgentMessage;

  /// No description provided for @errorPolkitNoAgentAction.
  ///
  /// In en, this message translates to:
  /// **'Start a polkit agent for your desktop (polkit-gnome, lxqt-policykit and the like), or switch to Proxy mode in settings.'**
  String get errorPolkitNoAgentAction;

  /// No description provided for @errorVpnPermissionMessage.
  ///
  /// In en, this message translates to:
  /// **'VPN permission was not granted.'**
  String get errorVpnPermissionMessage;

  /// No description provided for @errorVpnPermissionAction.
  ///
  /// In en, this message translates to:
  /// **'Allow VPN permission in the system dialog and try again.'**
  String get errorVpnPermissionAction;

  /// No description provided for @errorHwidBindMessage.
  ///
  /// In en, this message translates to:
  /// **'Provider requires HWID binding for this device.'**
  String get errorHwidBindMessage;

  /// No description provided for @errorHwidBindAction.
  ///
  /// In en, this message translates to:
  /// **'Bind this device in provider panel, then refresh subscription.'**
  String get errorHwidBindAction;

  /// No description provided for @errorDeviceLimitMessage.
  ///
  /// In en, this message translates to:
  /// **'Provider refused subscription due to device limit.'**
  String get errorDeviceLimitMessage;

  /// No description provided for @errorDeviceLimitAction.
  ///
  /// In en, this message translates to:
  /// **'Remove old devices in provider panel or raise device limit.'**
  String get errorDeviceLimitAction;

  /// No description provided for @errorConfigInvalidMessage.
  ///
  /// In en, this message translates to:
  /// **'Subscription or server configuration is invalid.'**
  String get errorConfigInvalidMessage;

  /// No description provided for @errorConfigInvalidAction.
  ///
  /// In en, this message translates to:
  /// **'Check URL/config format and import a valid subscription link.'**
  String get errorConfigInvalidAction;

  /// No description provided for @errorAuthDeniedMessage.
  ///
  /// In en, this message translates to:
  /// **'Access to subscription is denied by provider.'**
  String get errorAuthDeniedMessage;

  /// No description provided for @errorAuthDeniedAction.
  ///
  /// In en, this message translates to:
  /// **'Check token/credentials and verify subscription has not expired.'**
  String get errorAuthDeniedAction;

  /// No description provided for @errorSubUrlInvalidMessage.
  ///
  /// In en, this message translates to:
  /// **'Subscription link is missing or expired.'**
  String get errorSubUrlInvalidMessage;

  /// No description provided for @errorSubUrlInvalidAction.
  ///
  /// In en, this message translates to:
  /// **'Request a fresh URL from provider and update it in app.'**
  String get errorSubUrlInvalidAction;

  /// No description provided for @errorSubInsecureHttpMessage.
  ///
  /// In en, this message translates to:
  /// **'Subscription link uses plain http, updates are blocked.'**
  String get errorSubInsecureHttpMessage;

  /// No description provided for @errorSubInsecureHttpAction.
  ///
  /// In en, this message translates to:
  /// **'Replace the link with its https:// version.'**
  String get errorSubInsecureHttpAction;

  /// No description provided for @subInsecureHttpWarning.
  ///
  /// In en, this message translates to:
  /// **'http link, updates are blocked'**
  String get subInsecureHttpWarning;

  /// No description provided for @subSwitchToHttps.
  ///
  /// In en, this message translates to:
  /// **'Switch to https'**
  String get subSwitchToHttps;

  /// No description provided for @errorNetworkMessage.
  ///
  /// In en, this message translates to:
  /// **'Cannot reach server right now.'**
  String get errorNetworkMessage;

  /// No description provided for @errorNetworkAction.
  ///
  /// In en, this message translates to:
  /// **'Check internet, DNS, and server availability, then retry.'**
  String get errorNetworkAction;

  /// No description provided for @errorUnknownAction.
  ///
  /// In en, this message translates to:
  /// **'Retry operation. If issue repeats, check server and app settings.'**
  String get errorUnknownAction;

  /// No description provided for @errorFileDialogMessage.
  ///
  /// In en, this message translates to:
  /// **'This desktop session has no file chooser: neither an XDG portal backend nor zenity/kdialog.'**
  String get errorFileDialogMessage;

  /// No description provided for @errorFileDialogAction.
  ///
  /// In en, this message translates to:
  /// **'Install xdg-desktop-portal-gtk (or zenity), or paste the config text instead of picking a file.'**
  String get errorFileDialogAction;

  /// No description provided for @errorFileDialogAndroidMessage.
  ///
  /// In en, this message translates to:
  /// **'This device has no system file picker.'**
  String get errorFileDialogAndroidMessage;

  /// No description provided for @errorFileDialogAndroidAction.
  ///
  /// In en, this message translates to:
  /// **'Send a subscription or backup via “Receive from phone”, or paste a link from the clipboard.'**
  String get errorFileDialogAndroidAction;

  /// No description provided for @errorTunAdminTitle.
  ///
  /// In en, this message translates to:
  /// **'Permission Required'**
  String get errorTunAdminTitle;

  /// No description provided for @errorVpnPermissionTitle.
  ///
  /// In en, this message translates to:
  /// **'Permission Required'**
  String get errorVpnPermissionTitle;

  /// No description provided for @errorHwidBindTitle.
  ///
  /// In en, this message translates to:
  /// **'Device Binding Required'**
  String get errorHwidBindTitle;

  /// No description provided for @errorDeviceLimitTitle.
  ///
  /// In en, this message translates to:
  /// **'Device Limit Reached'**
  String get errorDeviceLimitTitle;

  /// No description provided for @errorProviderNoHostsTitle.
  ///
  /// In en, this message translates to:
  /// **'Provider Configuration Required'**
  String get errorProviderNoHostsTitle;

  /// No description provided for @errorConfigInvalidTitle.
  ///
  /// In en, this message translates to:
  /// **'Configuration Error'**
  String get errorConfigInvalidTitle;

  /// No description provided for @errorAuthDeniedTitle.
  ///
  /// In en, this message translates to:
  /// **'Authorization Failed'**
  String get errorAuthDeniedTitle;

  /// No description provided for @errorSubUrlInvalidTitle.
  ///
  /// In en, this message translates to:
  /// **'Subscription URL Invalid'**
  String get errorSubUrlInvalidTitle;

  /// No description provided for @errorSubInsecureHttpTitle.
  ///
  /// In en, this message translates to:
  /// **'Insecure Subscription URL'**
  String get errorSubInsecureHttpTitle;

  /// No description provided for @errorNetworkTitle.
  ///
  /// In en, this message translates to:
  /// **'Network Error'**
  String get errorNetworkTitle;

  /// No description provided for @errorUnknownTitle.
  ///
  /// In en, this message translates to:
  /// **'Operation Failed'**
  String get errorUnknownTitle;

  /// No description provided for @errorFileDialogTitle.
  ///
  /// In en, this message translates to:
  /// **'No File Dialog'**
  String get errorFileDialogTitle;

  /// No description provided for @serversPin.
  ///
  /// In en, this message translates to:
  /// **'Pin server'**
  String get serversPin;

  /// No description provided for @serversUnpin.
  ///
  /// In en, this message translates to:
  /// **'Unpin server'**
  String get serversUnpin;

  /// No description provided for @serversRename.
  ///
  /// In en, this message translates to:
  /// **'Rename'**
  String get serversRename;

  /// No description provided for @serversRenameTitle.
  ///
  /// In en, this message translates to:
  /// **'Rename server'**
  String get serversRenameTitle;

  /// No description provided for @serversRenameHint.
  ///
  /// In en, this message translates to:
  /// **'Server name'**
  String get serversRenameHint;

  /// No description provided for @serversRenameReset.
  ///
  /// In en, this message translates to:
  /// **'Reset'**
  String get serversRenameReset;

  /// No description provided for @serversRenameOriginal.
  ///
  /// In en, this message translates to:
  /// **'Original name: {name}'**
  String serversRenameOriginal(Object name);

  /// No description provided for @serversEditConfig.
  ///
  /// In en, this message translates to:
  /// **'Edit configuration'**
  String get serversEditConfig;

  /// No description provided for @serverEditorTitle.
  ///
  /// In en, this message translates to:
  /// **'Server configuration'**
  String get serverEditorTitle;

  /// No description provided for @serverEditorSectionGeneral.
  ///
  /// In en, this message translates to:
  /// **'Server'**
  String get serverEditorSectionGeneral;

  /// No description provided for @serverEditorSectionSecurity.
  ///
  /// In en, this message translates to:
  /// **'Security'**
  String get serverEditorSectionSecurity;

  /// No description provided for @serverEditorSectionTransport.
  ///
  /// In en, this message translates to:
  /// **'Transport'**
  String get serverEditorSectionTransport;

  /// No description provided for @serverEditorSectionProtocol.
  ///
  /// In en, this message translates to:
  /// **'Protocol settings'**
  String get serverEditorSectionProtocol;

  /// No description provided for @serverEditorAddress.
  ///
  /// In en, this message translates to:
  /// **'Address'**
  String get serverEditorAddress;

  /// No description provided for @serverEditorPort.
  ///
  /// In en, this message translates to:
  /// **'Port'**
  String get serverEditorPort;

  /// No description provided for @serverEditorPassword.
  ///
  /// In en, this message translates to:
  /// **'Password'**
  String get serverEditorPassword;

  /// No description provided for @serverEditorMethod.
  ///
  /// In en, this message translates to:
  /// **'Encryption method'**
  String get serverEditorMethod;

  /// No description provided for @serverEditorEncryption.
  ///
  /// In en, this message translates to:
  /// **'Encryption'**
  String get serverEditorEncryption;

  /// No description provided for @serverEditorSecurityMode.
  ///
  /// In en, this message translates to:
  /// **'Security mode'**
  String get serverEditorSecurityMode;

  /// No description provided for @serverEditorFingerprint.
  ///
  /// In en, this message translates to:
  /// **'Fingerprint (uTLS)'**
  String get serverEditorFingerprint;

  /// No description provided for @serverEditorAlpn.
  ///
  /// In en, this message translates to:
  /// **'ALPN (comma-separated)'**
  String get serverEditorAlpn;

  /// No description provided for @serverEditorAllowInsecure.
  ///
  /// In en, this message translates to:
  /// **'Allow insecure certificate (insecure)'**
  String get serverEditorAllowInsecure;

  /// No description provided for @serverEditorPbk.
  ///
  /// In en, this message translates to:
  /// **'Public key (pbk)'**
  String get serverEditorPbk;

  /// No description provided for @serverEditorSid.
  ///
  /// In en, this message translates to:
  /// **'Short ID (sid)'**
  String get serverEditorSid;

  /// No description provided for @serverEditorSpx.
  ///
  /// In en, this message translates to:
  /// **'SpiderX (spx)'**
  String get serverEditorSpx;

  /// No description provided for @serverEditorPinnedCert.
  ///
  /// In en, this message translates to:
  /// **'Pinned certificate (SHA-256)'**
  String get serverEditorPinnedCert;

  /// No description provided for @serverEditorVerifyCertName.
  ///
  /// In en, this message translates to:
  /// **'Verify certificate name'**
  String get serverEditorVerifyCertName;

  /// No description provided for @serverEditorPqv.
  ///
  /// In en, this message translates to:
  /// **'Post-quantum key (ML-DSA-65)'**
  String get serverEditorPqv;

  /// No description provided for @serverEditorEarlyData.
  ///
  /// In en, this message translates to:
  /// **'Early data, bytes'**
  String get serverEditorEarlyData;

  /// No description provided for @serverEditorPadding.
  ///
  /// In en, this message translates to:
  /// **'Padding, bytes'**
  String get serverEditorPadding;

  /// No description provided for @serverEditorExtra.
  ///
  /// In en, this message translates to:
  /// **'Extra (JSON)'**
  String get serverEditorExtra;

  /// No description provided for @serverEditorAuthority.
  ///
  /// In en, this message translates to:
  /// **'Authority'**
  String get serverEditorAuthority;

  /// No description provided for @serverEditorSeed.
  ///
  /// In en, this message translates to:
  /// **'Seed'**
  String get serverEditorSeed;

  /// No description provided for @serverEditorHttpMethod.
  ///
  /// In en, this message translates to:
  /// **'HTTP method'**
  String get serverEditorHttpMethod;

  /// No description provided for @serverEditorIssueVision.
  ///
  /// In en, this message translates to:
  /// **'Vision only works on TCP with TLS or REALITY.'**
  String get serverEditorIssueVision;

  /// No description provided for @serverEditorIssueFlow.
  ///
  /// In en, this message translates to:
  /// **'The core does not know this flow and will refuse the whole config.'**
  String get serverEditorIssueFlow;

  /// No description provided for @serverEditorIssueRealityTransport.
  ///
  /// In en, this message translates to:
  /// **'REALITY does not run over this transport.'**
  String get serverEditorIssueRealityTransport;

  /// No description provided for @serverEditorIssueRealityKey.
  ///
  /// In en, this message translates to:
  /// **'REALITY needs the server public key.'**
  String get serverEditorIssueRealityKey;

  /// No description provided for @serverEditorIssueEncryption.
  ///
  /// In en, this message translates to:
  /// **'Encryption must be none or an mlkem768x25519plus key.'**
  String get serverEditorIssueEncryption;

  /// No description provided for @serverEditorIssueNoSecurity.
  ///
  /// In en, this message translates to:
  /// **'Without TLS, REALITY or Encryption the core only allows private addresses.'**
  String get serverEditorIssueNoSecurity;

  /// No description provided for @serverEditorTransportType.
  ///
  /// In en, this message translates to:
  /// **'Type'**
  String get serverEditorTransportType;

  /// No description provided for @serverEditorPath.
  ///
  /// In en, this message translates to:
  /// **'Path'**
  String get serverEditorPath;

  /// No description provided for @serverEditorServiceName.
  ///
  /// In en, this message translates to:
  /// **'gRPC service name'**
  String get serverEditorServiceName;

  /// No description provided for @serverEditorMode.
  ///
  /// In en, this message translates to:
  /// **'Mode'**
  String get serverEditorMode;

  /// No description provided for @serverEditorHeaderType.
  ///
  /// In en, this message translates to:
  /// **'Header type'**
  String get serverEditorHeaderType;

  /// No description provided for @serverEditorAuth.
  ///
  /// In en, this message translates to:
  /// **'Auth password'**
  String get serverEditorAuth;

  /// No description provided for @serverEditorObfs.
  ///
  /// In en, this message translates to:
  /// **'Obfuscation (obfs)'**
  String get serverEditorObfs;

  /// No description provided for @serverEditorObfsPassword.
  ///
  /// In en, this message translates to:
  /// **'Obfuscation password'**
  String get serverEditorObfsPassword;

  /// No description provided for @serverEditorUp.
  ///
  /// In en, this message translates to:
  /// **'Upload, Mbps'**
  String get serverEditorUp;

  /// No description provided for @serverEditorDown.
  ///
  /// In en, this message translates to:
  /// **'Download, Mbps'**
  String get serverEditorDown;

  /// No description provided for @serverEditorMport.
  ///
  /// In en, this message translates to:
  /// **'Port hopping (mport)'**
  String get serverEditorMport;

  /// No description provided for @serverEditorHopInterval.
  ///
  /// In en, this message translates to:
  /// **'Hop interval, s'**
  String get serverEditorHopInterval;

  /// No description provided for @serverEditorPinSha256.
  ///
  /// In en, this message translates to:
  /// **'Certificate pinning (SHA-256)'**
  String get serverEditorPinSha256;

  /// No description provided for @serverEditorRawConfig.
  ///
  /// In en, this message translates to:
  /// **'Raw config'**
  String get serverEditorRawConfig;

  /// No description provided for @serverEditorSearchHint.
  ///
  /// In en, this message translates to:
  /// **'Find line…'**
  String get serverEditorSearchHint;

  /// No description provided for @serverEditorSearchPrev.
  ///
  /// In en, this message translates to:
  /// **'Previous match'**
  String get serverEditorSearchPrev;

  /// No description provided for @serverEditorSearchNext.
  ///
  /// In en, this message translates to:
  /// **'Next match'**
  String get serverEditorSearchNext;

  /// No description provided for @serverEditorRawOnlyNote.
  ///
  /// In en, this message translates to:
  /// **'This format is edited as raw text'**
  String get serverEditorRawOnlyNote;

  /// No description provided for @serverEditorSubscriptionNote.
  ///
  /// In en, this message translates to:
  /// **'This server comes from a subscription: your edits are kept when it refreshes.'**
  String get serverEditorSubscriptionNote;

  /// No description provided for @serverEditorOverriddenNote.
  ///
  /// In en, this message translates to:
  /// **'Config edited manually, so subscription updates no longer replace it.'**
  String get serverEditorOverriddenNote;

  /// No description provided for @serverEditorRevert.
  ///
  /// In en, this message translates to:
  /// **'Restore subscription config'**
  String get serverEditorRevert;

  /// No description provided for @serverEditorSaved.
  ///
  /// In en, this message translates to:
  /// **'Configuration saved'**
  String get serverEditorSaved;

  /// No description provided for @serverEditorReconnecting.
  ///
  /// In en, this message translates to:
  /// **'Configuration saved, reconnecting…'**
  String get serverEditorReconnecting;

  /// No description provided for @serverEditorInvalidPort.
  ///
  /// In en, this message translates to:
  /// **'Invalid port'**
  String get serverEditorInvalidPort;

  /// No description provided for @serverEditorServerMissing.
  ///
  /// In en, this message translates to:
  /// **'Server no longer exists'**
  String get serverEditorServerMissing;

  /// No description provided for @appearanceTabGeneral.
  ///
  /// In en, this message translates to:
  /// **'General'**
  String get appearanceTabGeneral;

  /// No description provided for @appearanceTabThemes.
  ///
  /// In en, this message translates to:
  /// **'Themes'**
  String get appearanceTabThemes;

  /// No description provided for @appearanceAmoled.
  ///
  /// In en, this message translates to:
  /// **'Pure black (AMOLED)'**
  String get appearanceAmoled;

  /// No description provided for @appearanceAmoledNeedsDark.
  ///
  /// In en, this message translates to:
  /// **'Available with the dark theme on'**
  String get appearanceAmoledNeedsDark;

  /// No description provided for @appearanceHalloween.
  ///
  /// In en, this message translates to:
  /// **'Show holiday decorations'**
  String get appearanceHalloween;

  /// No description provided for @appearanceHalloweenUntil.
  ///
  /// In en, this message translates to:
  /// **'Until November 2'**
  String get appearanceHalloweenUntil;

  /// No description provided for @appearanceHaptics.
  ///
  /// In en, this message translates to:
  /// **'Vibration'**
  String get appearanceHaptics;

  /// No description provided for @appearanceShowTraffic.
  ///
  /// In en, this message translates to:
  /// **'Traffic speed and volume'**
  String get appearanceShowTraffic;

  /// No description provided for @appearanceShowTime.
  ///
  /// In en, this message translates to:
  /// **'Connection time'**
  String get appearanceShowTime;

  /// No description provided for @appearanceShowTrafficSplit.
  ///
  /// In en, this message translates to:
  /// **'VPN and direct traffic separately'**
  String get appearanceShowTrafficSplit;

  /// No description provided for @appearanceWaveLatencyColor.
  ///
  /// In en, this message translates to:
  /// **'Wave colour by ping'**
  String get appearanceWaveLatencyColor;

  /// No description provided for @appearanceFontTitle.
  ///
  /// In en, this message translates to:
  /// **'Font'**
  String get appearanceFontTitle;

  /// No description provided for @appearanceFontSystem.
  ///
  /// In en, this message translates to:
  /// **'System'**
  String get appearanceFontSystem;

  /// No description provided for @settingsResetConfirmTitle.
  ///
  /// In en, this message translates to:
  /// **'Reset settings?'**
  String get settingsResetConfirmTitle;

  /// No description provided for @settingsResetConfirmAction.
  ///
  /// In en, this message translates to:
  /// **'Reset'**
  String get settingsResetConfirmAction;

  /// No description provided for @settingsXrayResetConfirm.
  ///
  /// In en, this message translates to:
  /// **'This restores the default Xray core, TUN and local port settings. This can\'t be undone.'**
  String get settingsXrayResetConfirm;

  /// No description provided for @settingsPermissionsTitle.
  ///
  /// In en, this message translates to:
  /// **'Permissions'**
  String get settingsPermissionsTitle;

  /// No description provided for @settingsPermissionsSubtitle.
  ///
  /// In en, this message translates to:
  /// **'App permissions you can review and revoke'**
  String get settingsPermissionsSubtitle;

  /// No description provided for @settingsPermNotifTitle.
  ///
  /// In en, this message translates to:
  /// **'Notifications'**
  String get settingsPermNotifTitle;

  /// No description provided for @settingsPermNotifDesc.
  ///
  /// In en, this message translates to:
  /// **'VPN status bar and subscription-update alerts'**
  String get settingsPermNotifDesc;

  /// No description provided for @settingsPermBatteryTitle.
  ///
  /// In en, this message translates to:
  /// **'Unrestricted background work'**
  String get settingsPermBatteryTitle;

  /// No description provided for @settingsPermBatteryDesc.
  ///
  /// In en, this message translates to:
  /// **'Without it the system can block starting the VPN from the tile'**
  String get settingsPermBatteryDesc;

  /// No description provided for @settingsPermAutostartTitle.
  ///
  /// In en, this message translates to:
  /// **'Autostart'**
  String get settingsPermAutostartTitle;

  /// No description provided for @settingsPermAutostartDesc.
  ///
  /// In en, this message translates to:
  /// **'Firmware setting: without it the VPN may not start from the tile and may shut down in the background'**
  String get settingsPermAutostartDesc;

  /// No description provided for @settingsPermAutostartHint.
  ///
  /// In en, this message translates to:
  /// **'Find auto-launch and background activity (usually under Battery) and allow them'**
  String get settingsPermAutostartHint;

  /// No description provided for @settingsPermStatusGranted.
  ///
  /// In en, this message translates to:
  /// **'Granted'**
  String get settingsPermStatusGranted;

  /// No description provided for @settingsPermStatusDenied.
  ///
  /// In en, this message translates to:
  /// **'Denied'**
  String get settingsPermStatusDenied;

  /// No description provided for @settingsPermCameraTitle.
  ///
  /// In en, this message translates to:
  /// **'Camera'**
  String get settingsPermCameraTitle;

  /// No description provided for @settingsPermCameraDesc.
  ///
  /// In en, this message translates to:
  /// **'Scan config QR codes'**
  String get settingsPermCameraDesc;

  /// No description provided for @settingsPermInstallTitle.
  ///
  /// In en, this message translates to:
  /// **'Install apps'**
  String get settingsPermInstallTitle;

  /// No description provided for @settingsPermInstallDesc.
  ///
  /// In en, this message translates to:
  /// **'Install app updates'**
  String get settingsPermInstallDesc;

  /// No description provided for @settingsPermOpenAppSettings.
  ///
  /// In en, this message translates to:
  /// **'Open app settings'**
  String get settingsPermOpenAppSettings;

  /// No description provided for @settingsPermRevokeHint.
  ///
  /// In en, this message translates to:
  /// **'Revoke any permission in the system app settings.'**
  String get settingsPermRevokeHint;

  /// No description provided for @settingsPermTunHeader.
  ///
  /// In en, this message translates to:
  /// **'TUN mode (Linux)'**
  String get settingsPermTunHeader;

  /// No description provided for @settingsPermTunHeaderMacos.
  ///
  /// In en, this message translates to:
  /// **'TUN mode (macOS)'**
  String get settingsPermTunHeaderMacos;

  /// No description provided for @settingsPermTunPasswordlessTitle.
  ///
  /// In en, this message translates to:
  /// **'Passwordless TUN'**
  String get settingsPermTunPasswordlessTitle;

  /// No description provided for @settingsPermTunDisabled.
  ///
  /// In en, this message translates to:
  /// **'Passwordless TUN disabled'**
  String get settingsPermTunDisabled;

  /// No description provided for @appearanceNotifSectionTitle.
  ///
  /// In en, this message translates to:
  /// **'Notifications'**
  String get appearanceNotifSectionTitle;

  /// No description provided for @appearanceNotifSpeedTitle.
  ///
  /// In en, this message translates to:
  /// **'Connection speed in notification'**
  String get appearanceNotifSpeedTitle;

  /// No description provided for @appearanceNotifUptimeTitle.
  ///
  /// In en, this message translates to:
  /// **'Connection time in notification'**
  String get appearanceNotifUptimeTitle;

  /// No description provided for @appearanceNotifSubUpdatesTitle.
  ///
  /// In en, this message translates to:
  /// **'Subscription update notifications'**
  String get appearanceNotifSubUpdatesTitle;

  /// No description provided for @tunRememberInstalled.
  ///
  /// In en, this message translates to:
  /// **'Passwordless TUN enabled'**
  String get tunRememberInstalled;

  /// No description provided for @tunRememberFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not change TUN authorization'**
  String get tunRememberFailed;

  /// No description provided for @settingsRoutingPresetRefilterTitle.
  ///
  /// In en, this message translates to:
  /// **'Blocked in Russia (Re-filter)'**
  String get settingsRoutingPresetRefilterTitle;

  /// No description provided for @settingsRoutingPresetWhitelistTitle.
  ///
  /// In en, this message translates to:
  /// **'Russian mobile whitelists'**
  String get settingsRoutingPresetWhitelistTitle;

  /// No description provided for @settingsRoutingGeoUnknownTitle.
  ///
  /// In en, this message translates to:
  /// **'Missing from the geo databases, will be ignored'**
  String get settingsRoutingGeoUnknownTitle;

  /// No description provided for @settingsRoutingGeoPickerTooltip.
  ///
  /// In en, this message translates to:
  /// **'Insert a geo code'**
  String get settingsRoutingGeoPickerTooltip;

  /// No description provided for @settingsRoutingGeoPickerTitle.
  ///
  /// In en, this message translates to:
  /// **'Geo codes in the bundled databases'**
  String get settingsRoutingGeoPickerTitle;

  /// No description provided for @settingsRoutingGeoPickerSearchHint.
  ///
  /// In en, this message translates to:
  /// **'Search, e.g. telegram'**
  String get settingsRoutingGeoPickerSearchHint;

  /// No description provided for @settingsRoutingGeoPickerEmpty.
  ///
  /// In en, this message translates to:
  /// **'No codes match'**
  String get settingsRoutingGeoPickerEmpty;

  /// No description provided for @settingsRoutingGeoPickerGeosite.
  ///
  /// In en, this message translates to:
  /// **'Domains (geosite)'**
  String get settingsRoutingGeoPickerGeosite;

  /// No description provided for @settingsRoutingGeoPickerGeoip.
  ///
  /// In en, this message translates to:
  /// **'IP ranges (geoip)'**
  String get settingsRoutingGeoPickerGeoip;

  /// No description provided for @settingsConnectionsTitle.
  ///
  /// In en, this message translates to:
  /// **'Connections'**
  String get settingsConnectionsTitle;

  /// No description provided for @connectionsEmpty.
  ///
  /// In en, this message translates to:
  /// **'No connections captured yet.'**
  String get connectionsEmpty;

  /// No description provided for @connectionsUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Connection list is unavailable.'**
  String get connectionsUnavailable;

  /// No description provided for @connectionsFilterHint.
  ///
  /// In en, this message translates to:
  /// **'Filter by domain, IP, process or rule'**
  String get connectionsFilterHint;

  /// No description provided for @connectionsCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{no connections} =1{1 connection} other{{count} connections}}'**
  String connectionsCount(int count);

  /// No description provided for @connectionsPause.
  ///
  /// In en, this message translates to:
  /// **'Pause updates'**
  String get connectionsPause;

  /// No description provided for @connectionsResume.
  ///
  /// In en, this message translates to:
  /// **'Resume updates'**
  String get connectionsResume;

  /// No description provided for @connectionsPaused.
  ///
  /// In en, this message translates to:
  /// **'Paused'**
  String get connectionsPaused;

  /// No description provided for @connectionsSourceApi.
  ///
  /// In en, this message translates to:
  /// **'live from core'**
  String get connectionsSourceApi;

  /// No description provided for @connectionsSourceLog.
  ///
  /// In en, this message translates to:
  /// **'from core log'**
  String get connectionsSourceLog;

  /// No description provided for @connectionsSourceUnavailable.
  ///
  /// In en, this message translates to:
  /// **'no source'**
  String get connectionsSourceUnavailable;

  /// No description provided for @connectionsRuleHint.
  ///
  /// In en, this message translates to:
  /// **'The core logs domains and the matched rule only at log level Info.'**
  String get connectionsRuleHint;

  /// No description provided for @connectionsRuleHintAction.
  ///
  /// In en, this message translates to:
  /// **'Set Info'**
  String get connectionsRuleHintAction;

  /// No description provided for @connectionsRuleHintApplied.
  ///
  /// In en, this message translates to:
  /// **'Core log level set to Info, reconnect to apply'**
  String get connectionsRuleHintApplied;

  /// No description provided for @connectionsRuleDefault.
  ///
  /// In en, this message translates to:
  /// **'no rule (default action)'**
  String get connectionsRuleDefault;

  /// No description provided for @connectionsRuleViaCore.
  ///
  /// In en, this message translates to:
  /// **'decided inside the core (needs Info logs)'**
  String get connectionsRuleViaCore;

  /// No description provided for @connectionsRuleViaCoreUnseen.
  ///
  /// In en, this message translates to:
  /// **'the core decides, its decision is not in the log'**
  String get connectionsRuleViaCoreUnseen;

  /// No description provided for @connectionsVerdictCore.
  ///
  /// In en, this message translates to:
  /// **'CORE'**
  String get connectionsVerdictCore;

  /// No description provided for @connectionsVerdictProxy.
  ///
  /// In en, this message translates to:
  /// **'PROXY'**
  String get connectionsVerdictProxy;

  /// No description provided for @connectionsVerdictDirect.
  ///
  /// In en, this message translates to:
  /// **'DIRECT'**
  String get connectionsVerdictDirect;

  /// No description provided for @connectionsVerdictBlock.
  ///
  /// In en, this message translates to:
  /// **'BLOCKED'**
  String get connectionsVerdictBlock;

  /// No description provided for @connectionsClosed.
  ///
  /// In en, this message translates to:
  /// **'closed'**
  String get connectionsClosed;

  /// No description provided for @connectionsAppNamesHint.
  ///
  /// In en, this message translates to:
  /// **'App names come from the system, and it knows only live connections, so closed ones stay unnamed.'**
  String get connectionsAppNamesHint;

  /// No description provided for @connectionsSplitTunnelNote.
  ///
  /// In en, this message translates to:
  /// **'Apps kept out of the tunnel are not listed here: Android routes them past it. A row with the outside-vpn rule means such an app pushed a connection into the tunnel itself and the core refused it.'**
  String get connectionsSplitTunnelNote;

  /// No description provided for @connectionsDetailsIp.
  ///
  /// In en, this message translates to:
  /// **'IP'**
  String get connectionsDetailsIp;

  /// No description provided for @connectionsDetailsApp.
  ///
  /// In en, this message translates to:
  /// **'app'**
  String get connectionsDetailsApp;

  /// No description provided for @connectionsDetailsRule.
  ///
  /// In en, this message translates to:
  /// **'rule'**
  String get connectionsDetailsRule;

  /// No description provided for @connectionsDetailsExit.
  ///
  /// In en, this message translates to:
  /// **'exit'**
  String get connectionsDetailsExit;

  /// No description provided for @connectionsDetailsInbound.
  ///
  /// In en, this message translates to:
  /// **'inbound'**
  String get connectionsDetailsInbound;

  /// No description provided for @connectionsDetailsSource.
  ///
  /// In en, this message translates to:
  /// **'source'**
  String get connectionsDetailsSource;

  /// No description provided for @connectionsDetailsStarted.
  ///
  /// In en, this message translates to:
  /// **'started'**
  String get connectionsDetailsStarted;

  /// No description provided for @connectionsDetailsFirst.
  ///
  /// In en, this message translates to:
  /// **'first'**
  String get connectionsDetailsFirst;

  /// No description provided for @connectionsDetailsTraffic.
  ///
  /// In en, this message translates to:
  /// **'traffic'**
  String get connectionsDetailsTraffic;

  /// No description provided for @connectionsDetailsOpenFor.
  ///
  /// In en, this message translates to:
  /// **'open for {time}'**
  String connectionsDetailsOpenFor(String time);

  /// No description provided for @connectionsDetailsRouteNamed.
  ///
  /// In en, this message translates to:
  /// **'route \"{name}\"'**
  String connectionsDetailsRouteNamed(String name);

  /// No description provided for @connectionsDetailsRouteFinal.
  ///
  /// In en, this message translates to:
  /// **'no route matched'**
  String get connectionsDetailsRouteFinal;

  /// No description provided for @connectionsDetailsExitActive.
  ///
  /// In en, this message translates to:
  /// **'{protocol}, the server the app is connected to'**
  String connectionsDetailsExitActive(String protocol);

  /// No description provided for @connectionsDetailsExitRoute.
  ///
  /// In en, this message translates to:
  /// **'{protocol}, the server of the route'**
  String connectionsDetailsExitRoute(String protocol);

  /// No description provided for @connectionsDetailsExitDirect.
  ///
  /// In en, this message translates to:
  /// **'bypassing the VPN, from this device\'s own address'**
  String get connectionsDetailsExitDirect;

  /// No description provided for @connectionsDetailsExitBlock.
  ///
  /// In en, this message translates to:
  /// **'the connection is dropped'**
  String get connectionsDetailsExitBlock;

  /// No description provided for @connectionsDetailsCopy.
  ///
  /// In en, this message translates to:
  /// **'Copy'**
  String get connectionsDetailsCopy;

  /// No description provided for @connectionsDetailsMembers.
  ///
  /// In en, this message translates to:
  /// **'Connections: {count}'**
  String connectionsDetailsMembers(int count);

  /// No description provided for @connectionsDetailsMore.
  ///
  /// In en, this message translates to:
  /// **'{count} more'**
  String connectionsDetailsMore(int count);

  /// No description provided for @connectionsDetailsOpen.
  ///
  /// In en, this message translates to:
  /// **'open'**
  String get connectionsDetailsOpen;

  /// No description provided for @connectionsDetailsLists.
  ///
  /// In en, this message translates to:
  /// **'In the ready-made lists'**
  String get connectionsDetailsLists;

  /// No description provided for @connectionsDetailsListRouteOn.
  ///
  /// In en, this message translates to:
  /// **'route on'**
  String get connectionsDetailsListRouteOn;

  /// No description provided for @connectionsDetailsListUnknown.
  ///
  /// In en, this message translates to:
  /// **'not in the base'**
  String get connectionsDetailsListUnknown;

  /// No description provided for @subscriptionsExpiredOn.
  ///
  /// In en, this message translates to:
  /// **'Subscription expired {when}'**
  String subscriptionsExpiredOn(String when);

  /// No description provided for @subscriptionsExpiredHint.
  ///
  /// In en, this message translates to:
  /// **'The provider no longer updates the server list. Renew the subscription to keep it working.'**
  String get subscriptionsExpiredHint;

  /// No description provided for @subscriptionsExpiringNotifTitle.
  ///
  /// In en, this message translates to:
  /// **'Subscription ends soon'**
  String get subscriptionsExpiringNotifTitle;

  /// No description provided for @subscriptionsExpiringNotifBody.
  ///
  /// In en, this message translates to:
  /// **'\"{name}\" ends on {date}. Renew it to keep the servers working.'**
  String subscriptionsExpiringNotifBody(String name, String date);

  /// No description provided for @subscriptionsExpiredNotifTitle.
  ///
  /// In en, this message translates to:
  /// **'Subscription expired'**
  String get subscriptionsExpiredNotifTitle;

  /// No description provided for @subscriptionsExpiredNotifBody.
  ///
  /// In en, this message translates to:
  /// **'\"{name}\" expired on {date}. The provider has stopped updating the server list. Renew it to keep the servers working.'**
  String subscriptionsExpiredNotifBody(String name, String date);

  /// No description provided for @chainTitle.
  ///
  /// In en, this message translates to:
  /// **'Proxy chain'**
  String get chainTitle;

  /// No description provided for @chainNew.
  ///
  /// In en, this message translates to:
  /// **'New chain'**
  String get chainNew;

  /// No description provided for @chainCreate.
  ///
  /// In en, this message translates to:
  /// **'Build a chain'**
  String get chainCreate;

  /// No description provided for @chainCreateDesc.
  ///
  /// In en, this message translates to:
  /// **'Send traffic through several servers in a row'**
  String get chainCreateDesc;

  /// No description provided for @chainGroupTitle.
  ///
  /// In en, this message translates to:
  /// **'Chains'**
  String get chainGroupTitle;

  /// No description provided for @chainNameLabel.
  ///
  /// In en, this message translates to:
  /// **'Chain name'**
  String get chainNameLabel;

  /// No description provided for @chainNameHint.
  ///
  /// In en, this message translates to:
  /// **'Leave empty to name it by the route'**
  String get chainNameHint;

  /// No description provided for @chainHint.
  ///
  /// In en, this message translates to:
  /// **'Traffic goes top to bottom. The first node is the one this device connects to; the last one is the address sites see.'**
  String get chainHint;

  /// No description provided for @chainDeviceNode.
  ///
  /// In en, this message translates to:
  /// **'This device'**
  String get chainDeviceNode;

  /// No description provided for @chainInternetNode.
  ///
  /// In en, this message translates to:
  /// **'Internet'**
  String get chainInternetNode;

  /// No description provided for @chainAddNode.
  ///
  /// In en, this message translates to:
  /// **'Add node'**
  String get chainAddNode;

  /// No description provided for @chainRemoveNode.
  ///
  /// In en, this message translates to:
  /// **'Remove node'**
  String get chainRemoveNode;

  /// No description provided for @chainExitNodeHint.
  ///
  /// In en, this message translates to:
  /// **'Exit node, sites see this address'**
  String get chainExitNodeHint;

  /// No description provided for @chainNodeMissing.
  ///
  /// In en, this message translates to:
  /// **'Server is gone, using the saved copy'**
  String get chainNodeMissing;

  /// No description provided for @chainSave.
  ///
  /// In en, this message translates to:
  /// **'Save chain'**
  String get chainSave;

  /// No description provided for @chainNeedsTwoNodes.
  ///
  /// In en, this message translates to:
  /// **'A chain needs at least two nodes'**
  String get chainNeedsTwoNodes;

  /// No description provided for @chainPickNode.
  ///
  /// In en, this message translates to:
  /// **'Choose a server'**
  String get chainPickNode;

  /// No description provided for @chainPickSearch.
  ///
  /// In en, this message translates to:
  /// **'Search servers'**
  String get chainPickSearch;

  /// No description provided for @chainPickEmpty.
  ///
  /// In en, this message translates to:
  /// **'No servers here can be a chain node for {core}. Another core can be picked in About.'**
  String chainPickEmpty(String core);

  /// No description provided for @chainEdit.
  ///
  /// In en, this message translates to:
  /// **'Edit chain'**
  String get chainEdit;

  /// No description provided for @chainDelete.
  ///
  /// In en, this message translates to:
  /// **'Delete chain'**
  String get chainDelete;

  /// No description provided for @chainRouteLabel.
  ///
  /// In en, this message translates to:
  /// **'Route'**
  String get chainRouteLabel;

  /// No description provided for @chainMaxNodes.
  ///
  /// In en, this message translates to:
  /// **'A chain holds at most {max} nodes'**
  String chainMaxNodes(int max);

  /// No description provided for @chainDeleteConfirm.
  ///
  /// In en, this message translates to:
  /// **'Delete the chain \"{name}\"? The servers it uses stay in the list.'**
  String chainDeleteConfirm(String name);

  /// No description provided for @chainNodesCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{no nodes} =1{1 node} other{{count} nodes}}'**
  String chainNodesCount(int count);

  /// No description provided for @settingsInternalsTitle.
  ///
  /// In en, this message translates to:
  /// **'About'**
  String get settingsInternalsTitle;

  /// No description provided for @settingsInternalsSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Version, cores, geo databases and current session'**
  String get settingsInternalsSubtitle;

  /// No description provided for @aboutTelegramChat.
  ///
  /// In en, this message translates to:
  /// **'Telegram chat'**
  String get aboutTelegramChat;

  /// No description provided for @aboutDocs.
  ///
  /// In en, this message translates to:
  /// **'Documentation'**
  String get aboutDocs;

  /// No description provided for @settingsCoreXraySubtitle.
  ///
  /// In en, this message translates to:
  /// **'Default core. Runs links, chains and ready-made Xray configs.'**
  String get settingsCoreXraySubtitle;

  /// No description provided for @settingsCoreMihomoSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Clash-compatible core. Ready-made xray configs stay on Xray.'**
  String get settingsCoreMihomoSubtitle;

  /// No description provided for @settingsCoreHint.
  ///
  /// In en, this message translates to:
  /// **'Applies on the next connection, the running session is not restarted.'**
  String get settingsCoreHint;

  /// No description provided for @settingsProxyAuthTitle.
  ///
  /// In en, this message translates to:
  /// **'Proxy password'**
  String get settingsProxyAuthTitle;

  /// No description provided for @settingsProxyAuthSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Any app on the device can use the proxy'**
  String get settingsProxyAuthSubtitle;

  /// No description provided for @settingsProxyAuthUser.
  ///
  /// In en, this message translates to:
  /// **'Username'**
  String get settingsProxyAuthUser;

  /// No description provided for @settingsProxyAuthPass.
  ///
  /// In en, this message translates to:
  /// **'Password'**
  String get settingsProxyAuthPass;

  /// No description provided for @settingsTunnelModeSection.
  ///
  /// In en, this message translates to:
  /// **'Connection mode'**
  String get settingsTunnelModeSection;

  /// No description provided for @settingsTunnelModeVpn.
  ///
  /// In en, this message translates to:
  /// **'VPN'**
  String get settingsTunnelModeVpn;

  /// No description provided for @settingsTunnelModeVpnSubtitle.
  ///
  /// In en, this message translates to:
  /// **'All device traffic goes through the tunnel'**
  String get settingsTunnelModeVpnSubtitle;

  /// No description provided for @settingsTunnelModeProxy.
  ///
  /// In en, this message translates to:
  /// **'Proxy'**
  String get settingsTunnelModeProxy;

  /// No description provided for @settingsTunnelModeProxySubtitle.
  ///
  /// In en, this message translates to:
  /// **'Local proxy only, no system VPN'**
  String get settingsTunnelModeProxySubtitle;

  /// No description provided for @settingsCoreSkipClash.
  ///
  /// In en, this message translates to:
  /// **'The active server is a ready-made Clash config, and only mihomo can run it, no matter which core is selected.'**
  String get settingsCoreSkipClash;

  /// No description provided for @settingsCoreSkipClashTemplate.
  ///
  /// In en, this message translates to:
  /// **'The active server\'s subscription came with groups for mihomo: its servers run on mihomo whichever core is selected, until Ignore provider rules is on.'**
  String get settingsCoreSkipClashTemplate;

  /// No description provided for @settingsCoreSkipCustom.
  ///
  /// In en, this message translates to:
  /// **'The active server is a ready-made Xray JSON config, so it runs on libxray whatever core you pick. mihomo needs a subscription with plain links.'**
  String get settingsCoreSkipCustom;

  /// No description provided for @settingsCoreSkipChainXrayOnly.
  ///
  /// In en, this message translates to:
  /// **'The active server is a proxy chain with nodes mihomo cannot link, so it runs on Xray no matter which core is selected.'**
  String get settingsCoreSkipChainXrayOnly;

  /// No description provided for @settingsCoreSkipChainMihomoOnly.
  ///
  /// In en, this message translates to:
  /// **'The active server is a proxy chain with a node only mihomo can link, such as an AmneziaWG profile, so it runs on mihomo no matter which core is selected.'**
  String get settingsCoreSkipChainMihomoOnly;

  /// No description provided for @settingsCoreSkipAwg.
  ///
  /// In en, this message translates to:
  /// **'The active server is an AmneziaWG profile, and it runs on mihomo no matter which core is selected.'**
  String get settingsCoreSkipAwg;

  /// No description provided for @settingsCoreSkipPlatform.
  ///
  /// In en, this message translates to:
  /// **'The mihomo core is not bundled for this platform, so the connection runs on the Xray core instead.'**
  String get settingsCoreSkipPlatform;

  /// No description provided for @settingsCoreSkipLinkXrayOnly.
  ///
  /// In en, this message translates to:
  /// **'The active server\'s link uses a transport mihomo has no fields for in this protocol, so it runs on Xray no matter which core is selected.'**
  String get settingsCoreSkipLinkXrayOnly;

  /// No description provided for @settingsCoreSkipLinkMihomoOnly.
  ///
  /// In en, this message translates to:
  /// **'The active server\'s link uses a transport Xray 26 removed, so it runs on mihomo no matter which core is selected.'**
  String get settingsCoreSkipLinkMihomoOnly;

  /// No description provided for @settingsInternalsCores.
  ///
  /// In en, this message translates to:
  /// **'Cores'**
  String get settingsInternalsCores;

  /// No description provided for @settingsInternalsGeo.
  ///
  /// In en, this message translates to:
  /// **'Geo databases'**
  String get settingsInternalsGeo;

  /// No description provided for @settingsInternalsSession.
  ///
  /// In en, this message translates to:
  /// **'Current session'**
  String get settingsInternalsSession;

  /// No description provided for @settingsInternalsExits.
  ///
  /// In en, this message translates to:
  /// **'Why the app was closed'**
  String get settingsInternalsExits;

  /// No description provided for @settingsInternalsExitsHint.
  ///
  /// In en, this message translates to:
  /// **'The system keeps these records itself. If the VPN turned off in the background, copy them with the button at the top and send them.'**
  String get settingsInternalsExitsHint;

  /// No description provided for @settingsInternalsExitSystem.
  ///
  /// In en, this message translates to:
  /// **'Stopped by the system or firmware'**
  String get settingsInternalsExitSystem;

  /// No description provided for @settingsInternalsExitMemory.
  ///
  /// In en, this message translates to:
  /// **'The system ran out of memory'**
  String get settingsInternalsExitMemory;

  /// No description provided for @settingsInternalsExitCrash.
  ///
  /// In en, this message translates to:
  /// **'The app crashed'**
  String get settingsInternalsExitCrash;

  /// No description provided for @settingsInternalsExitUser.
  ///
  /// In en, this message translates to:
  /// **'Closed manually'**
  String get settingsInternalsExitUser;

  /// No description provided for @settingsInternalsExitUserOrUpdate.
  ///
  /// In en, this message translates to:
  /// **'Closed manually or by an update'**
  String get settingsInternalsExitUserOrUpdate;

  /// No description provided for @settingsInternalsExitUpdate.
  ///
  /// In en, this message translates to:
  /// **'App update or permission change'**
  String get settingsInternalsExitUpdate;

  /// No description provided for @settingsInternalsExitSelf.
  ///
  /// In en, this message translates to:
  /// **'The app exited on its own'**
  String get settingsInternalsExitSelf;

  /// No description provided for @settingsInternalsExitVpnOn.
  ///
  /// In en, this message translates to:
  /// **'VPN was on'**
  String get settingsInternalsExitVpnOn;

  /// No description provided for @appLogTitle.
  ///
  /// In en, this message translates to:
  /// **'App log'**
  String get appLogTitle;

  /// No description provided for @appLogSubtitle.
  ///
  /// In en, this message translates to:
  /// **'What happened and what failed, by part of the app'**
  String get appLogSubtitle;

  /// No description provided for @appLogSourceApp.
  ///
  /// In en, this message translates to:
  /// **'App'**
  String get appLogSourceApp;

  /// No description provided for @appLogSourceAppDesc.
  ///
  /// In en, this message translates to:
  /// **'Interface, subscriptions, connecting'**
  String get appLogSourceAppDesc;

  /// No description provided for @appLogSourceNative.
  ///
  /// In en, this message translates to:
  /// **'Native part'**
  String get appLogSourceNative;

  /// No description provided for @appLogSourceNativeDesc.
  ///
  /// In en, this message translates to:
  /// **'VPN service, Quick Settings tile, connect window'**
  String get appLogSourceNativeDesc;

  /// No description provided for @appLogSourceExitsDesc.
  ///
  /// In en, this message translates to:
  /// **'System records: when and why the app was closed'**
  String get appLogSourceExitsDesc;

  /// No description provided for @appLogProblems.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{No problems} =1{1 problem} other{{count} problems}}'**
  String appLogProblems(int count);

  /// No description provided for @appLogOnlyProblems.
  ///
  /// In en, this message translates to:
  /// **'Problems only'**
  String get appLogOnlyProblems;

  /// No description provided for @appLogEmpty.
  ///
  /// In en, this message translates to:
  /// **'Nothing here yet'**
  String get appLogEmpty;

  /// No description provided for @appLogCopyAll.
  ///
  /// In en, this message translates to:
  /// **'Copy the whole log'**
  String get appLogCopyAll;

  /// No description provided for @appLogShareFile.
  ///
  /// In en, this message translates to:
  /// **'Send the log as a file'**
  String get appLogShareFile;

  /// No description provided for @settingsInternalsBuild.
  ///
  /// In en, this message translates to:
  /// **'App and device'**
  String get settingsInternalsBuild;

  /// No description provided for @settingsInternalsCopyAll.
  ///
  /// In en, this message translates to:
  /// **'Copy report'**
  String get settingsInternalsCopyAll;

  /// No description provided for @settingsInternalsCopied.
  ///
  /// In en, this message translates to:
  /// **'Report copied to clipboard'**
  String get settingsInternalsCopied;

  /// No description provided for @settingsInternalsNoCores.
  ///
  /// In en, this message translates to:
  /// **'No cores are bundled for this platform'**
  String get settingsInternalsNoCores;

  /// No description provided for @settingsInternalsCoreMissing.
  ///
  /// In en, this message translates to:
  /// **'not found'**
  String get settingsInternalsCoreMissing;

  /// No description provided for @settingsInternalsVersionFromEngines.
  ///
  /// In en, this message translates to:
  /// **'built from source'**
  String get settingsInternalsVersionFromEngines;

  /// No description provided for @settingsInternalsRoleCore.
  ///
  /// In en, this message translates to:
  /// **'Proxy engine and TUN'**
  String get settingsInternalsRoleCore;

  /// No description provided for @settingsInternalsRoleProxy.
  ///
  /// In en, this message translates to:
  /// **'Proxy engine'**
  String get settingsInternalsRoleProxy;

  /// No description provided for @settingsInternalsRoleTun.
  ///
  /// In en, this message translates to:
  /// **'TUN device'**
  String get settingsInternalsRoleTun;

  /// No description provided for @settingsInternalsGeoCodes.
  ///
  /// In en, this message translates to:
  /// **'codes: {count}'**
  String settingsInternalsGeoCodes(int count);

  /// No description provided for @settingsInternalsGeoTrimmed.
  ///
  /// In en, this message translates to:
  /// **'Country database is the trimmed one'**
  String get settingsInternalsGeoTrimmed;

  /// No description provided for @settingsInternalsGeoTrimmedHint.
  ///
  /// In en, this message translates to:
  /// **'Only the codes the app\'s own presets need; a rule with any other country is dropped.'**
  String get settingsInternalsGeoTrimmedHint;

  /// No description provided for @settingsInternalsGeoDownload.
  ///
  /// In en, this message translates to:
  /// **'Download the full database'**
  String get settingsInternalsGeoDownload;

  /// No description provided for @settingsInternalsGeoDownloadFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not download: {error}'**
  String settingsInternalsGeoDownloadFailed(String error);

  /// No description provided for @settingsInternalsStatus.
  ///
  /// In en, this message translates to:
  /// **'Status'**
  String get settingsInternalsStatus;

  /// No description provided for @settingsInternalsStatusError.
  ///
  /// In en, this message translates to:
  /// **'Error'**
  String get settingsInternalsStatusError;

  /// No description provided for @settingsInternalsEngine.
  ///
  /// In en, this message translates to:
  /// **'Engine'**
  String get settingsInternalsEngine;

  /// No description provided for @settingsInternalsMode.
  ///
  /// In en, this message translates to:
  /// **'Mode'**
  String get settingsInternalsMode;

  /// No description provided for @settingsInternalsPorts.
  ///
  /// In en, this message translates to:
  /// **'Local ports'**
  String get settingsInternalsPorts;

  /// No description provided for @settingsInternalsClashPort.
  ///
  /// In en, this message translates to:
  /// **'Clash API port'**
  String get settingsInternalsClashPort;

  /// No description provided for @settingsInternalsUptime.
  ///
  /// In en, this message translates to:
  /// **'Uptime'**
  String get settingsInternalsUptime;

  /// No description provided for @settingsInternalsCorePids.
  ///
  /// In en, this message translates to:
  /// **'Core processes'**
  String get settingsInternalsCorePids;

  /// No description provided for @settingsInternalsElevated.
  ///
  /// In en, this message translates to:
  /// **'Administrator'**
  String get settingsInternalsElevated;

  /// No description provided for @settingsInternalsYes.
  ///
  /// In en, this message translates to:
  /// **'yes'**
  String get settingsInternalsYes;

  /// No description provided for @settingsInternalsNo.
  ///
  /// In en, this message translates to:
  /// **'no'**
  String get settingsInternalsNo;

  /// No description provided for @settingsInternalsAppVersion.
  ///
  /// In en, this message translates to:
  /// **'App version'**
  String get settingsInternalsAppVersion;

  /// No description provided for @settingsInternalsPackage.
  ///
  /// In en, this message translates to:
  /// **'Package'**
  String get settingsInternalsPackage;

  /// No description provided for @settingsInternalsOs.
  ///
  /// In en, this message translates to:
  /// **'System'**
  String get settingsInternalsOs;

  /// No description provided for @settingsInternalsAbi.
  ///
  /// In en, this message translates to:
  /// **'Architecture'**
  String get settingsInternalsAbi;

  /// No description provided for @settingsInternalsDart.
  ///
  /// In en, this message translates to:
  /// **'Dart'**
  String get settingsInternalsDart;

  /// No description provided for @settingsInternalsBuildMode.
  ///
  /// In en, this message translates to:
  /// **'Build'**
  String get settingsInternalsBuildMode;

  /// No description provided for @settingsInternalsUnavailable.
  ///
  /// In en, this message translates to:
  /// **'—'**
  String get settingsInternalsUnavailable;

  /// No description provided for @appearanceCustomColorTitle.
  ///
  /// In en, this message translates to:
  /// **'Custom color'**
  String get appearanceCustomColorTitle;

  /// No description provided for @appearanceCustomColorSheetTitle.
  ///
  /// In en, this message translates to:
  /// **'Your color'**
  String get appearanceCustomColorSheetTitle;

  /// No description provided for @appearanceCustomColorHue.
  ///
  /// In en, this message translates to:
  /// **'Hue'**
  String get appearanceCustomColorHue;

  /// No description provided for @appearanceCustomColorSaturation.
  ///
  /// In en, this message translates to:
  /// **'Saturation'**
  String get appearanceCustomColorSaturation;

  /// No description provided for @appearanceCustomColorBrightness.
  ///
  /// In en, this message translates to:
  /// **'Brightness'**
  String get appearanceCustomColorBrightness;

  /// No description provided for @appearanceCustomColorHex.
  ///
  /// In en, this message translates to:
  /// **'HEX code'**
  String get appearanceCustomColorHex;

  /// No description provided for @appearanceCustomColorInvalid.
  ///
  /// In en, this message translates to:
  /// **'Six hex digits, for example 7B2CBF'**
  String get appearanceCustomColorInvalid;

  /// No description provided for @appearanceCustomColorApply.
  ///
  /// In en, this message translates to:
  /// **'Apply'**
  String get appearanceCustomColorApply;

  /// No description provided for @appearanceCustomColorVariant.
  ///
  /// In en, this message translates to:
  /// **'Palette'**
  String get appearanceCustomColorVariant;

  /// No description provided for @appearanceCustomColorVariantCalm.
  ///
  /// In en, this message translates to:
  /// **'Calm'**
  String get appearanceCustomColorVariantCalm;

  /// No description provided for @appearanceCustomColorVariantVibrant.
  ///
  /// In en, this message translates to:
  /// **'Vibrant'**
  String get appearanceCustomColorVariantVibrant;

  /// No description provided for @appearanceCustomColorVariantExact.
  ///
  /// In en, this message translates to:
  /// **'Exact'**
  String get appearanceCustomColorVariantExact;

  /// No description provided for @appearanceCustomColorVariantHint.
  ///
  /// In en, this message translates to:
  /// **'Saturation and brightness only tell on Exact: the other two pick them for you.'**
  String get appearanceCustomColorVariantHint;

  /// No description provided for @appearanceUiScaleTitle.
  ///
  /// In en, this message translates to:
  /// **'Interface size'**
  String get appearanceUiScaleTitle;

  /// No description provided for @appearanceUiScaleSubtitle.
  ///
  /// In en, this message translates to:
  /// **'The whole interface, on top of the system scale.'**
  String get appearanceUiScaleSubtitle;

  /// No description provided for @appearanceIconShapeTitle.
  ///
  /// In en, this message translates to:
  /// **'Icon shape'**
  String get appearanceIconShapeTitle;

  /// No description provided for @appearanceIconShapeCircle.
  ///
  /// In en, this message translates to:
  /// **'Circle'**
  String get appearanceIconShapeCircle;

  /// No description provided for @subscriptionCardThemeTitle.
  ///
  /// In en, this message translates to:
  /// **'Backdrop'**
  String get subscriptionCardThemeTitle;

  /// No description provided for @subscriptionCardThemeNone.
  ///
  /// In en, this message translates to:
  /// **'None'**
  String get subscriptionCardThemeNone;

  /// No description provided for @subscriptionCardThemeInServers.
  ///
  /// In en, this message translates to:
  /// **'Show in server list'**
  String get subscriptionCardThemeInServers;

  /// No description provided for @subscriptionCardLookTitle.
  ///
  /// In en, this message translates to:
  /// **'Card look'**
  String get subscriptionCardLookTitle;

  /// No description provided for @subscriptionCardVeilTitle.
  ///
  /// In en, this message translates to:
  /// **'Image dimming'**
  String get subscriptionCardVeilTitle;

  /// No description provided for @subscriptionCardVeilNone.
  ///
  /// In en, this message translates to:
  /// **'Off'**
  String get subscriptionCardVeilNone;

  /// No description provided for @subscriptionCardVeilLight.
  ///
  /// In en, this message translates to:
  /// **'Light'**
  String get subscriptionCardVeilLight;

  /// No description provided for @subscriptionCardVeilMedium.
  ///
  /// In en, this message translates to:
  /// **'Medium'**
  String get subscriptionCardVeilMedium;

  /// No description provided for @subscriptionCardVeilStrong.
  ///
  /// In en, this message translates to:
  /// **'Heavy'**
  String get subscriptionCardVeilStrong;

  /// No description provided for @subscriptionCardAutoSelect.
  ///
  /// In en, this message translates to:
  /// **'Auto button'**
  String get subscriptionCardAutoSelect;

  /// No description provided for @subscriptionCardAutoSelectHint.
  ///
  /// In en, this message translates to:
  /// **'The app picks and switches the server itself'**
  String get subscriptionCardAutoSelectHint;

  /// No description provided for @subscriptionCardContentTitle.
  ///
  /// In en, this message translates to:
  /// **'What to show'**
  String get subscriptionCardContentTitle;

  /// No description provided for @subscriptionCardPresetFull.
  ///
  /// In en, this message translates to:
  /// **'Full'**
  String get subscriptionCardPresetFull;

  /// No description provided for @subscriptionCardPresetCompact.
  ///
  /// In en, this message translates to:
  /// **'Compact'**
  String get subscriptionCardPresetCompact;

  /// No description provided for @subscriptionCardPresetMinimal.
  ///
  /// In en, this message translates to:
  /// **'Minimal'**
  String get subscriptionCardPresetMinimal;

  /// No description provided for @subscriptionCardPresetCustom.
  ///
  /// In en, this message translates to:
  /// **'Custom'**
  String get subscriptionCardPresetCustom;

  /// No description provided for @subscriptionCardElementAnnounce.
  ///
  /// In en, this message translates to:
  /// **'Provider announcement'**
  String get subscriptionCardElementAnnounce;

  /// No description provided for @subscriptionCardElementUsage.
  ///
  /// In en, this message translates to:
  /// **'Traffic'**
  String get subscriptionCardElementUsage;

  /// No description provided for @subscriptionCardElementMeta.
  ///
  /// In en, this message translates to:
  /// **'Expiry and last update'**
  String get subscriptionCardElementMeta;

  /// No description provided for @subscriptionCardElementActions.
  ///
  /// In en, this message translates to:
  /// **'Buttons'**
  String get subscriptionCardElementActions;

  /// No description provided for @subscriptionCardContentHint.
  ///
  /// In en, this message translates to:
  /// **'Warnings are always shown: expired subscription, insecure link, failed update.'**
  String get subscriptionCardContentHint;

  /// No description provided for @appearanceIconShapeSquare.
  ///
  /// In en, this message translates to:
  /// **'Square'**
  String get appearanceIconShapeSquare;

  /// No description provided for @appearanceIconShapeArch.
  ///
  /// In en, this message translates to:
  /// **'Arch'**
  String get appearanceIconShapeArch;

  /// No description provided for @appearanceSectionServers.
  ///
  /// In en, this message translates to:
  /// **'Server list'**
  String get appearanceSectionServers;

  /// No description provided for @appearanceSectionUnderButton.
  ///
  /// In en, this message translates to:
  /// **'Under the connect button'**
  String get appearanceSectionUnderButton;

  /// No description provided for @appearanceSectionConnectPanel.
  ///
  /// In en, this message translates to:
  /// **'Main screen'**
  String get appearanceSectionConnectPanel;

  /// No description provided for @appearanceConnectPanelLegacy.
  ///
  /// In en, this message translates to:
  /// **'Legacy'**
  String get appearanceConnectPanelLegacy;

  /// No description provided for @appearanceConnectPanelModern.
  ///
  /// In en, this message translates to:
  /// **'Modern'**
  String get appearanceConnectPanelModern;

  /// No description provided for @appearanceBarMainland.
  ///
  /// In en, this message translates to:
  /// **'Mainland'**
  String get appearanceBarMainland;

  /// No description provided for @appearanceBarIslands.
  ///
  /// In en, this message translates to:
  /// **'Islands'**
  String get appearanceBarIslands;

  /// No description provided for @appearancePartTop.
  ///
  /// In en, this message translates to:
  /// **'Top of the screen'**
  String get appearancePartTop;

  /// No description provided for @appearancePartBottom.
  ///
  /// In en, this message translates to:
  /// **'Bottom bar'**
  String get appearancePartBottom;

  /// No description provided for @appearanceSectionFeel.
  ///
  /// In en, this message translates to:
  /// **'Touch feedback'**
  String get appearanceSectionFeel;

  /// No description provided for @appearanceIconShapeClover.
  ///
  /// In en, this message translates to:
  /// **'Clover'**
  String get appearanceIconShapeClover;

  /// No description provided for @appearanceIconShapeCookie.
  ///
  /// In en, this message translates to:
  /// **'Cookie'**
  String get appearanceIconShapeCookie;

  /// No description provided for @appearanceIconShapeFlower.
  ///
  /// In en, this message translates to:
  /// **'Flower'**
  String get appearanceIconShapeFlower;

  /// No description provided for @appearanceIconShapeSlanted.
  ///
  /// In en, this message translates to:
  /// **'Slanted'**
  String get appearanceIconShapeSlanted;

  /// No description provided for @appearanceIconShapePill.
  ///
  /// In en, this message translates to:
  /// **'Pill'**
  String get appearanceIconShapePill;

  /// No description provided for @appearanceIconShapeGem.
  ///
  /// In en, this message translates to:
  /// **'Gem'**
  String get appearanceIconShapeGem;

  /// No description provided for @appearanceIconShapeSunny.
  ///
  /// In en, this message translates to:
  /// **'Sunny'**
  String get appearanceIconShapeSunny;

  /// No description provided for @appearanceIconShapePuffy.
  ///
  /// In en, this message translates to:
  /// **'Puffy'**
  String get appearanceIconShapePuffy;

  /// No description provided for @appearanceIconShapePebble.
  ///
  /// In en, this message translates to:
  /// **'Pebble'**
  String get appearanceIconShapePebble;

  /// No description provided for @cardImageRejectAspect.
  ///
  /// In en, this message translates to:
  /// **'This image is too tall for a card. Pick a wide one, roughly from 3:2 to 5:1.'**
  String get cardImageRejectAspect;

  /// No description provided for @cardImageRejectSmall.
  ///
  /// In en, this message translates to:
  /// **'Image is too small: at least {width} px wide.'**
  String cardImageRejectSmall(int width);

  /// No description provided for @cardImageRejectLarge.
  ///
  /// In en, this message translates to:
  /// **'Image is too large: at most {width} px wide.'**
  String cardImageRejectLarge(int width);

  /// No description provided for @cardImageRejectUnreadable.
  ///
  /// In en, this message translates to:
  /// **'Could not read this image.'**
  String get cardImageRejectUnreadable;

  /// No description provided for @backupTransferTitle.
  ///
  /// In en, this message translates to:
  /// **'To another device'**
  String get backupTransferTitle;

  /// No description provided for @backupTransferOpen.
  ///
  /// In en, this message translates to:
  /// **'Move to another device'**
  String get backupTransferOpen;

  /// No description provided for @backupTransferReceive.
  ///
  /// In en, this message translates to:
  /// **'Receive a backup'**
  String get backupTransferReceive;

  /// No description provided for @backupTransferReceiveHint.
  ///
  /// In en, this message translates to:
  /// **'From another device on this network'**
  String get backupTransferReceiveHint;

  /// No description provided for @backupTransferGive.
  ///
  /// In en, this message translates to:
  /// **'Send a backup'**
  String get backupTransferGive;

  /// No description provided for @backupTransferGiveHint.
  ///
  /// In en, this message translates to:
  /// **'To another device on this network'**
  String get backupTransferGiveHint;

  /// No description provided for @backupTransferScan.
  ///
  /// In en, this message translates to:
  /// **'Scan a code'**
  String get backupTransferScan;

  /// No description provided for @backupTransferScanHint.
  ///
  /// In en, this message translates to:
  /// **'From another device\'s screen'**
  String get backupTransferScanHint;

  /// No description provided for @backupTransferHowTo.
  ///
  /// In en, this message translates to:
  /// **'On the other device, open Backup & restore and scan the code. Both devices must be on the same Wi-Fi network.'**
  String get backupTransferHowTo;

  /// No description provided for @backupTransferWaitingReceive.
  ///
  /// In en, this message translates to:
  /// **'Waiting for the backup…'**
  String get backupTransferWaitingReceive;

  /// No description provided for @backupTransferWaitingGive.
  ///
  /// In en, this message translates to:
  /// **'Waiting for the backup to be taken…'**
  String get backupTransferWaitingGive;

  /// No description provided for @backupTransferGiven.
  ///
  /// In en, this message translates to:
  /// **'The backup was taken'**
  String get backupTransferGiven;

  /// No description provided for @backupTransferNoNetwork.
  ///
  /// In en, this message translates to:
  /// **'This device is not connected to a network'**
  String get backupTransferNoNetwork;

  /// No description provided for @backupTransferSendTitle.
  ///
  /// In en, this message translates to:
  /// **'Send the backup'**
  String get backupTransferSendTitle;

  /// No description provided for @backupTransferSendMessage.
  ///
  /// In en, this message translates to:
  /// **'This device\'s backup goes to {host}. You choose there what to restore from it.'**
  String backupTransferSendMessage(Object host);

  /// No description provided for @backupTransferSendAction.
  ///
  /// In en, this message translates to:
  /// **'Send'**
  String get backupTransferSendAction;

  /// No description provided for @backupTransferSent.
  ///
  /// In en, this message translates to:
  /// **'Backup sent'**
  String get backupTransferSent;

  /// No description provided for @backupTransferFetchTitle.
  ///
  /// In en, this message translates to:
  /// **'Receive a backup'**
  String get backupTransferFetchTitle;

  /// No description provided for @backupTransferFetching.
  ///
  /// In en, this message translates to:
  /// **'Taking the backup from {host}…'**
  String backupTransferFetching(Object host);

  /// No description provided for @backupTransferRetry.
  ///
  /// In en, this message translates to:
  /// **'Try again'**
  String get backupTransferRetry;

  /// No description provided for @backupTransferNotOurCode.
  ///
  /// In en, this message translates to:
  /// **'This is not a keqdroid backup code'**
  String get backupTransferNotOurCode;

  /// No description provided for @backupTransferUnreachable.
  ///
  /// In en, this message translates to:
  /// **'The device does not answer. Both must be on the same Wi-Fi network, and on a computer keqdroid must be allowed in the firewall'**
  String get backupTransferUnreachable;

  /// No description provided for @backupTransferExpired.
  ///
  /// In en, this message translates to:
  /// **'The code was already used or closed. Open it again on the other device'**
  String get backupTransferExpired;

  /// No description provided for @backupTransferRejected.
  ///
  /// In en, this message translates to:
  /// **'Could not transfer the backup: {error}'**
  String backupTransferRejected(Object error);

  /// No description provided for @backupFromReleaseBuild.
  ///
  /// In en, this message translates to:
  /// **'This backup was made by a keqdroid release, and this build does not have its key'**
  String get backupFromReleaseBuild;

  /// No description provided for @subscriptionMoveUp.
  ///
  /// In en, this message translates to:
  /// **'Move up'**
  String get subscriptionMoveUp;

  /// No description provided for @subscriptionMoveDown.
  ///
  /// In en, this message translates to:
  /// **'Move down'**
  String get subscriptionMoveDown;

  /// No description provided for @subscriptionLockOrder.
  ///
  /// In en, this message translates to:
  /// **'Lock order'**
  String get subscriptionLockOrder;

  /// No description provided for @routingBypassStalledTitle.
  ///
  /// In en, this message translates to:
  /// **'Bypass stalled sites'**
  String get routingBypassStalledTitle;

  /// No description provided for @routingBypassStalledSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Send a direct site through the VPN if the ISP stalls the connection'**
  String get routingBypassStalledSubtitle;

  /// No description provided for @settingsRoutingPresetTorrentTitle.
  ///
  /// In en, this message translates to:
  /// **'Torrents'**
  String get settingsRoutingPresetTorrentTitle;

  /// No description provided for @settingsRoutingPresetBanksGovTitle.
  ///
  /// In en, this message translates to:
  /// **'Banks & government services'**
  String get settingsRoutingPresetBanksGovTitle;

  /// No description provided for @settingsRoutingPresetAiTitle.
  ///
  /// In en, this message translates to:
  /// **'AI services'**
  String get settingsRoutingPresetAiTitle;

  /// No description provided for @settingsRoutingPresetMessengersTitle.
  ///
  /// In en, this message translates to:
  /// **'Messengers'**
  String get settingsRoutingPresetMessengersTitle;

  /// No description provided for @settingsRoutingPresetStreamingTitle.
  ///
  /// In en, this message translates to:
  /// **'Video & music'**
  String get settingsRoutingPresetStreamingTitle;

  /// No description provided for @settingsRoutingPresetGamesTitle.
  ///
  /// In en, this message translates to:
  /// **'Games'**
  String get settingsRoutingPresetGamesTitle;
}

class _AppLocalizationsDelegate extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(lookupAppLocalizations(locale));
  }

  @override
  bool isSupported(Locale locale) => <String>['de', 'en', 'fa', 'ru', 'zh'].contains(locale.languageCode);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

AppLocalizations lookupAppLocalizations(Locale locale) {


  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'de': return AppLocalizationsDe();
    case 'en': return AppLocalizationsEn();
    case 'fa': return AppLocalizationsFa();
    case 'ru': return AppLocalizationsRu();
    case 'zh': return AppLocalizationsZh();
  }

  throw FlutterError(
    'AppLocalizations.delegate failed to load unsupported locale "$locale". This is likely '
    'an issue with the localizations generation tool. Please file an issue '
    'on GitHub with a reproducible sample app and the gen-l10n configuration '
    'that was used.'
  );
}
