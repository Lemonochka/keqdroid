# Server checks

The check method is chosen in “Advanced” → “Server ping” → “Ping method”. The methods measure different things, so their results can't be compared with each other.

<PingWhat />

| Method | What it measures | Green | Yellow |
|---|---|---|---|
| TCP ping | whether the server address responds | up to 80 ms | up to 150 ms |
| ICMP ping | whether the server address responds to a regular `ping` | up to 80 ms | up to 150 ms |
| HTTP via proxy | a request through the server to the test site and back | up to 600 ms | up to 1200 ms |
| Speed test | download speed through the server | from 25 Mbit/s | from 8 Mbit/s |

Anything worse is shown in red.

**TCP and ICMP** only check that the server address is reachable. They don't know whether the proxy itself works: a server with an expired subscription or a broken key still shows a good TCP ping. And many servers don't answer ICMP at all even though they work.

**HTTP ping** checks the whole server: the app connects to it the same way as for a real connection and opens the test site through it. The result includes the path to the server, from the server to the site and back, so it's several times higher than the TCP ping, and that's normal.

By default two requests are sent over the same connection so the second one skips the handshakes with the server, and the faster of the two counts. If you turn off “Measure on a warm connection”, a single request with all the handshakes counts, like opening a site for the first time. If the first attempt drops, stalls, or gets a temporary error (`408`, `429`, `5xx`), the app can retry on a fresh connection within the same timeout. On desktop, only a limited number of backup attempts can run alongside the original attempts at a time.

When checking a large group, the app starts measuring as addresses become available. Completed results appear while the remaining servers are still being checked.

The test site is chosen in “HTTP test URL”: Google (the default), Cloudflare, Microsoft or your own address. Redirects are not followed: `/generate_204` URLs accept only HTTP `204` (`200` and `3xx` captive-portal responses fail), and the built-in Cloudflare and Microsoft URLs accept only `2xx`.

**Speed test** downloads 2 MB from Cloudflare servers through the server.

## When the method changes by itself

- **In VPN mode**, while connected, TCP and ICMP are replaced by HTTP ping: through an active tunnel they would show the same 2–4 ms for every server.
- **Chains** use HTTP ping in place of TCP and ICMP to check every hop. The speed test is still available.
- **Hysteria 2 and TUIC** get their UDP port checked instead of TCP. Hysteria 2 with obfuscation doesn't answer this check, so it uses HTTP ping in place of TCP and ICMP.
- **AmneziaWG** uses ICMP instead of TCP ping: it doesn't answer TCP or UDP checks.

## Check parameters and Xray balancers

For TCP, ICMP and HTTP ping, “Advanced” → “Server ping” → “Check parameters” lets you adjust:

- **Check timeout** (3–30 s, default 8 s).
- **Concurrent checks** (1–32; defaults to 16 on desktop and 6 on mobile).
- **Balancer check depth** (1–12 or “All”, default 6) – available for HTTP ping and sets how many routes inside a single Xray JSON config are checked if the primary one does not respond.

For an Xray JSON config with a balancer or multiple outbounds, the server menu shows **“Routes and balancers”**. Opening it starts checking the routes right away. You can pin any route for that server with “Select” (both Xray and the server card ping will use that route until you tap “Reset” or a subscription update removes it).

## Ping and Auto

Auto checks servers with HTTP ping on its own schedule, whatever method is selected in settings, and picks a server based on recent measurements. Your manual checks go into the same history. More on the [Auto](/en/auto#server-score) page.
