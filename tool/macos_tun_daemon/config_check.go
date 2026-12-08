package main

import "strings"

type configPolicy struct {
	topAllowed     map[string]struct{}
	topDenied      map[string]struct{}
	deniedAnywhere map[string]struct{}
	xrayLog        bool
	asciiKeysOnly  bool
}

// те же правила, что в windows/tun_service/config_check.cpp
var xrayPolicy = configPolicy{
	topAllowed: setOf(
		"log", "inbounds", "outbounds", "routing", "dns", "policy",
		"stats", "metrics", "fakedns", "observatory", "burstobservatory", "version",
	),
	deniedAnywhere: setOf(
		"script", "webhook", "certificatefile", "keyfile",
		"masterkeylog", "xdrivesettings", "remotefolder", "masquerade", "reverse",
	),
	xrayLog:       true,
	asciiKeysOnly: true,
}

var mihomoPolicy = configPolicy{
	topDenied: setOf(
		"iptables", "tuic-server", "tunnels", "ss-config", "vmess-config",
		"external-ui", "external-ui-url", "external-ui-name",
		"external-doh-server", "geox-url",
		"external-controller-tls", "external-controller-cors",
	),
	deniedAnywhere: setOf(
		"write-to-system",
		"external-controller-unix",
		"external-controller-pipe",
		"masquerade",
	),
}

func isLoopbackListen(v string) bool {
	return v == "" || strings.HasPrefix(v, "127.0.0.1:") || strings.HasPrefix(v, "[::1]:")
}

func isSafeInboundListen(v string) bool {
	if v == "" || v == "localhost" {
		return true
	}
	for i := 0; i < len(v); i++ {
		c := v[i]
		ok := (c >= '0' && c <= '9') || (c >= 'A' && c <= 'F') || (c >= 'a' && c <= 'f') || c == '.' || c == ':'
		if !ok {
			return false
		}
	}
	return true
}

func setOf(items ...string) map[string]struct{} {
	m := make(map[string]struct{}, len(items))
	for _, it := range items {
		m[it] = struct{}{}
	}
	return m
}

func XrayConfigIsSafe(raw string) bool {
	s := scanner{s: withoutBOM(raw), policy: xrayPolicy}
	return s.check()
}

func MihomoConfigIsSafe(raw string) bool {
	s := scanner{s: withoutBOM(raw), policy: mihomoPolicy}
	return s.check()
}

func withoutBOM(s string) string {
	if len(s) >= 3 && s[0] == 0xEF && s[1] == 0xBB && s[2] == 0xBF {
		return s[3:]
	}
	return s
}

type scanner struct {
	s                     string
	policy                configPolicy
	i                     int
	hasExternalController bool
	hasSecret             bool
	invalidSecret         bool
}

func (sc *scanner) check() bool {
	sc.skipSpace()
	if sc.peek() != '{' {
		return false
	}
	if !sc.object(0, true) {
		return false
	}
	sc.skipSpace()
	if sc.hasExternalController && (!sc.hasSecret || sc.invalidSecret) {
		return false
	}
	return sc.i == len(sc.s)
}

func (sc *scanner) recordKey(seen map[string]struct{}, key, lowerName string) bool {
	k := key
	if sc.policy.xrayLog {
		k = lowerName
	}
	if _, dup := seen[k]; dup {
		return false
	}
	seen[k] = struct{}{}
	return true
}

