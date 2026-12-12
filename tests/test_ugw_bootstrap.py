import importlib.util
import ipaddress
import json
import tempfile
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
try:
    bootstrap.interfaces_by_mac(interfaces, "missing", "fa:16:3e:00:00:02", ipaddress.IPv4Address("192.0.2.2"))
except RuntimeError:
    pass
else:
    raise AssertionError("A missing interface must stop bootstrap")

assert bootstrap.matches({"name": "rule", "enabled": True, "extra": 1}, {"name": "rule", "enabled": True})
assert not bootstrap.matches({"name": "rule", "enabled": False}, {"name": "rule", "enabled": True})
rules = bootstrap.load_rules()
assert [rule["name"] for rule in rules["nat"]] == ["iac-dnat-bastion", "iac-dnat-whoami", "iac-snat"]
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
