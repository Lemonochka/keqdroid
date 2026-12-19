import '../tunnel/app_routing_mode.dart';
import 'process_name_utils.dart';

AppRoutingMode routingModeFromSplit({
  required Set<String> includePackages,
  required Set<String> excludePackages,
}) {
  if (includePackages.isNotEmpty) {
    return AppRoutingMode.onlySelected;
  }
  if (excludePackages.isNotEmpty) {
    return AppRoutingMode.allExceptSelected;
  }
  return AppRoutingMode.allProxy;
}

List<String> processNamesForSplit({
  required Set<String> includePackages,
  required Set<String> excludePackages,
  bool? windows,
}) {
  // Match routingModeFromSplit precedence: when includePackages is non-empty
  // (onlySelected), never mix excludePackages into the active process list.
  final ids = includePackages.isNotEmpty ? includePackages : excludePackages;
  return ids
      .map(
        (id) => isProcessPathEntry(id)
            ? normalizeProcessPath(id, windows: windows)
            : normalizeProcessName(id, windows: windows),
      )
      .where((e) => e.isNotEmpty)
      .toList();
}
