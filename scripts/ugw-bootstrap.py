#!/usr/bin/env python3
"""Configure the lab UserGate through its XML-RPC API."""

import ipaddress
import hashlib
import json
import logging
import os
import ssl
import subprocess
import sys
import tempfile
import time
import xmlrpc.client
from datetime import datetime, timezone
from http.client import HTTPSConnection
from pathlib import Path

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
log = logging.getLogger("ugw-bootstrap")

# Enable only after verifying that future bootstrap runs can reach the MGMT API.
CLOSE_WAN_API = False

TYPES = {
    "firewall": ("v1.firewall.rules.list", "v1.firewall.rule.add", "v1.firewall.rule.update", ()),
    "nat": ("v1.traffic.rules.list", "v1.traffic.rule.add", "v1.traffic.rule.update", ()),
    "service": ("v1.libraries.services.list", "v1.libraries.service.add", "v1.libraries.service.update", ([],)),
    "backend": ("v1.reverseproxy.profiles.list", "v1.reverseproxy.profile.add", "v1.reverseproxy.profile.update", ([],)),
    "reverse": ("v1.reverseproxy.rules.list", "v1.reverseproxy.rule.add", "v1.reverseproxy.rule.update", ()),
}


def matches(actual, desired):
    if isinstance(desired, dict):
        return isinstance(actual, dict) and all(k in actual and matches(actual[k], v) for k, v in desired.items())
    if isinstance(desired, list):
        return isinstance(actual, list) and len(actual) == len(desired) and all(matches(a, b) for a, b in zip(actual, desired))
    return actual == desired


def parse_admin_ips(raw):
    ips = json.loads(raw)
    if not isinstance(ips, list) or not ips or not all(isinstance(ip, str) for ip in ips):
        raise ValueError("ADMIN_IPS must be a non-empty JSON list of IPv4 addresses or CIDRs")
    return [str(ipaddress.IPv4Network(ip, strict=False)) for ip in ips]


class Transport(xmlrpc.client.SafeTransport):
    def __init__(self, timeout):
        super().__init__(context=ssl._create_unverified_context())
        self.timeout = timeout

    def make_connection(self, host):
        if self._connection[0] == host:
            return self._connection[1]
        host, self._extra_headers, _ = self.get_host_info(host)
        connection = HTTPSConnection(host, timeout=self.timeout, context=self.context)
        self._connection = (host, connection)
        return connection

    def request(self, host, handler, request_body, verbose=False):
        # A failed mutation must not be replayed automatically.
        return self.single_request(host, handler, request_body, verbose)


