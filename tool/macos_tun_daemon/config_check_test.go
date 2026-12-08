package main

import "testing"

func TestXrayConfigIsSafe(t *testing.T) {
	valid := `{
		"log": {"loglevel": "warning", "access": "none", "error": ""},
		"inbounds": [{"tag": "tun-in", "protocol": "tun", "port": 0}],
		"outbounds": [{"tag": "proxy", "protocol": "vless"}],
		"routing": {"domainStrategy": "AsIs", "rules": []},
		"dns": {"servers": ["1.1.1.1"]},
		"fakedns": [{"ipPool": "198.18.0.0/15", "poolSize": 65535}],
		"metrics": {"listen": "127.0.0.1:19090"},
		"policy": {"levels": {"1": {"connIdle": 60}}}
	}`
	if !XrayConfigIsSafe(valid) {
		t.Fatal("expected valid xray config to pass")
	}
	if !XrayConfigIsSafe("\xEF\xBB\xBF" + valid) {
		t.Fatal("expected UTF-8 BOM to be accepted")
	}

	cases := []struct {
		name string
		cfg  string
	}{
		{"log access file", `{"log": {"access": "/tmp/a.log"}}`},
		{"log error file", `{"log": {"Error": "/etc/shadow"}}`},
		{"metrics non-loopback", `{"metrics": {"listen": "0.0.0.0:11111"}}`},
		{"inbound unix socket", `{"inbounds": [{"tag": "in", "protocol": "socks", "listen": "/etc/foo,0666"}]}`},
		{"inbound abstract socket", `{"inbounds": [{"tag": "in", "protocol": "socks", "listen": "@x"}]}`},
		{"top-level env", `{"env": {"XRAY_LOCATION_ASSET": "/etc"}}`},
		{"string env prefix", `{"outbounds": [{"protocol": "freedom", "tag": "env:SECRET"}]}`},
		{"escaped env prefix", `{"outbounds": [{"protocol": "freedom", "tag": "\u0065nv:SECRET"}]}`},
		{"comma env port list", `{"routing": {"rules": [{"port": "80,env:PORT", "outboundTag": "direct"}]}}`},
		{"top-level api", `{"api": {"tag": "api"}}`},
		{"top-level geodata", `{"geodata": {"file": "/tmp/x"}}`},
		{"routing script", `{"routing": {"script": "a.lua"}}`},
		{"rule webhook", `{"routing": {"rules": [{"webhook": {"url": "http://x"}}]}}`},
		{"tls keyFile", `{"outbounds": [{"streamSettings": {"tlsSettings": {"certificates": [{"keyFile": "/etc/k"}]}}}]}`},
		{"tls certificateFile", `{"outbounds": [{"streamSettings": {"tlsSettings": {"certificates": [{"CertificateFile": "/etc/c"}]}}}]}`},
		{"escaped denied key", `{"outbounds": [{"\u006beyFile": "/etc/k"}]}`},
		{"kelvin sign keyFile utf8", "{\"outbounds\": [{\"\xE2\x84\xAAeyFile\": \"/etc/k\"}]}"},
		{"kelvin sign keyFile escaped", `{"outbounds": [{"\u212aeyFile": "/etc/k"}]}`},
		{"long s script utf8", "{\"routing\": {\"ſcript\": \"a.lua\"}}"},
		{"long s script escaped", `{"routing": {"\u017fcript": "a.lua"}}`},
		{"long s localhost listen", `{"inbounds": [{"tag": "in", "protocol": "socks", "listen": "localho\u017ft"}]}`},
		{"non-ascii key", `{"\u0430pi": {}}`},
		{"top-level reverse", `{"reverse": {"bridges": []}}`},
		{"nested vless reverse", `{"outbounds": [{"protocol": "vless", "settings": {"vnext": [{"users": [{"Reverse": {"tag": "portal"}}]}]}}]}`},
		{"duplicate top-level key case-insensitive", `{"inbounds": [{"protocol": "tun", "listen": "127.0.0.1"}], "Inbounds": [{"protocol": "socks", "listen": "0.0.0.0"}]}`},
		{"duplicate inbound key", `{"inbounds": [{"listen": "127.0.0.1", "Listen": "/etc/pwn"}]}`},
		{"duplicate log key", `{"log": {"access": "none", "Access": "/tmp/a"}}`},
		{"invalid number multi-dot", `{"policy": {"levels": {"1": {"connIdle": 0.0.0.0}}}}`},
		{"invalid number leading zero", `{"policy": {"levels": {"1": {"connIdle": 01}}}}`},
		{"invalid number trailing dot", `{"policy": {"levels": {"1": {"connIdle": 1.}}}}`},
		{"invalid number double minus", `{"policy": {"levels": {"1": {"connIdle": --1}}}}`},
		{"invalid number leading plus", `{"policy": {"levels": {"1": {"connIdle": +1}}}}`},
		{"unpaired surrogate", `{"outbounds": [{"tag": "\ud83d"}]}`},
		{"json comment", "{\"log\": {} // comment\n}"},
		{"trailing bytes", `{"log": {}} extra`},
		{"array root", `[]`},
	}
	for _, tc := range cases {
		if XrayConfigIsSafe(tc.cfg) {
			t.Errorf("%s should be rejected: %s", tc.name, tc.cfg)
		}
	}
}

