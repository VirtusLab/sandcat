#!/usr/bin/env bats
# Tests for mitmproxy-init.sh NetBird DNS publishing into the shared volume.

setup() {
	load "$BATS_TEST_DIRNAME/../wg-client/test_helper"
	export NB_PEER_NAME="test-proxy"
	export NETBIRD_PEER_LIFECYCLE_PATH="$SCT_TEMPLATEDIR/devcontainer/sandcat/scripts/netbird-peer-lifecycle.sh"
	# Re-source mitmproxy-init after wg-client helper (which sources wg-client-init).
	# shellcheck source=../../templates/devcontainer/sandcat/scripts/mitmproxy-init.sh
	source "$SCT_TEMPLATEDIR/devcontainer/sandcat/scripts/mitmproxy-init.sh"

	NETBIRD_DNS_DOMAIN="netbird.selfhosted"
	NETBIRD_DNS_CONF_PATH="$BATS_TEST_TMPDIR/netbird-peers.conf"
	export NETBIRD_DNS_DOMAIN NETBIRD_DNS_CONF_PATH
	rm -f "$NETBIRD_DNS_CONF_PATH"

	STATUS_JSON="$BATS_TEST_TMPDIR/netbird-status.json"
}

teardown() {
	unstub_all
}

_install_netbird_status() {
	mkdir -p "$BATS_TEST_TMPDIR/bin"
	cat >"$BATS_TEST_TMPDIR/bin/netbird" <<EOF
#!/bin/sh
cat "$STATUS_JSON"
EOF
	chmod +x "$BATS_TEST_TMPDIR/bin/netbird"
	export PATH="$BATS_TEST_TMPDIR/bin:$PATH"
}

@test "publish_netbird_dns does not give dnsmasq mesh answers" {
	# Connected peers and a zone nameserver used to become host-record=,
	# address=, local=, and server= lines. dnsmasq then answered the zone
	# itself, so mitmproxy dns_request rules never saw the lookup.
	cat >"$STATUS_JSON" <<'JSON'
{
  "dnsServers": [
	{
	  "domains": ["netbird.selfhosted"],
	  "servers": ["100.64.0.1:53"]
	}
  ],
  "peers": {
	"total": 1,
	"connected": 1,
	"details": [
	  {
		"fqdn": "test-proxy-peer.netbird.selfhosted",
		"netbirdIp": "100.79.176.190",
		"status": "Connected"
	  }
	]
  }
}
JSON
	_install_netbird_status

	publish_netbird_dns

	if [[ -f "$NETBIRD_DNS_CONF_PATH" ]]; then
		run grep -E '^(host-record|address|local|server)=' "$NETBIRD_DNS_CONF_PATH"
		assert_failure
	fi
}

@test "publish_netbird_dns clears previously published mesh answers" {
	printf '%s\n' \
		'local=/netbird.selfhosted/' \
		'host-record=peer.netbird.selfhosted,100.64.0.5' \
		'address=/peer.netbird.selfhosted/100.64.0.5' \
		'server=/netbird.selfhosted/100.64.0.1' \
		>"$NETBIRD_DNS_CONF_PATH"
	printf '%s\n' '{"peers":{"details":[{"fqdn":"peer.netbird.selfhosted","netbirdIp":"100.64.0.5"}]}}' \
		>"$STATUS_JSON"
	_install_netbird_status

	publish_netbird_dns

	run grep -E '^(host-record|address|local|server)=' "$NETBIRD_DNS_CONF_PATH"
	assert_failure
}

@test "clear_mitmproxy_health_sentinels deletes stale dns.conf and published CA first" {
	MITMPROXY_HOME="$BATS_TEST_TMPDIR/mitm-home"
	MITMPROXY_PUBLIC="$BATS_TEST_TMPDIR/mitm-public"
	mkdir -p "$MITMPROXY_HOME" "$MITMPROXY_PUBLIC"
	printf 'stale\n' >"$MITMPROXY_HOME/dns.conf"
	printf 'old-ca\n' >"$MITMPROXY_PUBLIC/mitmproxy-ca-cert.pem"

	clear_mitmproxy_health_sentinels

	[[ ! -e "$MITMPROXY_HOME/dns.conf" ]]
	[[ ! -e "$MITMPROXY_PUBLIC/mitmproxy-ca-cert.pem" ]]
}

@test "ensure_mitmweb_password persists a generated password" {
	MITMPROXY_HOME="$BATS_TEST_TMPDIR/mitm-home"
	MITMPROXY_WEB_PASSWORD_FILE="$MITMPROXY_HOME/web_password"
	mkdir -p "$MITMPROXY_HOME"

	ensure_mitmweb_password >/dev/null
	local pw
	pw=$(cat "$MITMPROXY_WEB_PASSWORD_FILE")
	[[ ${#pw} -ge 16 ]]
	ensure_mitmweb_password >/dev/null
	[[ "$(cat "$MITMPROXY_WEB_PASSWORD_FILE")" == "$pw" ]]
}

@test "install_upstream_ca_bundles copies PEMs into the trust store" {
	UPSTREAM_CA_DIR="$BATS_TEST_TMPDIR/upstream-ca"
	UPSTREAM_CA_INSTALL_DIR="$BATS_TEST_TMPDIR/ca-certificates"
	UPSTREAM_CA_CERTIFI_BUNDLE="$BATS_TEST_TMPDIR/certifi.pem"
	mkdir -p "$UPSTREAM_CA_DIR"
	printf '%s\n' '-----BEGIN CERTIFICATE-----' 'ABC' '-----END CERTIFICATE-----' \
		>"$UPSTREAM_CA_DIR/000-company.crt"
	: >"$UPSTREAM_CA_CERTIFI_BUNDLE"

	install_upstream_ca_bundles

	[[ -f "$UPSTREAM_CA_INSTALL_DIR/000-company.crt" ]]
	run grep -F 'BEGIN CERTIFICATE' "$UPSTREAM_CA_CERTIFI_BUNDLE"
	assert_success
}

@test "lockdown_wt0_ingress default-denies new INPUT on wt0" {
	local log="$BATS_TEST_TMPDIR/iptables.log"
	: >"$log"
	mkdir -p "$BATS_TEST_TMPDIR/bin"
	cat >"$BATS_TEST_TMPDIR/bin/iptables" <<EOF
#!/bin/sh
echo "\$*" >>"$log"
case "\$*" in
	*-C*) exit 1 ;;
esac
exit 0
EOF
	# unstub runs every program left in the mock bin. The function no longer
	# calls ip; this stub only has to exit 0 so teardown is quiet.
	cat >"$BATS_TEST_TMPDIR/bin/ip" <<'EOF'
#!/bin/sh
exit 0
EOF
	chmod +x "$BATS_TEST_TMPDIR/bin/iptables" "$BATS_TEST_TMPDIR/bin/ip"
	PATH="$BATS_TEST_TMPDIR/bin:$PATH" lockdown_wt0_ingress wt0

	run grep -F 'INPUT -i wt0 -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT' "$log"
	assert_success
	run grep -F 'INPUT -i wt0 -j DROP' "$log"
	assert_success
	run grep -F 'FORWARD -i wt0 -j DROP' "$log"
	assert_success
}
