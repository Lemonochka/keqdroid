import '../models/ping_sample.dart';
import '../models/probe_results.dart';
import '../models/server_item.dart';

abstract final class AutoServerSelect {
  static const historyWindow = Duration(hours: 24);
  static const _recentSelectionWindow = Duration(minutes: 5);

  static const failurePenalty = 1000;

  static int? latencyScore(ServerItem server, DateTime now) {
    final last = server.pingMs;
    final type = server.lastPingType;
    if (last == null) return null;
    if (type != null && !PingSample.latencyTypes.contains(type)) return null;
    final recent = [
      for (final s in server.pingSamples)
        if (s.type == type && now.difference(s.at).abs() <= historyWindow) s,
    ];
    final answered = [
      for (final s in recent)
        if (s.ms != null) s.ms!,
    ]..sort();
    final failures = recent.length - answered.length;
    if (answered.length < 2) return last + failures * failurePenalty;
    final median = answered[answered.length ~/ 2];
    final spread = answered.last - answered.first;
    return median + spread + failures * failurePenalty;
  }

  static int? _speedKbps(ServerItem server) =>
      server.lastPingType == 'speed' ? server.pingMs : null;

  static List<ServerItem> _ranked(Iterable<ServerItem> servers, DateTime now) {
    int tier(ServerItem s) {
      if (latencyScore(s, now) != null) return 0;
      if (_speedKbps(s) != null) return 1;
      if (s.lastTestedAt == null) return 2;
      return 3;
    }

    // сортировка в Dart неустойчивая, поэтому порядок в списке последним ключом
    final indexed = servers.indexed.toList();
    indexed.sort((x, y) {
      final (ia, a) = x;
      final (ib, b) = y;
      final byTier = tier(a).compareTo(tier(b));
      if (byTier != 0) return byTier;
      final byValue = switch (tier(a)) {
        0 => latencyScore(a, now)!.compareTo(latencyScore(b, now)!),
        1 => _speedKbps(b)!.compareTo(_speedKbps(a)!),
        _ => 0,
      };
      return byValue != 0 ? byValue : ia.compareTo(ib);
    });
    return [for (final (_, s) in indexed) s];
  }

  // отмеченные не берутся, пока в подписке есть неотмеченный: отметить последний не даёт экран,
  // а если обновление подписки оставило одних отмеченных, пустой выбор выключил бы и сам автовыбор
  static List<ServerItem> eligible(Iterable<ServerItem> group) {
    final allowed = [
      for (final server in group)
        if (!server.autoSkip) server,
    ];
    return allowed.isEmpty ? group.toList() : allowed;
  }

  static ServerItem? bestMeasured(Iterable<ServerItem> servers) {
    ServerItem? best;
    var bestPing = 1 << 30;
    for (final s in eligible(servers)) {
      final ping = s.pingMs;
      if (ping == null || s.lastPingType == 'speed') continue;
      if (ping < bestPing) {
        bestPing = ping;
        best = s;
      }
    }
    return best;
  }

  static bool canPick(List<ServerItem> servers, String id) {
    final server = servers.where((s) => s.id == id).firstOrNull;
    if (server == null) return false;
    return eligible(
      servers.where((s) => s.subscriptionId == server.subscriptionId),
    ).any((s) => s.id == id);
  }

  static ServerItem? pick(
    List<ServerItem> servers, {
    required String subscriptionId,
    String? exclude,
    String? excludeHost,
    String? preferRecentlyTested,
    DateTime? now,
  }) {
    final group = eligible(
      servers.where((server) => server.subscriptionId == subscriptionId),
    );
    if (group.isEmpty) return null;

    final host = excludeHost?.trim().toLowerCase();
    final elsewhere = [
      for (final server in group)
        if (server.id != exclude &&
            (host == null ||
                host.isEmpty ||
                server.address.trim().toLowerCase() != host))
          server,
    ];
    final candidates = elsewhere.isNotEmpty
        ? elsewhere
        : [
            for (final server in group)
              if (server.id != exclude) server,
          ];
    final pool = candidates.isEmpty ? group : candidates;

    final at = now ?? DateTime.now();
    final preferred = pool
        .where((s) => s.id == preferRecentlyTested)
        .firstOrNull;
    final testedAt = preferred?.lastTestedAt;
    if (preferred != null &&
        preferred.lastPingType == 'url' &&
        preferred.pingMs != null &&
        testedAt != null &&
        at.difference(testedAt).abs() <= _recentSelectionWindow) {
      return preferred;
    }
    return _ranked(pool, at).first;
  }

