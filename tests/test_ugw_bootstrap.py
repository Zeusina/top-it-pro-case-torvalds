import ast
import importlib.util
import ipaddress
import json
import subprocess
import tempfile
import xmlrpc.client
from pathlib import Path

spec = importlib.util.spec_from_file_location(
    "ugw_bootstrap", Path(__file__).resolve().parents[1] / "scripts" / "ugw-bootstrap.py"
)
bootstrap = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bootstrap)

interfaces = [
    {"id": "p2", "name": "port2", "kind": "adapter", "mac": "fa:16:3e:94:1c:cb", "ipv4": ["192.0.2.2/24"]},
    {"id": "p0", "name": "port0", "kind": "adapter", "mac": "fa:16:3e:00:00:01", "ipv4": []},
    {"id": "p1", "name": "port1", "kind": "adapter", "mac": "fa:16:3e:00:00:02", "ipv4": []},
]
result = bootstrap.interfaces_by_mac(
    interfaces, "FA:16:3E:00:00:01", "fa:16:3e:00:00:02", ipaddress.IPv4Address("192.0.2.2")
)
assert [item["id"] for item in result] == ["p0", "p1", "p2"]
assert bootstrap.interface_ipv4({"name": "port0", "ipv4": ["10.10.30.1/24"]}) == "10.10.30.1"
try:
    bootstrap.interface_ipv4({"name": "port0", "ipv4": []})
except RuntimeError:
    pass
else:
    raise AssertionError("A missing interface address must stop bootstrap")
try:
    bootstrap.interfaces_by_mac(interfaces, "missing", "fa:16:3e:00:00:02", ipaddress.IPv4Address("192.0.2.2"))
except RuntimeError:
    pass
else:
    raise AssertionError("A missing interface must stop bootstrap")

assert bootstrap.matches({"name": "rule", "enabled": True, "extra": 1}, {"name": "rule", "enabled": True})
assert not bootstrap.matches({"name": "rule", "enabled": False}, {"name": "rule", "enabled": True})


class ZoneAPI:
    def __init__(self, names):
        self.zones = [{"id": i + 1, "name": name, "services_access": [{"service_id": 34, "enabled": True}]}
                      for i, name in enumerate(names)]
        self.updates = 0

    def call(self, method, *args):
        if method == "v1.netmanager.zones.list":
            return [dict(zone) for zone in self.zones]
        assert method == "v1.netmanager.zone.update"
        zone_id, changes = args
        next(zone for zone in self.zones if zone["id"] == zone_id).update(changes)
        self.updates += 1


zones = ZoneAPI(["Trusted", "Untrusted"])
assert bootstrap.ensure_wan_zone(zones)["id"] == 2
assert bootstrap.ensure_wan_zone(zones)["name"] == "WAN"
assert zones.updates == 1
for names in (["Trusted"], ["Untrusted", "WAN"], ["Untrusted", "Untrusted"]):
    zones = ZoneAPI(names)
    try:
        bootstrap.ensure_wan_zone(zones)
    except RuntimeError:
        assert zones.updates == 0
    else:
        raise AssertionError("Ambiguous WAN zone must stop bootstrap")

tree = ast.parse((Path(__file__).resolve().parents[1] / "scripts" / "ugw-bootstrap.py").read_text())
whoami_profile = next(
    node for node in ast.walk(tree)
    if isinstance(node, ast.Call) and isinstance(node.func, ast.Name) and node.func.id == "dict"
    and any(kw.arg == "name" and isinstance(kw.value, ast.Constant)
            and kw.value.value == "iac-whoami-backend" for kw in node.keywords)
)
assert any(kw.arg == "is_tproxy" and isinstance(kw.value, ast.Constant) and kw.value.value is True
           for kw in whoami_profile.keywords)

class FailingServer:
    def __getattr__(self, method):
        def fail(*args):
            raise xmlrpc.client.Fault(111, "invalid field")
        return fail

fake_api = object.__new__(bootstrap.API)
fake_api.server = FailingServer()
fake_api.token = "secret-token"
try:
    fake_api.call("v1.snmp.rule.add", {"password": "secret-password"})
except xmlrpc.client.Fault as exc:
    assert exc.faultCode == 111
else:
    raise AssertionError("API errors must propagate")


class TimeoutServer:
    def __init__(self):
        self.calls = 0

    def __getattr__(self, method):
        def request(*args):
            self.calls += 1
            if self.calls < 3 or method.endswith(".add"):
                raise TimeoutError("read timed out")
            return "ok"
        return request