class API:
    def __init__(self):
        self.host = os.environ["UGW_HOST"]
        self.password = os.environ["UGW_PASSWORD"]
        self.user = os.getenv("UGW_USERNAME", "Admin")
        self.timeout = float(os.getenv("UGW_RPC_TIMEOUT", "30"))
        self.boot_timeout = float(os.getenv("UGW_BOOT_TIMEOUT", "1200"))
        self.interval = float(os.getenv("UGW_RETRY_INTERVAL", "10"))
        if min(self.timeout, self.boot_timeout, self.interval) <= 0:
            raise ValueError("Timeouts must be positive")
        self.server = None
        self.transport = None
        self.token = None

    def call(self, method, *args):
        return getattr(self.server, method)(self.token, *args)

    def close(self):
        if self.token:
            try:
                self.call("v2.core.logout")
            except Exception:
                log.warning("Could not close the API session")
            self.token = None
        if self.transport:
            self.transport.close()

    def connect(self):
        deadline = time.monotonic() + self.boot_timeout
        while time.monotonic() < deadline:
            self.transport = Transport(min(self.timeout, max(0.1, deadline - time.monotonic())))
            self.server = xmlrpc.client.ServerProxy(
                f"https://{self.host}:{int(os.getenv('UGW_API_PORT', '4443'))}/rpc",
                transport=self.transport,
                allow_none=True,
            )
            try:
                if self.server.v2.core.node.status().get("status") != "work":
                    raise RuntimeError("Node not ready")
                session = self.server.v2.core.login(self.user, self.password, {"origin": "terraform-bootstrap"})
                self.token = session["auth_token"]
                version = session["version"]
                if version.split(".")[:3] != ["7", "4", "3"]:
                    raise ValueError(f"Expected NGFW 7.4.3, got {version}")
                self.transport.close()
                self.transport.timeout = self.timeout
                log.warning("TLS certificate verification is disabled")
                log.info("Connected to UserGate %s", version)
                return
            except ValueError:
                raise
            except (OSError, xmlrpc.client.Fault, xmlrpc.client.ProtocolError, RuntimeError) as exc:
                self.close()
                remaining = max(0, deadline - time.monotonic())
                reason = str(exc) if isinstance(exc, RuntimeError) else type(exc).__name__
                log.warning("Waiting for UserGate: %s; %.0fs remaining", reason, remaining)
                time.sleep(min(self.interval, remaining))
        raise TimeoutError("UserGate startup deadline exceeded")

    def pages(self, method, *tail):
        items = []
        while True:
            page = self.call(method, len(items), 500, {}, *tail)["items"]
            if not page:
                return items
            items.extend(page)
            if len(items) > 100000:
                raise RuntimeError("Pagination limit exceeded")

    def rows(self, kind):
        method, _, _, tail = TYPES[kind]
        return self.pages(method, *tail)

    def find(self, kind, name):
        found = [row for row in self.rows(kind) if row.get("name") == name]
        if len(found) > 1:
            raise RuntimeError(f"Duplicate {kind}: {name}")
        return found[0] if found else None

    def ensure(self, kind, desired, position=None):
        _, add, update, _ = TYPES[kind]
        name = desired["name"]
        current = self.find(kind, name)
        if current is None:
            log.info("CREATE %s", name)
            self.call(add, {**desired, "position": position} if position is not None else desired)
        elif not matches(current, desired):
            log.info("UPDATE %s", name)
            self.call(update, current["id"], desired)
        current = self.find(kind, name)
        if current is None or not matches(current, desired):
            raise RuntimeError(f"Read-back mismatch: {name}")
        return current["id"]

    def address(self, value, label=None):
        value = str(ipaddress.ip_network(value, strict=False))
        old_name = "iac-ip-" + hashlib.sha256(value.encode()).hexdigest()[:16]
        name = label or old_name
        result = self.call("v2.nlists.list", "network", 0, 100000, {})
        found = [item for item in result["items"] if item["name"] == name]
        if len(found) > 1:
            raise RuntimeError(f"Duplicate IP list: {name}")
        if not found and label:
            legacy = [item for item in result["items"] if item["name"] == old_name]
            if len(legacy) > 1:
                raise RuntimeError(f"Duplicate IP list: {old_name}")
            if legacy:
                self.call("v2.nlists.update", legacy[0]["id"], {"name": name})
                found = legacy
        if found:
            ident = found[0]["id"]
        else:
            ident = self.call("v2.nlists.add", {
                "name": name, "type": "network", "description": "IaC " + value,
                "list_type_update": "static", "schedule": "disabled", "attributes": {"threat_level": 3},
            })
        contents = self.call("v2.nlists.list.list", ident, 0, 500, {}, [])["items"]
        if not contents:
            self.call("v2.nlists.list.add", ident, {"value": value})
            contents = self.call("v2.nlists.list.list", ident, 0, 500, {}, [])["items"]
        if len(contents) != 1 or ipaddress.ip_network(contents[0]["value"], strict=False) != ipaddress.ip_network(value):
            raise RuntimeError(f"Unexpected IP list contents: {name}")
        return ["list_id", ident]

    def named_addresses(self, name, values):
        desired = {str(ipaddress.IPv4Network(value, strict=False)) for value in values}
        lists = self.call("v2.nlists.list", "network", 0, 100000, {})["items"]
        found = [item for item in lists if item["name"] == name]
        if len(found) > 1:
            raise RuntimeError(f"Duplicate IP list: {name}")
        ident = found[0]["id"] if found else self.call("v2.nlists.add", {
            "name": name, "type": "network", "description": "Managed by bootstrap",
            "list_type_update": "static", "schedule": "disabled", "attributes": {"threat_level": 3},
        })
        contents = self.call("v2.nlists.list.list", ident, 0, 500, {}, [])["items"]
        actual = {str(ipaddress.IPv4Network(item["value"], strict=False)) for item in contents}
        if actual and actual != desired:
            raise RuntimeError(f"{name} contents differ; update the list explicitly before retrying")
        for value in sorted(desired - actual):
            self.call("v2.nlists.list.add", ident, {"value": value})
        contents = self.call("v2.nlists.list.list", ident, 0, 500, {}, [])["items"]
        if {str(ipaddress.IPv4Network(item["value"], strict=False)) for item in contents} != desired:
            raise RuntimeError(f"Read-back mismatch: {name}")
        return ["list_id", ident]


