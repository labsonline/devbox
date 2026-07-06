ui = true

api_addr = "https://vault.sandbox.testplay.io"
plugin_directory = "/usr/local/lib/openbao/plugins"

storage "file" {
  path = "/openbao/file"
}

listener "tcp" {
  tls_disable = 0
  tls_cert_file = "/openbao/certs/tls.crt"
  tls_key_file  = "/openbao/certs/tls.key"
  address = "[::]:8200"
  cluster_address = "[::]:8201"
  telemetry {
    unauthenticated_metrics_access = "true"
  }
}

# Enable userpass auth
initialize "auth" {
  request "enable-userpass" {
    operation = "update"
    path      = "sys/auth/userpass"
    data = {
      type = "userpass"
    }
  }
}

# Create an admin policy
initialize "policy" {
  request "superuser-policy" {
    operation = "update"
    path      = "sys/policies/acl/superuser"
    data = {
      policy = "path \"*\" { capabilities = [\"create\",\"read\",\"update\",\"delete\",\"list\",\"sudo\"] }"
    }
  }
}

# Create admin user with password from env var (or swap to file source)
initialize "identity" {
  request "admin-user" {
    operation = "update"
    path      = "auth/userpass/users/admin"
    data = {
      password = {
        eval_type   = "string"
        eval_source = "env"
        env_var     = "BAO_INITIAL_ADMIN_PASSWORD"
        require_present = true
      }
      token_policies = ["superuser"]
    }
  }
}