class FakeTransport:
    def close(self):
        pass


fake_api.server = TimeoutServer()
fake_api.transport = FakeTransport()
fake_api.interval = 0
assert fake_api.call("v1.firewall.rules.list") == "ok"
assert fake_api.server.calls == 3
fake_api.server = TimeoutServer()
assert fake_api.call("v2.settings.get.params", []) == "ok"
assert fake_api.server.calls == 3


class DisconnectedServer:
    def __init__(self):
        self.calls = 0

    def __getattr__(self, method):
        def request(*args):
            self.calls += 1
            if self.calls == 1:
                raise ConnectionResetError("connection reset")
            return "ok"
        return request


fake_api.server = DisconnectedServer()
assert fake_api.call("v1.firewall.rules.list") == "ok"
assert fake_api.server.calls == 2
fake_api.server = TimeoutServer()
try:
    fake_api.call("v1.firewall.rule.add", {})
except TimeoutError:
    assert fake_api.server.calls == 1
else:
    raise AssertionError("Mutations must not be retried after a timeout")

rules = bootstrap.load_rules()
firewall_names = [rule["name"] for rule in rules["firewall"]]
assert firewall_names.index("iac-proxy-linuxdash") < firewall_names.index("iac-deny-all")
assert firewall_names.index("iac-proxy-grafana") < firewall_names.index("iac-deny-all")
assert next(rule for rule in rules["firewall"] if rule["name"] == "iac-proxy-linuxdash") == {
    "name": "iac-proxy-linuxdash", "src": ["$wan"], "dst": ["$dmz"], "services": ["$http"],
    "src_ips": ["$ugw_dmz_addr"], "dst_ips": ["$app1_addr"],
}
assert next(rule for rule in rules["firewall"] if rule["name"] == "iac-proxy-grafana") == {
    "name": "iac-proxy-grafana", "src": ["$wan"], "dst": ["$mgmt"], "services": ["$grafana"],
    "src_ips": ["$ugw_mgmt_addr"], "dst_ips": ["$monitoring_addr"],
}
assert firewall_names[-4:] == ["iac-siem-node-exporter", "iac-siem-nginx-exporter", "iac-deny-dmz-mgmt", "iac-deny-all"]
assert [rule["name"] for rule in rules["nat"]] == ["iac-dnat-bastion", "iac-snat"]
assert [rule["name"] for rule in rules["reverse"]] == ["iac-linuxdash", "iac-whoami-https", "iac-grafana-https", "iac-linuxdash-https", "iac-root-https"]
assert rules["reverse"][1]["src_ips"] == []
assert all(rule["src_ips"] == "$admin_addresses" for rule in rules["reverse"][2:4])
assert rules["reverse"][-1]["src_ips"] == []
assert all(mapping["src_port"] not in (8080, 8081, 8082) for rule in rules["nat"] for mapping in rule["port_mappings"])
assert rules["reverse"][-1]["servers"] == [["profile", "$redirect_backend"]]
assert rules["reverse"][-1]["rewrite_paths"] == [{"from": "$public_path", "to": "$root_redirect_path"}]
assert bootstrap.resolve_rule({"src": ["$wan"], "ports": [80]}, {"wan": 3}) == {"src": [3], "ports": [80]}


with tempfile.TemporaryDirectory() as directory:
    config = Path(directory) / "rules.json"
    rules["firewall"][0]["src"] = ["$unknown"]
    config.write_text(json.dumps(rules))
    try:
        bootstrap.load_rules(config)
    except ValueError:
        pass
    else:
        raise AssertionError("Invalid rule references must be rejected before connecting")
with tempfile.TemporaryDirectory() as directory:
    cert, key = Path(directory) / "cert.pem", Path(directory) / "key.pem"
    subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
                    "-subj", "/CN=example.com", "-addext", "subjectAltName=DNS:example.com",
                    "-keyout", str(key), "-out", str(cert)], check=True, capture_output=True)
    class FakeCertificates:
        def __init__(self):
            self.items = []
        def pages(self, method):
            return self.items
        def call(self, method, data):
            self.items.append({"name": data["name"], "id": 42, "has_private_key": True})
    cert_api = FakeCertificates()
    assert bootstrap.ensure_domain_certificate(cert_api, "example.com", cert, key) == 42
    assert bootstrap.ensure_domain_certificate(cert_api, "example.com", cert, key) == 42
    assert len(cert_api.items) == 1
    try:
        bootstrap.ensure_domain_certificate(cert_api, "other.example.com", cert, key)
    except subprocess.CalledProcessError:
        pass
    else:
        raise AssertionError("Certificates for another hostname must be rejected")