def interfaces_by_mac(interfaces, mgmt_mac, dmz_mac, public_ip):
    """Resolve the three ports without relying on their names."""
    adapters = [item for item in interfaces if item.get("kind") == "adapter"]
    def find(predicate, name):
        matches = [item for item in adapters if predicate(item)]
        if len(matches) != 1:
            raise RuntimeError(f"Expected exactly one {name} interface")
        return matches[0]
    mgmt = find(lambda item: item.get("mac", "").lower() == mgmt_mac.lower(), "MGMT")
    dmz = find(lambda item: item.get("mac", "").lower() == dmz_mac.lower(), "DMZ")
    wan = find(
        lambda item: any(ipaddress.ip_interface(ip).ip == public_ip for ip in item.get("ipv4", [])),
        "WAN",
    )
    if len({mgmt["id"], dmz["id"], wan["id"]}) != 3:
        raise RuntimeError("Interfaces must be distinct")
    return mgmt, dmz, wan


def set_zone_services(api, zone_name, desired):
    zones = [zone for zone in api.call("v1.netmanager.zones.list") if zone["name"] == zone_name]
    if len(zones) != 1:
        raise RuntimeError(f"Missing or duplicate zone: {zone_name}")
    zone = zones[0]
    services = {item["service_id"]: item for item in zone["services_access"]}
    if not desired.keys() <= services.keys():
        raise RuntimeError(f"Required services are missing from zone {zone_name}")
    if any(services[key]["enabled"] != enabled for key, enabled in desired.items()):
        updated = [
            dict(item, enabled=desired[item["service_id"]]) if item["service_id"] in desired else item
            for item in zone["services_access"]
        ]
        api.call("v1.netmanager.zone.update", zone["id"], {"services_access": updated})
    actual = next(item for item in api.call("v1.netmanager.zones.list") if item["id"] == zone["id"])
    enabled = {item["service_id"]: item["enabled"] for item in actual["services_access"]}
    if any(enabled.get(key) != value for key, value in desired.items()):
        raise RuntimeError(f"Service configuration failed for zone {zone_name}")


def ensure_lab_certificate(api, public_ip):
    name = f"iac-linuxdash-{public_ip}"
    found = [cert for cert in api.pages("v2.settings.certificates.list") if cert["name"] == name]
    if len(found) > 1:
        raise RuntimeError(f"Duplicate certificate: {name}")
    if not found:
        with tempfile.TemporaryDirectory(prefix="ugw-cert-") as directory:
            cert, key = Path(directory) / "cert.pem", Path(directory) / "key.pem"
            subprocess.run(
                ["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "365",
                 "-subj", f"/CN={public_ip}", "-addext", f"subjectAltName=IP:{public_ip}",
                 "-keyout", str(key), "-out", str(cert)],
                check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            )
            api.call("v2.settings.certificate.add", {
                "name": name, "cert_data": xmlrpc.client.Binary(cert.read_bytes()),
                "key_data": xmlrpc.client.Binary(key.read_bytes()),
            })
        found = [cert for cert in api.pages("v2.settings.certificates.list") if cert["name"] == name]
    if len(found) != 1 or not found[0].get("has_private_key"):
        raise RuntimeError(f"Certificate or private key missing: {name}")
    expires = datetime.fromisoformat(str(found[0]["not_after"]).replace("Z", "+00:00"))
    if expires <= datetime.now(timezone.utc):
        raise RuntimeError(f"Certificate expired: {name}")
    return found[0]["id"]


