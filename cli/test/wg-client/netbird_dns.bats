#!/usr/bin/env bats
# Tests for volume-based NetBird DNS bridge in wg-client-init.sh.
#
# The old netbird_dns_nameserver_ip and patch_dnsmasq_for_netbird functions
# (which called `netbird status` directly on wg-client) have been replaced by
# patch_dnsmasq_from_netbird_volume, which reads records published by
# mitmproxy-init.sh into the shared mitmproxy-config volume.

setup() {
	load test_helper
	DNSMASQ_CONF="$BATS_TEST_TMPDIR/dnsmasq.conf"
	NETBIRD_PEERS_CONF="$BATS_TEST_TMPDIR/netbird-peers.conf"
	DNSMASQ_PID_FILE="$BATS_TEST_TMPDIR/dnsmasq.pid"
	export NETBIRD_PEERS_CONF DNSMASQ_PID_FILE
	printf '# existing config\nserver=1.1.1.1\n' > "$DNSMASQ_CONF"

	mkdir -p "$BATS_TEST_TMPDIR/bin"
	printf '%s\n' '#!/bin/sh' 'exit 0' > "$BATS_TEST_TMPDIR/bin/dnsmasq"
	printf '%s\n' '#!/bin/sh' 'exit 0' > "$BATS_TEST_TMPDIR/bin/dnsmasq-ready"
	chmod +x "$BATS_TEST_TMPDIR/bin/dnsmasq" "$BATS_TEST_TMPDIR/bin/dnsmasq-ready"
	export PATH="$BATS_TEST_TMPDIR/bin:$PATH"
}

teardown() {
	unstub_all
}

# ── patch_dnsmasq_from_netbird_volume ────────────────────────────────────────

@test "patch_dnsmasq_from_netbird_volume is a no-op when peers file does not exist" {
	rm -f "$NETBIRD_PEERS_CONF"
	local before
	before=$(cat "$DNSMASQ_CONF")

	run patch_dnsmasq_from_netbird_volume "$DNSMASQ_CONF"
	assert_success

	assert_equal "$(cat "$DNSMASQ_CONF")" "$before"
}

@test "patch_dnsmasq_from_netbird_volume appends address= records from volume" {
	printf 'address=/test-proxy-peer.netbird.selfhosted/100.64.0.5\n' > "$NETBIRD_PEERS_CONF"

	patch_dnsmasq_from_netbird_volume "$DNSMASQ_CONF"

	run grep -c "address=/test-proxy-peer.netbird.selfhosted/100.64.0.5" "$DNSMASQ_CONF"
	assert_output "1"
}

@test "patch_dnsmasq_from_netbird_volume appends server= forward lines from volume" {
	printf 'server=/netbird.selfhosted/100.64.0.1\n' > "$NETBIRD_PEERS_CONF"

	patch_dnsmasq_from_netbird_volume "$DNSMASQ_CONF"

	run grep -c "server=/netbird.selfhosted/100.64.0.1" "$DNSMASQ_CONF"
	assert_output "1"
}

@test "patch_dnsmasq_from_netbird_volume is idempotent — does not duplicate records" {
	printf 'address=/test-proxy-peer.netbird.selfhosted/100.64.0.5\n' > "$NETBIRD_PEERS_CONF"

	patch_dnsmasq_from_netbird_volume "$DNSMASQ_CONF"
	patch_dnsmasq_from_netbird_volume "$DNSMASQ_CONF"

	run grep -c "address=/test-proxy-peer.netbird.selfhosted/100.64.0.5" "$DNSMASQ_CONF"
	assert_output "1"
}

@test "patch_dnsmasq_from_netbird_volume replaces stale host-record IPs" {
	# Recreating proxy-peer assigns a new 100.79.x; append-only left the old
	# record first, so the agent connected to a dead mesh IP (EHOSTUNREACH/502)
	# while curl inside mitmproxy used live NetBird DNS and succeeded.
	printf 'host-record=proxy-peer.netbird.selfhosted,100.64.0.5\n' > "$NETBIRD_PEERS_CONF"
	patch_dnsmasq_from_netbird_volume "$DNSMASQ_CONF"
	printf 'host-record=proxy-peer.netbird.selfhosted,100.64.0.9\n' > "$NETBIRD_PEERS_CONF"
	rm -f "$DNSMASQ_CONF.netbird-peers.stamp"
	patch_dnsmasq_from_netbird_volume "$DNSMASQ_CONF"

	run grep -c "100.64.0.5" "$DNSMASQ_CONF"
	assert_output "0"
	run grep -c "host-record=proxy-peer.netbird.selfhosted,100.64.0.9" "$DNSMASQ_CONF"
	assert_output "1"
}

