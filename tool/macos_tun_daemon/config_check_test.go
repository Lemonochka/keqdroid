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
		{"top-level api", `{"api": {"tag": "api"}}`},
		{"top-level geodata", `{"geodata": {"file": "/tmp/x"}}`},
		{"routing script", `{"routing": {"script": "a.lua"}}`},
		{"rule webhook", `{"routing": {"rules": [{"webhook": {"url": "http://x"}}]}}`},
		{"tls keyFile", `{"outbounds": [{"streamSettings": {"tlsSettings": {"certificates": [{"keyFile": "/etc/k"}]}}}]}`},
		{"tls certificateFile", `{"outbounds": [{"streamSettings": {"tlsSettings": {"certificates": [{"CertificateFile": "/etc/c"}]}}}]}`},
		{"escaped denied key", `{"outbounds": [{"\u006beyFile": "/etc/k"}]}`},
		{"non-ascii key", `{"\u0430pi": {}}`},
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
		"proxies": [{"name": "Тест узел", "type": "vless"}]
	}`
	if !MihomoConfigIsSafe(valid) {
		t.Fatal("expected valid mihomo config to pass")
	}

	for _, bad := range []string{
		`{"ntp": {"write-to-system": true}}`,
		`{"external-controller-unix": "/var/run/x.sock"}`,
		`{"External-Controller-Pipe": "\\\\.\\pipe\\x"}`,
		`{"external-controller": "0.0.0.0:9090", "secret": "s"}`,
		`{"external-controller": "127.0.0.1:9090"}`,
		`{"external-controller-tls": "127.0.0.1:9443", "secret": "s"}`,
		`{"listeners": [{"name": "hy2", "type": "hysteria2", "masquerade": "file:///"}]}`,
		`{"listeners": [{"name": "tun", "type": "tunnel", "target": "127.0.0.1:22"}]}`,
		`{"\u0077rite-to-system": true}`,
	} {
		if MihomoConfigIsSafe(bad) {
			t.Errorf("expected unsafe mihomo config to be rejected: %s", bad)
		}
	}
}
