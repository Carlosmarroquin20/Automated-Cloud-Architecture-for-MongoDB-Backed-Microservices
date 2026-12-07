# TFLint configuration shared by every Terraform root and module in this
# directory. CI and local runs use this file through an absolute --config path,
# so recursive runs apply the same rules everywhere.

config {
  # Module calls are evaluated, so values passed into local modules are checked
  # against the rules inside them.
  call_module_type = "local"
}

# Every core rule, not only the recommended preset: naming, documented
# variables and outputs, typed variables, pinned providers, and unused
# declarations are all enforced.
plugin "terraform" {
  enabled = true
  preset  = "all"
}

# Provider-aware rules (invalid instance types, AMI and region values,
# deprecated arguments). The plugin is pinned and its release signature is
# verified by TFLint when installed.
plugin "aws" {
  enabled = true
  version = "0.50.0"
  source  = "github.com/terraform-linters/tflint-ruleset-aws"
}
