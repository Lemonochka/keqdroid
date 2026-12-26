# Auto

Auto keeps the connection on a server from the chosen subscription. If that server stops responding, Auto looks for a backup. After switching, it checks whether it can return to the previous server.

Auto can be on in only one subscription at a time. The app keeps the selected server if it belongs to that subscription, is eligible for Auto, and its latest test on the current network was a successful HTTP ping within the past 5 minutes. Otherwise it picks a server by score for that network and applies the choice to the active connection. Selecting a server manually turns Auto off.

## Server score

To pick a server, Auto gives each one a score based on its recent measurements. The score has three parts:

- the server's typical ping;
- how much the ping jumps between measurements;
- 1000 for every measurement the server didn't answer.

The server with the lowest score wins. The score doesn't say whether a server works, it sets the queue: all servers in the subscription line up by score, and Auto takes the first one.

For example, three servers each have three recent measurements:

| Server | Measurements, ms | Typical ping | Jumps by | No answer | Score |
|---|---|---|---|---|---|
| Finland | 60, 61, 62 | 61 | 2 | 0 times | **63** |
| Germany | 20, 25, 300 | 25 | 280 | 0 times | 305 |
| Netherlands | 15, no answer, 18 | 18 | 3 | 1 time | 1021 |

Auto picks Finland. Germany's best measurement is faster, but its ping jumps a lot. The Netherlands is the fastest, but it failed to answer once.

Measurements are kept separately per network: mobile data as one bucket and each Wi-Fi or wired network on its own. Failures on mobile data don't hurt a server's score at home or push Auto off it when you return to Wi-Fi.

Servers without a ping on the current network go after the scored ones: first those with a speed test result (fastest first), then those not yet checked on this network (along with servers whose last failure on it is older than 24 hours), and last those whose latest measurement on this network within 24 hours got no answer. With equal scores the subscription order is kept.

::: details Exact definition
A server keeps up to 5 measurements for each of the 4 most recent networks (each Wi-Fi or wired network separately, and mobile data as a shared group). If the server has no measurements for the current network yet, untagged measurements are used, such as those restored from a backup. A measurement during which the network changed is discarded. The score uses measurements from that network made with the same method as the latest one there (TCP, URL or ICMP) and no older than 24 hours. Let $r_1 \le r_2 \le \dots \le r_n$ be the delays of the answered measurements in milliseconds, and $f$ the number of measurements with no answer. Then

$$
S =
\begin{cases}
\tilde r + (r_n - r_1) + 1000 \cdot f, & n \ge 2 \\
r_{\text{last}} + 1000 \cdot f, & n < 2
\end{cases}
$$

where $\tilde r$ is the median (“typical ping”; for even $n$ the larger of the two middle values is taken), $r_n - r_1$ is the spread (“jumps by”), and $r_{\text{last}}$ is the result of the latest measurement.
:::


## When a check starts

<AutoCycle />

While the VPN is on, the app watches the traffic. Under “Settings” → “Updates and notifications” → “Auto server selection” you can choose the reaction speed: Calm, Normal (default), or Fast, or enable “Set manually” to adjust the seconds with sliders (they start from the active preset, and the open-screen silence value is shared between phone and desktop when set manually). In Normal mode, a check starts if:

- data goes out but nothing comes back for 2 seconds in a row (5 seconds on a computer; Calm: 4/8 s, Fast: 1/2 s, manual: 1 to 15 s);
- the core couldn't connect to the server;
- nothing came in for 30 seconds even though something was sent (Calm: 60 s, Fast: 10 s, manual: 5 to 120 s);
- a scheduled check is due (roughly every 5 minutes) and the traffic counters show activity.

The response timeout for this check comes from the same section (5 s for Calm, 4 s for Normal, 3 s for Fast, or 2 to 10 s when set manually) rather than the slider in ping settings.

Roughly once a minute, Auto runs an HTTP ping on the current server even when there is no traffic. If the server fails the test, Auto looks for a backup. On Android this check also runs in the background while the app is running. Traffic-triggered checks and scheduled checks of several servers require the app to be in the foreground on Android. If the phone has no network at all, Auto waits for it to return, while on restricted mobile networks that Android marks as having no internet access it keeps looking for a working server.

## How a check works

The app checks the current server and up to 9 servers with the best scores from the same subscription, the same way [HTTP ping](/en/ping) does. A scheduled check looks at fewer servers: the current one, the server to switch back to, and a couple of the best ones.

- The current one answered: the app stays on it, even if another server answered faster.
- The current one didn't answer but others did: the app switches to the best-scoring server among those that have already responded.
- Nobody answered: the app asks the neighboring subscriptions, more on that below.

If a recovery check finds no working server, the next one tries candidates it has yet to check. Once it has gone through the list, it starts over.

When switching, Auto scores servers using the latest test and their HTTP ping history. Variation in latency and failed tests still count.

::: details Exact definition
Let $L$ be the server's ping in this check, $A$ the set of $L$ and its successful HTTP pings on the current network over 24 hours (or untagged HTTP pings if it has none for this network yet), and $f$ the number of failed HTTP pings there over the same time:

$$
S' = L + (\max A - \min A) + 1000 \cdot f
$$
:::

If a subscription refresh removes the selected server, Auto picks a replacement from the remaining servers. If the server is still there but the provider changed its address or other connection settings, Auto applies the new settings.

## When the whole subscription is silent

One subscription alone can't tell you whether its servers went down or the network dropped. So the app asks the neighbors: the 2 best servers from the nearest subscription above and from the nearest one below in the list.

**The neighbors are silent too, or there are none to check.** The app stays on the current server and leaves these failures out of the history. That way a network outage won't penalize the servers. The delay before the next check is

$$
T_k = \min\left(15 \cdot 2^{\,k-1},\ 120\right) \text{ s},
$$

where $k$ is the attempt number in a row: in Normal mode that is 15, 30, 60 seconds, then every 2 minutes (Calm starts at 30 s, Fast at 5 s, manual mode at your chosen pause). On Android a network change, for example from mobile data to Wi-Fi, ends the pause right away.

**The neighbors answer.** The next recovery check can try up to 30 servers in the current subscription. If only the neighbors respond again within 5 minutes, Auto can switch to one of their servers.

## Switching back

When leaving a server, Auto remembers it. To switch back within the same subscription, the previous server must pass two checks in a row with latency at or below the current server's. When returning from a neighboring subscription, two successful checks are enough. If the previous server is removed or excluded from Auto, the app looks for another server to return to in the original subscription.

While you're on a server from a neighboring subscription, Auto can check its return target once a minute when there's traffic. On Android the app must be in the foreground for these checks. After 5 failures in a row, the extra checks pause for 15 minutes.

## Limits

- No more than 3 switches in 3 minutes. If servers go down one after another, the app doesn't hop around in circles, it waits.
- No new check starts for 5 seconds after a switch and for the selected mode's pause after a regular check (30 s for Calm, 15 s for Normal, 5 s for Fast, or 2 to 60 s when set manually): the reconnect itself looks like a failure for a couple of seconds.

## Servers that Auto skips

Press and hold the “Auto” button to mark servers that Auto won't switch to. On Android TV hold OK on the remote, with a mouse use the right button.

- You can't mark the last unmarked server.
- If after an update only marked servers remain in the subscription, Auto picks from them.
- If you mark the server you're connected to, after “Done” the app switches to the best of the rest.

Marks are kept when the subscription updates.
