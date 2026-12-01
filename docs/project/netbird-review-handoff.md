# NetBird review follow-ups

Handoff for work left after the review of `sandcat-netbird-integration`.
The two items that had to land before merge are done and are not repeated
here. This file is excluded from the published docs build.

## Done in this branch

- A state volume with no saved peer id does not delete another account peer
  named `{dirname}-sandbox-proxy`. `netbird_replace_same_name_peer_if_needed`
  enrolls a new peer. Reconnect is unchanged when local NetBird state is
  already present.
- wg-client's dnsmasq no longer answers the mesh zone. `publish_netbird_dns`
  truncates a leftover peers file at mitmproxy startup, and the lookup is
  forwarded to mitmproxy so `dns_request` rules can allow or refuse it.

## Next

### Store the peer id, then delete only that id

Wiping the state volume now leaves the previous peer in the account. The new
peer can come up with an IP suffix on its FQDN.

After a successful enroll, write the management peer id into the NetBird
state volume. On a later enroll, delete only that id. Do not look up a peer
by `name`, `hostname`, or `dns_label`.

`netbird_mgmt_delete_peer_by_name` in
`cli/templates/devcontainer/sandcat/scripts/netbird-peer-lifecycle.sh` still
deletes by name. The enroll path does not call it. Remove it when id-based
replace exists.

### Answer only mesh names a rule allows

Mesh names resolve only when mitmproxy's own resolver can answer them after
`dns_request` allows the name. `patch_dnsmasq_from_netbird_volume` in
`cli/templates/devcontainer/sandcat/scripts/wg-client-init.sh` will still
install `host-record`, `address=`, `local=`, and `server=` lines if a peers
file contains them.

The follow-up is to answer, from inside mitmproxy and only after the rule
allows the name. Do not put mesh answers back into the dnsmasq peers file.

### Strip secrets on the devcontainer fallback copy

`_fallback_env` in
`cli/templates/devcontainer/sandcat/scripts/prepare-agent-sandcat-mount.sh`
copies the project `.sandcat` without removing `netbird_api_token` or
`netbird_enrollment_key` when the sandcat CLI cannot refresh the filtered
copy and no filtered cache exists yet. Symlinks in that copy are already
deleted. The copy is the project `.sandcat`, not `~/.config/sandcat`.

Skip those settings files when yq cannot strip them.

### Stop writing `netbird_peer_name_proxy`

`netbird_ensure_peer_name_settings` in `cli/lib/netbird.bash` writes
`.netbird_peer_name_proxy` into `.sandcat/settings.json`. Nothing reads it.
Compose uses the project name directly. `init --netbird` overwrites a value
that was already there. Stop writing the key.

## Cleanup, not blocking

- `cli/lib/netbird.bash` walks settings layers twice (`netbird_read_setting`
  and `netbird_read_setting_json`) and flattens the same `value` / `op` /
  `pass` secret shape in both yq and jq. Setup-key and API-token filling is
  repeated in `export_netbird_compose_env` and
  `netbird_prepare_enroll_credentials`.
- `start_netbird` and `supervise_netbird_daemon` in
  `netbird-peer-lifecycle.sh` only forward to `netbird_start` and
  `netbird_supervise_daemon`.
- `NETBIRD_AFTER_UP` is set to `lockdown_wt0_ingress`, which
  `maybe_start_netbird_mesh` also calls directly.
- `prepare-agent-sandcat-mount.sh` both refreshes the filtered `.sandcat`
  copy and creates `sandcat-cache-*` volumes.
- `maybe_start_netbird_mesh` in `mitmproxy-init.sh` still starts the L7
  proxy when `netbird up` fails. That is a startup choice, not a security
  fix. Leave it unless enrollment should gate mitmweb.
