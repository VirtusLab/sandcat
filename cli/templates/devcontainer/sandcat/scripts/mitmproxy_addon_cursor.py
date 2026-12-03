"""
Cursor-focused mitmproxy addon: network policy + secret substitution.

This variant builds on the shared :mod:`mitmproxy_addon_common` library and
adds Cursor-specific behaviour:

  - Cursor Connect streaming traffic stays opaque (no body mutation).
    Streaming detection is *path-only* (``/agent.v1.AgentService/Run*``,
    ``/aiserver.v1.RepositoryService/...``,
    ``/aiserver.v1.InferenceService/...``,
    ``/aiserver.v1.HealthService/Stream*``) — we deliberately do not honour
    a client-supplied ``content-type: application/connect+proto`` header,
    because that would let any request with the right header bypass body
    placeholder substitution and content-based leak detection.
  - Body substitution applies only to textual content types (JSON, XML,
    form-encoded, ``+json`` / ``+xml`` suffixes). Cursor's binary protobuf
    payloads are not safe to mutate by-byte, and Cursor secret placeholders
    only ride in URL/header/Basic-Auth surfaces anyway.
  - Placeholder substitution still applies to URL, headers, and Basic Auth.
  - Resolved secret values are stripped (whitespace / BOM) — common 401 cause.
  - The ``Authorization`` header is normalised after substitution.
  - Optional debug logging via the ``SANDCAT_MITM_DEBUG`` env var or setting.
"""

import os
import re

from mitmproxy import ctx, dns, http
from mitmproxy.proxy.layers import TCPLayer

from mitmproxy_addon_common import SandcatAddon as _SandcatAddonBase


