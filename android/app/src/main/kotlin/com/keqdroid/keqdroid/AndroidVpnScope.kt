package com.keqdroid.keqdroid

// пустой allow-список в Android VpnService захватывает вообще все приложения, поэтому отсутствие живых пакетов прерывает сборку туннеля
internal fun installVpnAppScope(
    self: String,
    onlySelected: Boolean,
    selected: List<String>,
    excluded: List<String>,
    allow: (String) -> Boolean,
    disallow: (String) -> Boolean,
): Boolean {
    if (onlySelected) {
        var added = false
        for (pkg in selected.distinct()) {
            if (pkg.isNotBlank() && pkg != self && allow(pkg)) added = true
        }
        check(added) { "No selected apps are installed. Update the VPN app selection." }
        return true
    }
    check(disallow(self)) { "Could not exclude the VPN service from its own tunnel." }
    for (pkg in excluded.distinct()) {
        if (pkg.isNotBlank() && pkg != self) disallow(pkg)
    }
    return false
}
