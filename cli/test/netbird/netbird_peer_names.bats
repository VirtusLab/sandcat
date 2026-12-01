#!/usr/bin/env bats

setup() {
	load test_helper
	source "$SCT_LIBDIR/netbird.bash"
	export HOME="$BATS_TEST_TMPDIR/home"
	mkdir -p "$HOME/.config/sandcat"
	PROJECT_DIR="$BATS_TEST_TMPDIR/project"
	mkdir -p "$PROJECT_DIR/.sandcat"
	cd "$PROJECT_DIR" || return 1
	SETTINGS="$PROJECT_DIR/.sandcat/settings.json"
}

teardown() {
	unstub_all
}

@test "netbird_ensure_peer_name_settings replaces a symlink instead of writing through it" {
	echo '{"keep":"yes"}' >"$BATS_TEST_TMPDIR/outside.json"
	ln -s "$BATS_TEST_TMPDIR/outside.json" "$SETTINGS"
	netbird_ensure_peer_name_settings "$SETTINGS" "myapp-sandbox"

	[[ ! -L "$SETTINGS" ]]
	run yq -r '.netbird_peer_name_proxy' "$SETTINGS"
	assert_output "myapp-sandbox-proxy"
	run yq -r '.keep' "$BATS_TEST_TMPDIR/outside.json"
	assert_output "yes"
	run yq -e '.netbird_peer_name_proxy' "$BATS_TEST_TMPDIR/outside.json"
	assert_failure
}

@test "netbird_ensure_peer_name_settings writes proxy default when key absent" {
	echo '{}' >"$SETTINGS"
	netbird_ensure_peer_name_settings "$SETTINGS" "myapp-sandbox"

	run yq -r '.netbird_peer_name_proxy' "$SETTINGS"
	assert_output "myapp-sandbox-proxy"
	run grep -F 'netbird_peer_name_proxy_peer' "$SETTINGS"
	assert_failure
}

@test "netbird_ensure_peer_name_settings refills empty string keys" {
	cat >"$SETTINGS" <<'JSON'
{"netbird_peer_name_proxy": ""}
JSON
	netbird_ensure_peer_name_settings "$SETTINGS" "myapp-sandbox"

	run yq -r '.netbird_peer_name_proxy' "$SETTINGS"
	assert_output "myapp-sandbox-proxy"
}

@test "netbird_ensure_peer_name_settings overwrites non-empty committed names" {
	cat >"$SETTINGS" <<'JSON'
{"netbird_peer_name_proxy": "victim-peer"}
JSON
	netbird_ensure_peer_name_settings "$SETTINGS" "myapp-sandbox"

	run yq -r '.netbird_peer_name_proxy' "$SETTINGS"
	assert_output "myapp-sandbox-proxy"
}

@test "netbird_ensure_peer_name_settings creates settings file when missing" {
	rm -f "$SETTINGS"
	netbird_ensure_peer_name_settings "$SETTINGS" "myapp-sandbox"
	[[ -f "$SETTINGS" ]]
	run yq -r '.netbird_peer_name_proxy' "$SETTINGS"
	assert_output "myapp-sandbox-proxy"
}