def ensure_exporter_before_deny(api, rule):
    deny = api.find("firewall", "iac-deny-dmz-mgmt")
    current = api.find("firewall", rule["name"])
    if not deny:
        return
    if current and current["position"] > deny["position"]:
        # Insert first so the restrictive DMZ deny stays enabled throughout.
        temporary = rule["name"] + "-reorder"
        if api.find("firewall", temporary):
            raise RuntimeError(f"Remove stale temporary firewall rule: {temporary}")
        api.ensure("firewall", {**rule, "name": temporary}, position=deny["position"])
        replacement = api.find("firewall", temporary)
        api.call("v1.firewall.rule.delete", current["id"])
        api.call("v1.firewall.rule.update", replacement["id"], {"name": rule["name"]})
        current = api.find("firewall", rule["name"])
        if not current or current["position"] >= api.find("firewall", "iac-deny-dmz-mgmt")["position"]:
            raise RuntimeError(f"Failed to reorder firewall rule: {rule['name']}")


def configure(api):
    public_ip = ipaddress.IPv4Address(os.getenv("UGW_PUBLIC_IP", api.host))
    admin_ips = parse_admin_ips(os.getenv("ADMIN_IPS", '["0.0.0.0/0"]'))
    siem = str(ipaddress.IPv4Address(os.getenv("SIEM_IP", "10.10.30.12")))
    interfaces = api.pages("v1.netmanager.interfaces.list")
    mgmt, dmz, wan = interfaces_by_mac(
        interfaces,
        os.getenv("UGW_MGMT_MAC", "fa:16:3e:00:00:01"),
        os.getenv("UGW_DMZ_MAC", "fa:16:3e:00:00:02"),
        public_ip,
    )
    zones = api.call("v1.netmanager.zones.list")
    by_name = {zone["name"]: zone for zone in zones}
    for name in ("Management", "DMZ", "Untrusted"):
        if sum(zone["name"] == name for zone in zones) != 1:
            raise RuntimeError(f"Missing or duplicate zone: {name}")

    log.info("Identified interfaces: MGMT=%s DMZ=%s WAN=%s", mgmt["name"], dmz["name"], wan["name"])
    # Keep the HTTPS API reachable when the WAN interface moves to Untrusted.
    # The service settings are copied from the working Trusted bootstrap zone.
    trusted = by_name["Trusted"]
    source_services = {s["service_id"]: s for s in trusted["services_access"]}
    if 34 not in source_services or not source_services[34]["enabled"]:
        raise RuntimeError("HTTPS RPC is not enabled in the bootstrap zone")
    # NGFW 7.4.3 IDs: SNMP 2, HTTP RPC 5, console 8, SSH 14, reverse proxy 18, HTTPS RPC 34.
    set_zone_services(api, "Management", {2: False, 5: False, 8: True, 14: False, 34: True})
    set_zone_services(api, "DMZ", {2: False, 5: False, 8: False, 14: False, 34: False})
    set_zone_services(api, "Untrusted", {2: False, 5: False, 8: False, 14: False, 18: True, 34: True})
    for interface, zone in ((mgmt, "Management"), (dmz, "DMZ"), (wan, "Untrusted")):
        if interface["zone_id"] != by_name[zone]["id"]:
            api.call("v1.netmanager.interface.update", interface["node_name"], interface["name"], {
                "zone_id": by_name[zone]["id"],
            })
    actual = {item["id"]: item for item in api.pages("v1.netmanager.interfaces.list")}
    for interface, zone in ((mgmt, "Management"), (dmz, "DMZ"), (wan, "Untrusted")):
        if actual[interface["id"]]["zone_id"] != by_name[zone]["id"]:
            raise RuntimeError(f"Zone assignment failed: {interface['name']}")

    app1 = str(ipaddress.IPv4Address(os.getenv("APP1_IP", "10.10.20.11")))
    app2 = str(ipaddress.IPv4Address(os.getenv("APP2_IP", "10.10.20.12")))
    bastion = str(ipaddress.IPv4Address(os.getenv("BASTION_IP", "10.10.30.11")))
    ssh_port = int(os.getenv("BASTION_PORT", "2222"))
    if not 1 <= ssh_port <= 65535 or ssh_port in (22, 80, 443, 8001, 8081, 4040, 4443):
        raise ValueError("Invalid bastion port")
    expected = {
        "firewall": [
            "iac-bastion-ssh",
            "iac-web-egress",
            "iac-dns-egress",
            "iac-inbound-ssh",
            "iac-inbound-whoami",
            "iac-inbound-linuxdash",
            "iac-dmz-syslog",
            "iac-siem-node-exporter",
            "iac-siem-nginx-exporter",
            "iac-deny-dmz-mgmt",
            "iac-deny-all",
        ],
        "nat": ["iac-dnat-bastion", "iac-dnat-whoami", "iac-snat"],
        "reverse": ["iac-linuxdash", "iac-linuxdash-https"],
    }
    for kind, names in expected.items():
        for rule in api.rows(kind):
            if rule.get("enabled", True) and rule["name"] not in names:
                raise RuntimeError(f"Unexpected enabled {kind} rule: {rule['name']}")
    a1 = api.address(app1, "APP1")
    a2 = api.address(app2, "APP2")
    bastion_addr = api.address(bastion, "BASTION")
    public_addr = api.address(str(public_ip), "PUBLIC_IP")
    api.address("10.10.20.0/24", "DMZ_NET")
    api.address("10.10.30.0/24", "MGMT_NET")
    admin_addresses = [] if "0.0.0.0/0" in admin_ips else [api.named_addresses("ADMIN_IPS", admin_ips)]
    siem_addr = api.address(siem, "SIEM")
    def service(protocol, port):
        ident = api.ensure("service", {
            "name": f"iac-{protocol}-{port}", "description": "IaC service",
            "protocols": [{"proto": protocol, "port": str(port), "source_port": ""}],
        })
        return ["service", ident]
    ssh, http, https, dns, dns_tcp, whoami, ssh_external, syslog, redirect, node_exporter, nginx_exporter = [service(proto, port) for proto, port in (
        ("tcp", 22), ("tcp", 80), ("tcp", 443), ("udp", 53), ("tcp", 53), ("tcp", 8081), ("tcp", ssh_port), ("udp", 514), ("tcp", 8082), ("tcp", 9100), ("tcp", 9113)
    )]
    m, d, w = [by_name[name]["id"] for name in ("Management", "DMZ", "Untrusted")]
    def fw(name, src, dst, services, src_ips=(), dst_ips=(), action="accept"):
        return dict(name=name, description="Managed by bootstrap", enabled=True, action=action,
                    src_zones=src, dst_zones=dst, src_ips=list(src_ips), dst_ips=list(dst_ips),
                    services=services, users=[], src_zones_negate=False, dst_zones_negate=False,
                    src_ips_negate=False, dst_ips_negate=False, services_negate=False, log=True)
    rules = [
        fw("iac-bastion-ssh", [m], [d], [ssh], [bastion_addr], [a1, a2]),
        fw("iac-web-egress", [m, d], [w], [http, https]),
        fw("iac-dns-egress", [m, d], [w], [dns, dns_tcp]),
        fw("iac-inbound-ssh", [w], [m], [ssh], admin_addresses, [bastion_addr]),
        fw("iac-inbound-whoami", [w], [d], [whoami], [], [a2]),
        fw("iac-inbound-linuxdash", [w], [d], [http, https, redirect], admin_addresses, [a1]),
        fw("iac-dmz-syslog", [d], [m], [syslog], [], [siem_addr]),
        fw("iac-siem-node-exporter", [m], [d], [node_exporter], [siem_addr], [a1, a2]),
        fw("iac-siem-nginx-exporter", [m], [d], [nginx_exporter], [siem_addr], [a1]),
        fw("iac-deny-dmz-mgmt", [d], [m], [], action="drop"),
        fw("iac-deny-all", [], [], [], action="drop"),
    ]
    def nat(name, action, zi, zo, src, dst, services=(), **extra):
        return dict(name=name, description="Managed by bootstrap", enabled=True, action=action,
                    zone_in=zi, zone_out=zo, source_ip=src, dest_ip=dst, service=list(services), users=[], log=True,
                    gateway="", direction="input", target_snat=False, snat_target_ip="",
                    zone_in_negate=False, zone_out_negate=False, source_ip_negate=False, dest_ip_negate=False,
                    log_session_start=True, log_limit=False, log_limit_value="3/h", log_limit_burst=5,
                    scenario_rule_id=False, **extra)
    nats = [
        nat("iac-dnat-bastion", "port_mapping", [w], [], admin_addresses, [public_addr], services=[ssh_external], target_ip=bastion,
            port_mappings=[{"proto": "tcp", "src_port": ssh_port, "dst_port": 22}]),
        nat("iac-dnat-whoami", "port_mapping", [w], [], [], [public_addr], services=[whoami], target_ip=app2,
            port_mappings=[{"proto": "tcp", "src_port": 8081, "dst_port": 8081}]),
        nat("iac-snat", "nat", [m, d], [w], [], [], target_ip="", port_mappings=[]),
    ]
    for rule in rules:
        if rule["name"] in ("iac-siem-node-exporter", "iac-siem-nginx-exporter"):
            ensure_exporter_before_deny(api, rule)
        deny = api.find("firewall", "iac-deny-all") if rule["name"] in (
            "iac-inbound-linuxdash",
            "iac-dmz-syslog",
            "iac-deny-dmz-mgmt",
            "iac-siem-node-exporter",
            "iac-siem-nginx-exporter",
        ) else None
        if rule["name"] in ("iac-siem-node-exporter", "iac-siem-nginx-exporter"):
            deny = api.find("firewall", "iac-deny-dmz-mgmt") or deny
        api.ensure("firewall", rule, position=deny["position"] if deny else None)
    for rule in nats:
        api.ensure("nat", rule)
    backend = api.ensure("backend", dict(name="iac-linuxdash-backend", description="Managed by bootstrap", address=app1, port=80))
    redirect_backend = api.ensure("backend", dict(name="iac-linuxdash-redirect", description="Managed by bootstrap", address=app1, port=8082))
    reverse = dict(name="iac-linuxdash", description="Managed by bootstrap", enabled=True, src_zones=[w],
                   src_ips=admin_addresses, dst_ips=[public_addr], servers=[["profile", redirect_backend]], is_https=False,
                   ports=[80], users=[], rewrite_paths=[{"from": str(public_ip) + "/", "to": str(public_ip) + "/"}])
    api.ensure("reverse", reverse)
    certificate = ensure_lab_certificate(api, public_ip)
    ssl_profile = api.call("v2.settings.get.params", ["web_console_ssl_profile_id"])["web_console_ssl_profile_id"]
    if not ssl_profile:
        raise RuntimeError("The web console SSL profile is not configured")
    api.ensure("reverse", {**reverse, "name": "iac-linuxdash-https", "ports": [443], "is_https": True,
                           "servers": [["profile", backend]],
                           "rewrite_paths": [{"from": str(public_ip) + "/", "to": app1 + "/"}],
                           "certificate_id": certificate, "ssl_profile_id": ssl_profile})
    for kind, names in expected.items():
        actual = [row["name"] for row in api.rows(kind) if row.get("enabled", True)]
        if actual != names:
            raise RuntimeError(f"Unexpected {kind} order: {actual}")
    api.call("v2.core.session.ping")
    if CLOSE_WAN_API:
        log.warning("Closing WAN API; subsequent bootstrap requires access to the MGMT API")
        # Last operation: this can terminate the active session before a read-back.
        zone = next(z for z in api.call("v1.netmanager.zones.list") if z["name"] == "Untrusted")
        services = [dict(item, enabled=False) if item["service_id"] == 34 else item for item in zone["services_access"]]
        api.call("v1.netmanager.zone.update", zone["id"], {"services_access": services})
    log.info("UGW_READY: configuration verified")


def main():
    api = None
    try:
        api = API()
        api.connect()
        configure(api)
    except Exception as exc:
        if isinstance(exc, xmlrpc.client.Fault):
            log.error("API fault %s; inspect UserGate logs", exc.faultCode)
        else:
            log.error("%s: %s", type(exc).__name__, exc)
        return 1
    finally:
        if api:
            api.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
