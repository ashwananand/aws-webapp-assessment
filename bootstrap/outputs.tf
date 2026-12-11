output "state_bucket" {
  value = aws_s3_bucket.state.id
}

# Paste these into GitHub -> Settings -> Secrets and variables -> Actions.
output "github_secrets" {
  value = local.github_oidc ? {
    AWS_TERRAFORM_PLAN_ROLE_ARN  = aws_iam_role.terraform_plan[0].arn
    AWS_TERRAFORM_APPLY_ROLE_ARN = aws_iam_role.terraform_apply[0].arn
    AWS_DEPLOY_ROLE_ARN          = aws_iam_role.app_deploy[0].arn
  } : null
}