func (sc *scanner) object(depth int, top bool) bool {
	if depth > 512 || !sc.consume('{') {
		return false
	}
	sc.skipSpace()
	if sc.consume('}') {
		return true
	}
	seen := make(map[string]struct{})
	for {
		key, ascii, ok := sc.readString()
		if !ok || (!ascii && sc.policy.asciiKeysOnly) {
			return false
		}
		name := asciiLower(key)
		if !sc.recordKey(seen, key, name) {
			return false
		}
		if _, denied := sc.policy.deniedAnywhere[name]; denied {
			return false
		}
		if top {
			if _, denied := sc.policy.topDenied[name]; denied {
				return false
			}
		}
		if top && len(sc.policy.topAllowed) > 0 {
			if _, allowed := sc.policy.topAllowed[name]; !allowed {
				return false
			}
		}
		sc.skipSpace()
		if !sc.consume(':') {
			return false
		}
		sc.skipSpace()
		if top && sc.policy.xrayLog && name == "log" {
			ok = sc.logValue(depth + 1)
		} else if top && sc.policy.xrayLog && name == "metrics" {
			ok = sc.metricsValue(depth + 1)
		} else if top && sc.policy.xrayLog && name == "inbounds" {
			ok = sc.inboundsValue(depth + 1)
		} else if top && !sc.policy.xrayLog && name == "external-controller" {
			if key != "external-controller" {
				return false
			}
			ok = sc.externalControllerValue()
		} else if top && !sc.policy.xrayLog && name == "secret" {
			if key != "secret" {
				return false
			}
			ok = sc.secretValue()
		} else if top && !sc.policy.xrayLog && name == "listeners" {
			ok = sc.listenersValue(depth + 1)
		} else if top && !sc.policy.xrayLog && (name == "rule-providers" || name == "proxy-providers") {
			ok = sc.providersValue(depth + 1)
		} else {
			ok = sc.value(depth+1, name == "remarks" || name == "ps")
		}
		if !ok {
			return false
		}
		sc.skipSpace()
		if sc.consume(',') {
			sc.skipSpace()
			continue
		}
		return sc.consume('}')
	}
}

func (sc *scanner) logValue(depth int) bool {
	if sc.peek() != '{' {
		return sc.value(depth, false)
	}
	sc.i++
	sc.skipSpace()
	if sc.consume('}') {
		return true
	}
	seen := make(map[string]struct{})
	for {
		key, ascii, ok := sc.readString()
		if !ok || !ascii {
			return false
		}
		name := asciiLower(key)
		if !sc.recordKey(seen, key, name) {
			return false
		}
		if _, denied := sc.policy.deniedAnywhere[name]; denied {
			return false
		}
		sc.skipSpace()
		if !sc.consume(':') {
			return false
		}
		sc.skipSpace()
		if name == "access" || name == "error" {
			if sc.peek() == 'n' {
				if !sc.literal("null") {
					return false
				}
			} else {
				val, _, ok := sc.readString()
				if !ok || (val != "" && asciiLower(val) != "none") {
					return false
				}
			}
		} else if !sc.value(depth+1, name == "remarks" || name == "ps") {
			return false
		}
		sc.skipSpace()
		if sc.consume(',') {
			sc.skipSpace()
			continue
		}
		return sc.consume('}')
	}
}

func (sc *scanner) metricsValue(depth int) bool {
	if sc.peek() == 'n' {
		return sc.literal("null")
	}
	if sc.peek() != '{' {
		return false
	}
	sc.i++
	sc.skipSpace()
	if sc.consume('}') {
		return true
	}
	seen := make(map[string]struct{})
	for {
		key, ascii, ok := sc.readString()
		if !ok || !ascii {
			return false
		}
		name := asciiLower(key)
		if !sc.recordKey(seen, key, name) {
			return false
		}
		if _, denied := sc.policy.deniedAnywhere[name]; denied {
			return false
		}
		sc.skipSpace()
		if !sc.consume(':') {
			return false
		}
		sc.skipSpace()
		if name == "listen" {
			if sc.peek() == 'n' {
				if !sc.literal("null") {
					return false
				}
			} else {
				val, _, ok := sc.readString()
				if !ok || !isLoopbackListen(val) {
					return false
				}
			}
		} else if !sc.value(depth+1, name == "remarks" || name == "ps") {
			return false
		}
		sc.skipSpace()
		if sc.consume(',') {
			sc.skipSpace()
			continue
		}
		return sc.consume('}')
	}
}

func (sc *scanner) inboundsValue(depth int) bool {
	if sc.peek() == 'n' {
		return sc.literal("null")
	}
	if !sc.consume('[') {
		return false
	}
	sc.skipSpace()
	if sc.consume(']') {
		return true
	}
	for {
		if !sc.inboundObject(depth + 1) {
			return false
		}
		sc.skipSpace()
		if sc.consume(',') {
			sc.skipSpace()
			continue
		}
		return sc.consume(']')
	}
}