  static List<ServerItem> candidatesToMeasure(
    List<ServerItem> servers, {
    required String subscriptionId,
    required ServerItem current,
    int limit = 10,
    Set<String> include = const {},
    Set<String> skip = const {},
    DateTime? now,
  }) {
    final group = [
      for (final server in eligible(
        servers.where((s) => s.subscriptionId == subscriptionId),
      ))
        if (server.id != current.id) server,
    ];
    // свой сервер может ждать в соседней подписке, поэтому из всех
    final forced = [
      for (final server in servers)
        if (include.contains(server.id) && server.id != current.id) server,
    ];
    final others = _ranked(
      group.where((s) => !include.contains(s.id) && !skip.contains(s.id)),
      now ?? DateTime.now(),
    );
    return [current, ...forced, ...others].take(limit).toList();
  }

  static List<ServerItem> controls(
    List<ServerItem> servers, {
    required Iterable<String> subscriptionIds,
    required int perSubscription,
    Set<String> skip = const {},
    DateTime? now,
  }) {
    final at = now ?? DateTime.now();
    return [
      for (final id in subscriptionIds)
        ..._ranked(
          eligible(
            servers.where((s) => s.subscriptionId == id),
          ).where((s) => !skip.contains(s.id)),
          at,
        ).take(perSubscription),
    ];
  }

  // ближайшие выше и ниже по экрану; пустые подписки на экране не видны, их пропускаем
  static List<String> neighbourSubscriptions(
    List<String> order, {
    required String ownerId,
    required Set<String> withServers,
  }) {
    final at = order.indexOf(ownerId);
    if (at < 0) return const [];
    String? nearest(Iterable<String> ids) =>
        ids.where(withServers.contains).firstOrNull;
    return [
      ?nearest(order.sublist(0, at).reversed),
      ?nearest(order.sublist(at + 1)),
    ];
  }

  // не ответил никто: виновата сеть (лифт, метро, переезд с Wi-Fi), а не серверы;
  // такой провал сутки штрафовал бы лучших и уводил их в конец очереди замеров
  static bool worthRecording(Iterable<ServerLatency> results) =>
      results.any((r) => r.success);

  // на переезде решает не один удачный ответ: ровный сервер обходит того, кто сегодня скакал и падал
  static int switchScore(ServerItem? server, int latencyMs, DateTime now) {
    if (server == null) return latencyMs;
    final recent = [
      for (final s in server.pingSamples)
        if (s.type == 'url' && now.difference(s.at).abs() <= historyWindow) s,
    ];
    final answered = [
      latencyMs,
      for (final s in recent)
        if (s.ms != null) s.ms!,
    ]..sort();
    final failures = recent.length - (answered.length - 1);
    return latencyMs +
        (answered.last - answered.first) +
        failures * failurePenalty;
  }

  // пока текущий не ответил, соседи ничего не решают: дальний сервер иначе проигрывал бы гонку живым
  static AutoSelectVerdict judge({
    required String currentId,
    required Iterable<ServerLatency> results,
    required bool batchComplete,
    int Function(String id, int latencyMs)? score,
  }) {
    int rank(ServerLatency r) {
      final ms = r.latencyMs ?? 1 << 30;
      return score == null ? ms : score(r.id, ms);
    }

    ServerLatency? current;
    ServerLatency? best;
    for (final r in results) {
      if (r.id == currentId) {
        current = r;
        continue;
      }
      if (!r.success) continue;
      if (best == null || rank(r) < rank(best)) {
        best = r;
      }
    }
    if (current != null && current.success) {
      return const AutoSelectVerdict.stay();
    }
    if (current != null && best != null) {
      return AutoSelectVerdict.switchTo(best.id);
    }
    return batchComplete
        ? const AutoSelectVerdict.stay()
        : const AutoSelectVerdict.undecided();
  }
}

final class AutoSelectVerdict {
  const AutoSelectVerdict.stay() : nextId = null, decided = true;
  const AutoSelectVerdict.switchTo(String this.nextId) : decided = true;
  const AutoSelectVerdict.undecided() : nextId = null, decided = false;

  final String? nextId;

  final bool decided;
}