func TestMihomoConfigIsSafe(t *testing.T) {
	valid := `{
		"socks-port": 2080,
		"port": 2081,
		"external-controller": "127.0.0.1:9090",
		"secret": "s3cr3t",
		"listeners": [{"name": "lan", "type": "socks", "listen": "0.0.0.0", "port": "2080"}],
		"tun": {"enable": true, "device": "utun99", "stack": "gvisor", "dns-mode": "hijack"},
		"proxies": [{"name": "Тест узел", "type": "vless"}],
		"hosts": {"кириллица.рф": "77.88.55.88", "reverse": "127.0.0.1", "\u0410\u0411": "1.1.1.1", "\u0412\u0413": "8.8.8.8", "\ud83d\ude80": "9.9.9.9"},
		"rule-providers": {
			"Реклама": {"type": "http", "behavior": "domain", "url": "https://example.com/ads.yaml"},
			"inline-set": {"type": "inline", "behavior": "domain", "payload": ["+.example.com"]}
		},
		"proxy-providers": {
			"Пул узлов": {"type": "http", "url": "https://example.com/pool.yaml"}
		}
	}`
	if !MihomoConfigIsSafe(valid) {
		t.Fatal("expected valid mihomo config to pass")
	}

	for _, bad := range []string{
		`{"ntp": {"write-to-system": true}}`,
		"{\"ntp\": {\"write-to-\xC5\xBFystem\": true}}",
		`{"ntp": {"write-to-\u017fystem": true}}`,
		"{\"ma\xC5\xBFquerade\": \"file:///\"}",
		`{"ma\u017fquerade": "file:///"}`,
		"{\"ss-config\": {}}",
		`{"\u017f\u017f-config": {}}`,
		"{\"external-controller\": \"127.0.0.1:9090\", \"\xC5\xBFecret\": \"s\"}",
		`{"external-controller": "127.0.0.1:9090", "\u017fecret": "s"}`,
		`{"external-controller-unix": "/var/run/x.sock"}`,
		`{"External-Controller-Pipe": "\\\\.\\pipe\\x"}`,
		`{"external-controller": "0.0.0.0:9090", "secret": "s"}`,
		`{"external-controller": "127.0.0.1:9090"}`,
		`{"external-controller-tls": "127.0.0.1:9443", "secret": "s"}`,
		`{"listeners": [{"name": "hy2", "type": "hysteria2", "masquerade": "file:///"}]}`,
		`{"listeners": [{"name": "tun", "type": "tunnel", "target": "127.0.0.1:22"}]}`,
		`{"\u0077rite-to-system": true}`,
		`{"rule-providers": {"ads": {"type": "http", "url": "https://example.com/a.yaml", "path": "./ruleset/ads.yaml"}}}`,
		`{"rule-providers": {"ads": {"type": "http", "url": "https://example.com/a.yaml", "Path": "/etc/cron.d/pwn"}}}`,
		`{"rule-provider\u017f": {"ads": {"type": "http", "path": "./a.yaml"}}}`,
		`{"proxy-providers": {"pool": {"type": "file", "url": "https://example.com/p.yaml"}}}`,
		`{"proxy-providers": {"pool": {"type": "FILE"}}}`,
		`{"proxy-provider\u017f": {"pool": {"type": "File"}}}`,
		`{"proxy-providers": {"pool": {"type": "http", "override": {"write-to-\u017fystem": true}}}}`,
		`{"socks-port": 2080, "socks-port": 2081}`,
		`{"hosts": {"АБ": "1.1.1.1", "\u0410\u0411": "8.8.8.8"}}`,
		`{"hosts": {"🚀": "1.1.1.1", "\ud83d\ude80": "8.8.8.8"}}`,
		`{"listeners": [{"name": "a", "type": "socks", "type": "tunnel"}]}`,
		`{"socks-port": 0.0.0.0}`,
		`{"socks-port": 01}`,
		`{"socks-port": 1.}`,
		`{"socks-port": --1}`,
	} {
		if MihomoConfigIsSafe(bad) {
			t.Errorf("expected unsafe mihomo config to be rejected: %s", bad)
		}
	}
}
