class PingSample {
  const PingSample({
    required this.at,
    required this.ms,
    required this.type,
    this.network,
  });

  static const keep = 5;
  static const maxNetworks = 4;

  static const latencyTypes = {'tcp', 'url', 'icmp'};

  static List<PingSample> append(List<PingSample> history, PingSample next) {
    final all = [...history, next];
    final counts = <String?, int>{};
    final rev = <PingSample>[];
    for (var i = all.length - 1; i >= 0; i--) {
      final s = all[i];
      final key = (s.network != null && s.network!.isEmpty) ? null : s.network;
      final seen = counts[key];
      if (seen == null) {
        if (counts.length >= maxNetworks) continue;
        counts[key] = 1;
        rev.add(s);
      } else if (seen < keep) {
        counts[key] = seen + 1;
        rev.add(s);
      }
    }
    return rev.reversed.toList();
  }

  final DateTime at;

  final int? ms;

  final String type;

  final String? network;

  PingSample withoutNetwork() =>
      network == null ? this : PingSample(at: at, ms: ms, type: type);

  List<Object?> toJson() => (network != null && network!.isNotEmpty)
      ? [at.millisecondsSinceEpoch ~/ 1000, ms, type, network]
      : [at.millisecondsSinceEpoch ~/ 1000, ms, type];

  static PingSample? fromJson(Object? raw) {
    if (raw is! List || (raw.length != 3 && raw.length != 4)) return null;
    final seconds = raw[0];
    final ms = raw[1];
    final type = raw[2];
    final net = raw.length == 4 ? raw[3] : null;
    if (seconds is! int ||
        seconds < 0 ||
        seconds > 7258118400 ||
        (ms != null && ms is! int) ||
        type is! String ||
        (net != null && net is! String)) {
      return null;
    }
    final cleanNet = (net is String && net.isNotEmpty) ? net : null;
    return PingSample(
      at: DateTime.fromMillisecondsSinceEpoch(seconds * 1000),
      ms: ms as int?,
      type: type,
      network: cleanNet,
    );
  }
}