func (sc *scanner) inboundObject(depth int) bool {
	if depth > 512 || !sc.consume('{') {
		return false
	}
	sc.skipSpace()
	if sc.consume('}') {
		return true
	}
	seen := make(map[string]struct{})
	for {
		key, ascii, ok := sc.readString()
		if !ok || !ascii {
			return false
		}
		name := asciiLower(key)
		if !sc.recordKey(seen, key, name) {
			return false
		}
		if _, denied := sc.policy.deniedAnywhere[name]; denied {
			return false
		}
		sc.skipSpace()
		if !sc.consume(':') {
			return false
		}
		sc.skipSpace()
		if name == "listen" {
			if sc.peek() == 'n' {
				if !sc.literal("null") {
					return false
				}
			} else {
				val, valASCII, ok := sc.readString()
				if !ok || !valASCII || !isSafeInboundListen(asciiLower(val)) {
					return false
				}
			}
		} else if !sc.value(depth+1, name == "remarks" || name == "ps") {
			return false
		}
		sc.skipSpace()
		if sc.consume(',') {
			sc.skipSpace()
			continue
		}
		return sc.consume('}')
	}
}

func (sc *scanner) externalControllerValue() bool {
	if sc.peek() == 'n' {
		return sc.literal("null")
	}
	val, _, ok := sc.readString()
	if !ok || !isLoopbackListen(val) {
		return false
	}
	if val != "" {
		sc.hasExternalController = true
	}
	return true
}

func (sc *scanner) secretValue() bool {
	if sc.peek() == 'n' {
		sc.invalidSecret = true
		return sc.literal("null")
	}
	val, _, ok := sc.readString()
	if !ok {
		return false
	}
	if val == "" {
		sc.invalidSecret = true
	} else {
		sc.hasSecret = true
	}
	return true
}

func (sc *scanner) listenersValue(depth int) bool {
	if sc.peek() == 'n' {
		return sc.literal("null")
	}
	if !sc.consume('[') {
		return false
	}
	sc.skipSpace()
	if sc.consume(']') {
		return true
	}
	for {
		if !sc.listenerObject(depth + 1) {
			return false
		}
		sc.skipSpace()
		if sc.consume(',') {
			sc.skipSpace()
			continue
		}
		return sc.consume(']')
	}
}

func (sc *scanner) listenerObject(depth int) bool {
	if depth > 512 || !sc.consume('{') {
		return false
	}
	sc.skipSpace()
	if sc.consume('}') {
		return false
	}
	allowedType := false
	seen := make(map[string]struct{})
	for {
		key, _, ok := sc.readString()
		if !ok {
			return false
		}
		name := asciiLower(key)
		if !sc.recordKey(seen, key, name) {
			return false
		}
		if _, denied := sc.policy.deniedAnywhere[name]; denied {
			return false
		}
		sc.skipSpace()
		if !sc.consume(':') {
			return false
		}
		sc.skipSpace()
		if name == "type" {
			val, _, ok := sc.readString()
			if !ok {
				return false
			}
			t := asciiLower(val)
			if t != "socks" && t != "http" && t != "mixed" {
				return false
			}
			allowedType = true
		} else if !sc.value(depth+1, name == "remarks" || name == "ps") {
			return false
		}
		sc.skipSpace()
		if sc.consume(',') {
			sc.skipSpace()
			continue
		}
		return sc.consume('}') && allowedType
	}
}

func (sc *scanner) providersValue(depth int) bool {
	if sc.peek() == 'n' {
		return sc.literal("null")
	}
	if depth > 512 || !sc.consume('{') {
		return false
	}
	sc.skipSpace()
	if sc.consume('}') {
		return true
	}
	seen := make(map[string]struct{})
	for {
		key, _, ok := sc.readString()
		if !ok {
			return false
		}
		name := asciiLower(key)
		if !sc.recordKey(seen, key, name) {
			return false
		}
		if _, denied := sc.policy.deniedAnywhere[name]; denied {
			return false
		}
		sc.skipSpace()
		if !sc.consume(':') {
			return false
		}
		sc.skipSpace()
		if !sc.providerObject(depth + 1) {
			return false
		}
		sc.skipSpace()
		if sc.consume(',') {
			sc.skipSpace()
			continue
		}
		return sc.consume('}')
	}
}