@test "patch_dnsmasq_from_netbird_volume replaces stale address= IPs" {
	printf 'address=/proxy-peer.netbird.selfhosted/100.64.0.5\n' > "$NETBIRD_PEERS_CONF"
	patch_dnsmasq_from_netbird_volume "$DNSMASQ_CONF"
	printf 'address=/proxy-peer.netbird.selfhosted/100.64.0.9\n' > "$NETBIRD_PEERS_CONF"
	rm -f "$DNSMASQ_CONF.netbird-peers.stamp"
	patch_dnsmasq_from_netbird_volume "$DNSMASQ_CONF"

	run grep -c "address=/proxy-peer.netbird.selfhosted/100.64.0.5" "$DNSMASQ_CONF"
	assert_output "0"
	run grep -c "address=/proxy-peer.netbird.selfhosted/100.64.0.9" "$DNSMASQ_CONF"
	assert_output "1"
}

@test "patch_dnsmasq_from_netbird_volume merges again when the config lost its NetBird block" {
	printf 'host-record=peer.netbird.selfhosted,100.64.0.5\n' > "$NETBIRD_PEERS_CONF"
	patch_dnsmasq_from_netbird_volume "$DNSMASQ_CONF"
	printf '# rewritten by write_dnsmasq_conf\nserver=1.1.1.1\n' > "$DNSMASQ_CONF"
	patch_dnsmasq_from_netbird_volume "$DNSMASQ_CONF"

	run grep -c "host-record=peer.netbird.selfhosted,100.64.0.5" "$DNSMASQ_CONF"
	assert_output "1"
}

@test "patch_dnsmasq_from_netbird_volume skips lines that are not dnsmasq directives" {
	printf 'host-record=peer.netbird.selfhosted,100.64.0.5\nsome-random-line\n# comment\n' > "$NETBIRD_PEERS_CONF"

	patch_dnsmasq_from_netbird_volume "$DNSMASQ_CONF"

	run grep -c "some-random-line" "$DNSMASQ_CONF"
	assert_output "0"

	run grep -c "# comment" "$DNSMASQ_CONF"
	assert_output "0"
}

@test "patch_dnsmasq_from_netbird_volume handles multiple records" {
	{
		printf 'server=/netbird.selfhosted/100.64.0.1\n'
		printf 'address=/peer-a.netbird.selfhosted/100.64.0.5\n'
		printf 'address=/peer-b.netbird.selfhosted/100.64.0.6\n'
	} > "$NETBIRD_PEERS_CONF"

	patch_dnsmasq_from_netbird_volume "$DNSMASQ_CONF"

	run grep -c "address=" "$DNSMASQ_CONF"
	assert_output "2"

	run grep -c "server=/netbird.selfhosted" "$DNSMASQ_CONF"
	assert_output "1"
}

@test "patch_dnsmasq_from_netbird_volume does not start dnsmasq before it is listening" {
	printf 'address=/test-proxy-peer.netbird.selfhosted/100.64.0.5\n' > "$NETBIRD_PEERS_CONF"
	local restarts="$BATS_TEST_TMPDIR/dnsmasq.restarts"
	: >"$restarts"
	dnsmasq-ready() { return 1; }
	restart_dnsmasq() { echo restart >>"$restarts"; }

	patch_dnsmasq_from_netbird_volume "$DNSMASQ_CONF"

	run grep -c "address=/test-proxy-peer.netbird.selfhosted/100.64.0.5" "$DNSMASQ_CONF"
	assert_output "1"
	assert_equal "$(cat "$restarts")" ""
}

@test "wg-client-init restarts dnsmasq when NetBird peers volume changes" {
	run grep -F 'peers_mtime' "$WG_CLIENT_INIT"
	assert_success
	run grep -F 'restart_dnsmasq "$conf"' "$WG_CLIENT_INIT"
	assert_success
}

@test "wg-client-init restarts dnsmasq instead of SIGHUP reload" {
	run grep -F 'restart_dnsmasq' "$WG_CLIENT_INIT"
	assert_success
	run grep -F 'reload_dnsmasq_sighup' "$WG_CLIENT_INIT"
	assert_failure
	run grep -F 'pgrep -x dnsmasq' "$WG_CLIENT_INIT"
	assert_failure
	run grep -F -- '--pid-file="$DNSMASQ_PID_FILE"' "$WG_CLIENT_INIT"
	assert_success
}

@test "patch_dnsmasq_from_netbird_volume skips merge when peers mtime is unchanged" {
	printf 'address=/test-proxy-peer.netbird.selfhosted/100.64.0.5\n' > "$NETBIRD_PEERS_CONF"
	patch_dnsmasq_from_netbird_volume "$DNSMASQ_CONF"
	local before
	before=$(cat "$DNSMASQ_CONF")

	patch_dnsmasq_from_netbird_volume "$DNSMASQ_CONF"

	assert_equal "$(cat "$DNSMASQ_CONF")" "$before"
}

@test "restart_dnsmasq does not start a second process if the old one is still listening" {
	rm -f "$DNSMASQ_PID_FILE"
	dnsmasq-ready() { return 0; }
	local started="$BATS_TEST_TMPDIR/dnsmasq.started"
	: >"$started"
	dnsmasq() { echo started >>"$started"; }

	run restart_dnsmasq "$DNSMASQ_CONF"
	assert_success
	assert_equal "$(cat "$started")" ""
}