assert bootstrap.parse_admin_ips('["192.0.2.7", "198.51.100.8/24"]') == ["192.0.2.7/32", "198.51.100.0/24"]
for invalid in ('[]', '["::/0"]', '"0.0.0.0/0"'):
    try:
        bootstrap.parse_admin_ips(invalid)
    except ValueError:
        pass
    else:
        raise AssertionError("Invalid administrator CIDRs must be rejected")


class FakeAPI:
    def __init__(self):
        self.added = None

    def find(self, kind, name):
        return self.added

    def call(self, method, payload):
        self.added = {"id": 42, **payload}


fake = FakeAPI()
assert bootstrap.API.ensure(fake, "firewall", {"name": "allow"}, position=13) == 42
assert fake.added["position"] == 13


class FakeFirewall:
    def __init__(self):
        self.rules = [{"id": 1, "name": "iac-deny-dmz-mgmt"}, {"id": 2, "name": "exporter"}]

    def find(self, kind, name):
        for position, rule in enumerate(self.rules, 1):
            if rule["name"] == name:
                return {**rule, "position": position}

    def ensure(self, kind, rule, position):
        self.rules.insert(position - 1, {"id": 3, **rule})

    def call(self, method, ident, *args):
        assert self.find("firewall", "iac-deny-dmz-mgmt")
        if method == "v1.firewall.rule.delete":
            self.rules = [rule for rule in self.rules if rule["id"] != ident]
        else:
            assert method == "v1.firewall.rule.update"
            next(rule for rule in self.rules if rule["id"] == ident).update(args[0])


firewall = FakeFirewall()
bootstrap.ensure_exporter_before_deny(firewall, {"name": "exporter"})
bootstrap.ensure_exporter_before_deny(firewall, {"name": "exporter"})
assert [rule["name"] for rule in firewall.rules] == ["exporter", "iac-deny-dmz-mgmt"]


class FakeZones:
    def __init__(self):
        self.zone = {"id": 3, "name": "Untrusted", "services_access": [
            {"service_id": 8, "enabled": True, "allowed_ips": []},
            {"service_id": 18, "enabled": False, "allowed_ips": []},
        ]}
        self.updates = 0

    def call(self, method, *args):
        if method == "v1.netmanager.zones.list":
            return [self.zone]
        assert method == "v1.netmanager.zone.update"
        self.zone["services_access"] = args[1]["services_access"]
        self.updates += 1


zones = FakeZones()
bootstrap.set_zone_services(zones, "Untrusted", {8: False, 18: True})
bootstrap.set_zone_services(zones, "Untrusted", {8: False, 18: True})
assert zones.updates == 1
assert [(item["service_id"], item["enabled"]) for item in zones.zone["services_access"]] == [(8, False), (18, True)]

class MonitoringAPI:
    def __init__(self):
        self.zone = {"id": 3, "name": "Management", "services_access": [
            {"service_id": 2, "enabled": False, "allowed_ips": []},
            {"service_id": 34, "enabled": True, "allowed_ips": []},
        ]}
        self.calls = []
    def pages(self, method):
        return []
    def address(self, value, label):
        assert value == "10.10.30.12" and label == "SIEM"
        return ["list_id", 42]
    def call(self, method, *args):
        self.calls.append((method, args))
        if method == "v1.snmp.rule.events":
            return ["cpu"]
        if method == "v1.statistics.logexport.rules.list":
            return []
        if method == "v1.netmanager.zones.list":
            return [self.zone]
        if method == "v1.netmanager.zone.update":
            self.zone["services_access"] = args[1]["services_access"]
        if method == "v1.snmp.security.profile.add":
            return 7

monitoring = MonitoringAPI()
bootstrap.configure_monitoring(monitoring, "10.10.30.12", "auth-password", "priv-password")
assert monitoring.zone["services_access"][0] == {"service_id": 2, "enabled": True, "allowed_ips": [["ip", "10.10.30.12"]]}
assert any(method == "v1.snmp.rule.add" and args[0]["version"] == 3 and args[0]["enabled_query"] for method, args in monitoring.calls)
assert any(method == "v1.statistics.logexport.rule.add" and args[0]["transport"]["target"] == "10.10.30.12" for method, args in monitoring.calls)
bootstrap.configure_monitoring(monitoring, "10.10.30.12", "auth-password", "priv-password")
assert sum(method == "v1.netmanager.zone.update" for method, args in monitoring.calls) == 1
