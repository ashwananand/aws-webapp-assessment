output "app_url" {
  description = "Public URL of the application."
  value       = local.use_custom_domain ? "https://${var.domain_name}" : "https://${aws_cloudfront_distribution.main.domain_name}"
}

output "cloudfront_distribution_id" {
  value = aws_cloudfront_distribution.main.id
}

output "alb_dns_name" {
  description = "ALB DNS name (direct requests are rejected with 403 by design)."
  value       = aws_lb.main.dns_name
}

output "asg_name" {
  value = aws_autoscaling_group.app.name
}

output "ecr_repository_url" {
  value = aws_ecr_repository.app.repository_url
}

output "image_tag_parameter" {
  description = "SSM parameter CI writes the image tag to before an instance refresh."
  value       = aws_ssm_parameter.image_tag.name
}

output "db_write_endpoint" {
  description = "Where the app sends writes (RDS Proxy if enabled)."
  value       = local.db_write_endpoint
}

output "db_read_endpoints" {
  value = local.db_read_endpoints
}

output "db_master_secret_arn" {
  value = aws_db_instance.primary.master_user_secret[0].secret_arn
}

output "cache_primary_endpoint" {
  value = aws_elasticache_replication_group.main.primary_endpoint_address
}

output "static_assets_bucket" {
  value = aws_s3_bucket.static.id
}

output "dashboard_url" {
  value = "https://${local.region}.console.aws.amazon.com/cloudwatch/home?region=${local.region}#dashboards:name=${aws_cloudwatch_dashboard.main.dashboard_name}"
}