class SandcatAddon(_SandcatAddonBase):
    """Cursor-specific overrides on top of the shared addon library.

    Some Cursor clients close the TLS handshake when they see the mitmproxy
    CA. ``downloads.cursor.com``, ``api2.cursor.sh``, and ``*.api5.cursor.sh``
    are relayed with the real certificate once the network rules allow the
    name and DNS has returned an address. Relayed TLS is not decrypted.
    ``CURSOR_API_KEY`` is therefore written into the agent environment as the
    real secret: the client sends that value itself.
    """

    _TLS_PASSTHROUGH_EXACT = (
        "downloads.cursor.com",
        "api2.cursor.sh",
        "api5.cursor.sh",
    )
    _API5_ZONE = "api5.cursor.sh"
    # One host expression drives both the DNS/relay check and ignore_hosts.
    # mitmproxy matches ignore_hosts with re.search against "host:port".
    _TLS_PASSTHROUGH_HOST = (
        "(?:"
        + "|".join(re.escape(host) for host in _TLS_PASSTHROUGH_EXACT)
        + r"|(?:[a-z0-9-]+\.)+"
        + re.escape(_API5_ZONE)
        + ")"
    )
    _TLS_PASSTHROUGH_IGNORE = rf"^(?:{_TLS_PASSTHROUGH_HOST}):443$"
    _DNS_A = 1
    _DNS_AAAA = 28

    def __init__(self):
        super().__init__()
        self._tls_passthrough_ips: dict[str, set[str]] = {}

    # ---------------------------------------------------------- settings hook

    def _on_settings_merged(self, merged: dict):
        env = merged.setdefault("env", {})
        raw_debug = env.pop(
            "SANDCAT_MITM_DEBUG", os.environ.get("SANDCAT_MITM_DEBUG", "")
        )
        self.debug_enabled = self._is_truthy(raw_debug)
        if self.debug_enabled:
            self._debug(
                "enabled — per-request auth/substitution logging active"
            )

    # --------------------------------------------------- secret normalization

    @staticmethod
    def _normalize_secret_value(value) -> str:
        """Strip accidental whitespace/newlines from JSON or CLI output (common 401 cause)."""
        if value is None:
            return ""
        s = str(value).strip()
        # Strip UTF-8 BOM from pasted JSON / editor exports (invisible in most UIs).
        return s.lstrip("\ufeff")

    # --------------------------------------- authorization header normalization

    def _normalize_authorization_header(self, value: str) -> str:
        """Trim token after substitution; preserve the client's Bearer scheme spelling
        (RFC 7235 is case-insensitive, but some stacks are picky)."""
        v = value.strip()
        if len(v) >= 7 and v[:7].lower() == "bearer ":
            token = v[7:].strip()
            scheme = v[:6]  # preserve e.g. Bearer / bearer / BEARER
            return f"{scheme} {token}"
        return v

    # ------------------------------------------------- TLS passthrough

    def running(self):
        current = tuple(ctx.options.ignore_hosts)
        if self._TLS_PASSTHROUGH_IGNORE in current:
            return
        ctx.options.ignore_hosts = (*current, self._TLS_PASSTHROUGH_IGNORE)
        names = ", ".join((*self._TLS_PASSTHROUGH_EXACT, f"*.{self._API5_ZONE}"))
        ctx.log.info(f"TLS passthrough (no intercept): {names}")

    def _exported_secret_value(self, name: str, entry: dict) -> str:
        # loginWithApiKey sends CURSOR_API_KEY from the environment. These
        # hosts are relayed, so the proxy never sees the bytes to substitute.
        if name == "CURSOR_API_KEY" and entry.get("value"):
            return entry["value"]
        return super()._exported_secret_value(name, entry)

    @classmethod
    def _is_tls_passthrough_host(cls, host: str) -> bool:
        return re.fullmatch(cls._TLS_PASSTHROUGH_HOST, host) is not None

    @staticmethod
    def _normalize_dns_name(name: str) -> str:
        return name.lower().rstrip(".")

    @classmethod
    def _rr_ip(cls, record) -> str | None:
        if record.type == cls._DNS_A:
            return str(record.ipv4_address)
        if record.type == cls._DNS_AAAA:
            return str(record.ipv6_address)
        return None

    def dns_response(self, flow: dns.DNSFlow):
        request = flow.request
        response = flow.response
        if request is None or response is None or request.question is None:
            return
        host = self._normalize_dns_name(request.question.name)
        if not self._is_tls_passthrough_host(host):
            return
        records = list(response.answers)
        records.extend(response.additionals)
        ips = {ip for record in records if (ip := self._rr_ip(record))}
        if ips:
            self._tls_passthrough_ips.setdefault(host, set()).update(ips)

    def _keep_raw_relay(self, nextlayer) -> bool:
        if not isinstance(nextlayer.layer, TCPLayer):
            return False
        address = nextlayer.context.server.address
        if not address:
            return False
        ip = address[0]
        for host, ips in self._tls_passthrough_ips.items():
            if ip in ips and self._is_request_allowed(None, host):
                ctx.log.info(f"TLS passthrough: {host} ({ip})")
                return True
        return False

    # ---------------------------------------- streaming detection / preparation

    @staticmethod
    def _is_cursor_host(host: str) -> bool:
        host = host.lower().rstrip(".")
        return (
            host == "cursor.sh"
            or host == "cursor.com"
            or host.endswith(".cursor.sh")
            or host.endswith(".cursor.com")
        )

    def _is_streaming_request(self, flow: http.HTTPFlow) -> bool:
        # Streaming detection is path-only by design — see module docstring.
        host = flow.request.pretty_host.lower()
        if not self._is_cursor_host(host):
            return False

        path = flow.request.path
        return (
            path.startswith("/agent.v1.AgentService/Run")
            or path.startswith("/aiserver.v1.RepositoryService/")
            or path.startswith("/aiserver.v1.InferenceService/")
            or path.startswith("/aiserver.v1.HealthService/Stream")
        )

    @staticmethod
    def _prepare_streaming_request(flow: http.HTTPFlow):
        flow.request.headers["accept-encoding"] = "identity"
        flow.request.stream = True

    # ---------------------------------------------- textual content-type gate

    @staticmethod
    def _is_textual_content_type(content_type: str | None) -> bool:
        if not content_type:
            return False
        media_type = content_type.split(";", 1)[0].strip().lower()
        return (
            media_type.startswith("text/")
            or media_type
            in {
                "application/json",
                "application/x-www-form-urlencoded",
                "application/xml",
                "application/javascript",
                "application/graphql",
            }
            or media_type.endswith("+json")
            or media_type.endswith("+xml")
        )

addons = [SandcatAddon()]
