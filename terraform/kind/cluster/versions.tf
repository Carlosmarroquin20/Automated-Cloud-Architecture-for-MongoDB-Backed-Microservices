# The cluster exists only on the machine that creates it, so its state stays
# local; the path is given at init time (-backend-config=path=...), outside the
# checkout. The kind provider is a community provider, pinned exactly and
# verified by the hashes in the lock file (ADR-0038).
terraform {
  required_version = ">= 1.11.0, < 2.0.0"

  required_providers {
    kind = {
      source  = "tehcyx/kind"
      version = "0.13.0"
    }
  }

  backend "local" {}
}