func (sc *scanner) providerObject(depth int) bool {
	if depth > 512 || !sc.consume('{') {
		return false
	}
	sc.skipSpace()
	if sc.consume('}') {
		return true
	}
	seen := make(map[string]struct{})
	for {
		key, _, ok := sc.readString()
		if !ok {
			return false
		}
		name := asciiLower(key)
		if !sc.recordKey(seen, key, name) {
			return false
		}
		if _, denied := sc.policy.deniedAnywhere[name]; denied || name == "path" {
			return false
		}
		sc.skipSpace()
		if !sc.consume(':') {
			return false
		}
		sc.skipSpace()
		if name == "type" {
			val, _, ok := sc.readString()
			if !ok || asciiLower(strings.TrimSpace(val)) == "file" {
				return false
			}
		} else if !sc.value(depth+1, name == "remarks" || name == "ps") {
			return false
		}
		sc.skipSpace()
		if sc.consume(',') {
			sc.skipSpace()
			continue
		}
		return sc.consume('}')
	}
}

func (sc *scanner) value(depth int, allowEnv bool) bool {
	if depth > 512 {
		return false
	}
	switch sc.peek() {
	case '{':
		return sc.object(depth, false)
	case '[':
		sc.i++
		sc.skipSpace()
		if sc.consume(']') {
			return true
		}
		for {
			if !sc.value(depth+1, false) {
				return false
			}
			sc.skipSpace()
			if sc.consume(',') {
				sc.skipSpace()
				continue
			}
			return sc.consume(']')
		}
	case '"':
		val, _, ok := sc.readString()
		if !ok {
			return false
		}
		if sc.policy.xrayLog && !allowEnv && hasXrayEnvReference(val) {
			return false
		}
		return true
	case 't':
		return sc.literal("true")
	case 'f':
		return sc.literal("false")
	case 'n':
		return sc.literal("null")
	default:
		return sc.number()
	}
}

func hasXrayEnvReference(v string) bool {
	low := asciiLower(strings.TrimSpace(v))
	for offset := 0; offset < len(low); {
		idx := strings.Index(low[offset:], "env:")
		if idx < 0 {
			return false
		}
		pos := offset + idx
		if pos == 0 {
			return true
		}
		prev := low[pos-1]
		if prev == ',' || prev == '-' || prev == ' ' || prev == '\t' || prev == '\n' || prev == '\r' {
			return true
		}
		offset = pos + 4
	}
	return false
}

func (sc *scanner) readString() (string, bool, bool) {
	if !sc.consume('"') {
		return "", false, false
	}
	var out strings.Builder
	ascii := true
	for sc.i < len(sc.s) {
		c := sc.s[sc.i]
		sc.i++
		if c == '"' {
			return out.String(), ascii, true
		}
		if c < 0x20 {
			return "", false, false
		}
		if c >= 0x80 {
			ascii = false
			out.WriteByte(c)
			continue
		}
		if c != '\\' {
			out.WriteByte(c)
			continue
		}
		if sc.i >= len(sc.s) {
			return "", false, false
		}
		e := sc.s[sc.i]
		sc.i++
		switch e {
		case '"', '\\', '/':
			out.WriteByte(e)
		case 'b', 'f', 'n', 'r', 't':
			out.WriteByte(' ')
		case 'u':
			code, ok := sc.readHex4()
			if !ok {
				return "", false, false
			}
			if code < 0x80 {
				if code < 0x20 {
					ascii = false
				}
				out.WriteByte(byte(code))
			} else {
				ascii = false
				if code >= 0xD800 && code <= 0xDBFF {
					if sc.i+2 > len(sc.s) || sc.s[sc.i] != '\\' || sc.s[sc.i+1] != 'u' {
						return "", false, false
					}
					sc.i += 2
					low, ok := sc.readHex4()
					if !ok || low < 0xDC00 || low > 0xDFFF {
						return "", false, false
					}
					cp := 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
					out.WriteByte(byte(0xF0 | (cp >> 18)))
					out.WriteByte(byte(0x80 | ((cp >> 12) & 0x3F)))
					out.WriteByte(byte(0x80 | ((cp >> 6) & 0x3F)))
					out.WriteByte(byte(0x80 | (cp & 0x3F)))
				} else if code >= 0xDC00 && code <= 0xDFFF {
					return "", false, false
				} else if code < 0x800 {
					out.WriteByte(byte(0xC0 | (code >> 6)))
					out.WriteByte(byte(0x80 | (code & 0x3F)))
				} else {
					out.WriteByte(byte(0xE0 | (code >> 12)))
					out.WriteByte(byte(0x80 | ((code >> 6) & 0x3F)))
					out.WriteByte(byte(0x80 | (code & 0x3F)))
				}
			}
		default:
			return "", false, false
		}
	}
	return "", false, false
}

