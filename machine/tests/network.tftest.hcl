# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2027 Schubert Anselme <schubert@anselm.es>

mock_provider "local" {}

variables {
  output_dir           = "./out"
  hostname             = "node"
  domain               = "example.com"
  rescue_password_hash = "$6$salt$aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  ssh_authorized_keys  = ["ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIA== test"]

  network_devices = {
    eno1 = { type = "ethernet", mac = "00:00:00:00:00:01", optional = true }
    oam  = { type = "vlan", id = 10, link = "eno1", addresses = ["10.0.10.2/24"] }
  }
}

run "without_policy" {
  command = plan

  assert {
    condition     = !strcontains(local_sensitive_file.user_data.content, "90-policy.yaml") && !strcontains(local_sensitive_file.user_data.content, "netplan")
    error_message = "Nothing about a policy may be rendered."
  }

  assert {
    condition     = yamldecode(local_sensitive_file.network_config[0].content).ethernets.eno1.optional == true
    error_message = "optional must be rendered."
  }

  assert {
    condition     = !can(yamldecode(local_sensitive_file.network_config[0].content).vlans.oam.optional)
    error_message = "An unset optional must be left out."
  }
}

run "with_policy" {
  command = plan

  variables {
    network_policy = {
      oam = {
        routing_policy = [{ from = "10.0.10.2", table = 10, priority = 100 }]
        routes         = [{ to = "10.0.10.0/24", scope = "link", table = 10 }]
      }
    }
  }

  assert {
    condition = yamldecode([
      for f in yamldecode(local_sensitive_file.user_data.content)["write_files"] : f.content if f.path == "/etc/netplan/90-policy.yaml"
      ][0]).network == {
      version = 2
      vlans = {
        oam = {
          "routing-policy" = [{ from = "10.0.10.2", table = 10, priority = 100 }]
          routes           = [{ to = "10.0.10.0/24", scope = "link", table = 10 }]
        }
      }
    }
    error_message = "The policy file must hold the rules and routes under vlans."
  }

  assert {
    condition     = yamldecode(local_sensitive_file.user_data.content).runcmd[0] == ["netplan", "apply"]
    error_message = "netplan apply must run first."
  }

  assert {
    condition     = !strcontains(local_sensitive_file.network_config[0].content, "routing-policy")
    error_message = "The base network-config must not carry the policy."
  }
}

run "unknown_device" {
  command = plan

  variables {
    network_policy = { missing = { routing_policy = [{ from = "10.0.10.2", table = 10 }] } }
  }

  expect_failures = [local_sensitive_file.user_data]
}

run "bad_scope" {
  command = plan

  variables {
    network_policy = { oam = { routes = [{ to = "10.0.10.0/24", scope = "subnet" }] } }
  }

  expect_failures = [var.network_policy]
}

run "rule_without_match" {
  command = plan

  variables {
    network_policy = { oam = { routing_policy = [{ table = 10 }] } }
  }

  expect_failures = [var.network_policy]
}
