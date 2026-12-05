# Offline tests of the application stack's security defaults. Data sources that
# would call AWS are overridden, so the plan needs no credentials or backend.

provider "aws" {
  region                      = "us-east-1"
  access_key                  = "offline"
  secret_key                  = "offline"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
}

override_data {
  target = data.aws_caller_identity.current
  values = {
    account_id = "111122223333"
  }
}

override_data {
  target = data.aws_ami.al2023
  values = {
    id = "ami-0123456789abcdef0"
  }
}

override_data {
  target = module.network.data.aws_availability_zones.available
  values = {
    names = ["us-east-1a"]
  }
}

run "instance_role_carries_the_workload_boundary" {
  command = plan

  assert {
    condition     = module.security.instance_role_permissions_boundary == "arn:aws:iam::111122223333:policy/mongodb-microservice-workload-boundary"
    error_message = "The instance role must carry the boundary the CI apply role requires."
  }
}

run "boundary_can_be_disabled_outside_ci" {
  command = plan

  variables {
    workload_boundary_enabled = false
  }

  assert {
    condition     = module.security.instance_role_permissions_boundary == null
    error_message = "Disabling the boundary must leave the role without one."
  }
}

run "host_defaults_stay_closed" {
  command = plan

  assert {
    condition     = module.compute.metadata_http_tokens == "required"
    error_message = "IMDSv2 must be required."
  }

  assert {
    condition     = alltrue([for rule in module.security.ingress_ports : rule != 22])
    error_message = "SSH must stay closed by default."
  }
}