func (sc *scanner) readHex4() (uint32, bool) {
	if sc.i+4 > len(sc.s) {
		return 0, false
	}
	var code uint32
	for k := 0; k < 4; k++ {
		h := sc.s[sc.i]
		sc.i++
		code <<= 4
		switch {
		case h >= '0' && h <= '9':
			code |= uint32(h - '0')
		case h >= 'a' && h <= 'f':
			code |= uint32(h - 'a' + 10)
		case h >= 'A' && h <= 'F':
			code |= uint32(h - 'A' + 10)
		default:
			return 0, false
		}
	}
	return code, true
}

func (sc *scanner) number() bool {
	if sc.i < len(sc.s) && sc.s[sc.i] == '-' {
		sc.i++
	}
	if sc.i >= len(sc.s) {
		return false
	}
	if sc.s[sc.i] == '0' {
		sc.i++
	} else if sc.s[sc.i] >= '1' && sc.s[sc.i] <= '9' {
		sc.i++
		for sc.i < len(sc.s) && sc.s[sc.i] >= '0' && sc.s[sc.i] <= '9' {
			sc.i++
		}
	} else {
		return false
	}
	if sc.i < len(sc.s) && sc.s[sc.i] == '.' {
		sc.i++
		if sc.i >= len(sc.s) || sc.s[sc.i] < '0' || sc.s[sc.i] > '9' {
			return false
		}
		sc.i++
		for sc.i < len(sc.s) && sc.s[sc.i] >= '0' && sc.s[sc.i] <= '9' {
			sc.i++
		}
	}
	if sc.i < len(sc.s) && (sc.s[sc.i] == 'e' || sc.s[sc.i] == 'E') {
		sc.i++
		if sc.i < len(sc.s) && (sc.s[sc.i] == '+' || sc.s[sc.i] == '-') {
			sc.i++
		}
		if sc.i >= len(sc.s) || sc.s[sc.i] < '0' || sc.s[sc.i] > '9' {
			return false
		}
		sc.i++
		for sc.i < len(sc.s) && sc.s[sc.i] >= '0' && sc.s[sc.i] <= '9' {
			sc.i++
		}
	}
	if sc.i < len(sc.s) {
		c := sc.s[sc.i]
		if (c >= '0' && c <= '9') || c == '.' || c == 'e' || c == 'E' || c == '+' || c == '-' {
			return false
		}
	}
	return true
}

func (sc *scanner) literal(word string) bool {
	if len(sc.s)-sc.i < len(word) || sc.s[sc.i:sc.i+len(word)] != word {
		return false
	}
	sc.i += len(word)
	return true
}

func (sc *scanner) skipSpace() {
	for sc.i < len(sc.s) {
		switch sc.s[sc.i] {
		case ' ', '\t', '\n', '\r':
			sc.i++
		default:
			return
		}
	}
}

func (sc *scanner) consume(c byte) bool {
	if sc.i < len(sc.s) && sc.s[sc.i] == c {
		sc.i++
		return true
	}
	return false
}

func (sc *scanner) peek() byte {
	if sc.i < len(sc.s) {
		return sc.s[sc.i]
	}
	return 0
}

func asciiLower(s string) string {
	var b strings.Builder
	b.Grow(len(s))
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case c >= 'A' && c <= 'Z':
			b.WriteByte(c + ('a' - 'A'))
		case c == 0xC5 && i+1 < len(s) && s[i+1] == 0xBF:
			b.WriteByte('s')
			i++
		case c == 0xE2 && i+2 < len(s) && s[i+1] == 0x84 && s[i+2] == 0xAA:
			b.WriteByte('k')
			i += 2
		default:
			b.WriteByte(c)
		}
	}
	return b.String()
}
