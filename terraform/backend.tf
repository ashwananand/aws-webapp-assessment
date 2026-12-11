# Remote state: stored in S3, encrypted, versioned, with S3-native locking.
# Values are supplied per environment so the same code serves dev and prod:
#
#   terraform init -backend-config=envs/prod.s3.tfbackend
#
# The state bucket itself is created once, by hand or by a tiny bootstrap
# stack (chicken-and-egg: Terraform can't store state in a bucket it hasn't made yet).
terraform {
  backend "s3" {}
}