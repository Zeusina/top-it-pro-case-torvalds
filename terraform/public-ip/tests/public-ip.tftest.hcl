mock_provider "openstack" {}
mock_provider "selectel" {}

variables {
  wan = {
    description    = "Wan port for router"
    security_group = "default"
  }
}

run "create" {
  command = apply
}

run "reuse" {
  command = plan

  assert {
    condition     = output.router_wan.id == run.create.router_wan.id
    error_message = "The public port must be reused on subsequent plans."
  }
}
