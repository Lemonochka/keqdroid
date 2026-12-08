import 'package:flutter/foundation.dart' show mapEquals, setEquals;

import '../models/subscription.dart';

bool subscriptionsDiffer(List<Subscription> a, List<Subscription> b) {
  if (identical(a, b)) return false;
  if (a.length != b.length) return true;
  for (var i = 0; i < a.length; i++) {
    if (_subscriptionChanged(a[i], b[i])) return true;
  }
  return false;
}

bool _subscriptionChanged(Subscription x, Subscription y) {
  if (identical(x, y)) return false;
  return x.id != y.id ||
      x.name != y.name ||
      x.url != y.url ||
      x.lastUpdatedAt != y.lastUpdatedAt ||
      x.usedBytes != y.usedBytes ||
      x.totalBytes != y.totalBytes ||
      x.expiresAt != y.expiresAt ||
      x.autoUpdate != y.autoUpdate ||
      x.serverCount != y.serverCount ||
      x.updateIntervalHours != y.updateIntervalHours ||
      x.userAgent != y.userAgent ||
      x.providerTitle != y.providerTitle ||
      x.announce != y.announce ||
      x.supportUrl != y.supportUrl ||
      x.webPageUrl != y.webPageUrl ||
      x.nameIsAuto != y.nameIsAuto ||
      x.fetchIdentity != y.fetchIdentity ||
      x.cardThemeId != y.cardThemeId ||
      x.cardThemeInServers != y.cardThemeInServers ||
      !setEquals(x.hiddenCardElements, y.hiddenCardElements) ||
      x.cardVeil != y.cardVeil ||
      x.autoSelectVisible != y.autoSelectVisible ||
      x.autoSelect != y.autoSelect ||
      x.fallbackUrl != y.fallbackUrl ||
      x.remindExpiry != y.remindExpiry ||
      !mapEquals(x.groupChoices, y.groupChoices) ||
      !setEquals(x.excludedProtocols, y.excludedProtocols) ||
      !mapEquals(x.protocolCounts, y.protocolCounts);
}
