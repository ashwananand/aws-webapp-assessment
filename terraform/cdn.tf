# ---------------------------------------------------------------------------
# Edge layer: WAF -> CloudFront -> { S3 for /static/*, ALB for everything else }
#
# Why CloudFront in front of the whole site (not just static files)?
#  - Static assets (JS/CSS/images) are served from 400+ edge locations and
#    never touch EC2 -> a big chunk of the load disappears.
#  - TLS terminates near the user -> lower latency.
#  - One place to attach WAF + automatic AWS Shield Standard (DDoS).
#  - The ALB is only reachable from CloudFront (see alb.tf / security_groups.tf).
# ---------------------------------------------------------------------------

# --- Static assets bucket (private; only CloudFront can read it) -------------
resource "aws_s3_bucket" "static" {
  bucket_prefix = "${local.name}-static-"
  force_destroy = var.environment != "prod"
}

resource "aws_s3_bucket_public_access_block" "static" {
  bucket                  = aws_s3_bucket.static.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "static" {
  bucket = aws_s3_bucket.static.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "static" {
  bucket = aws_s3_bucket.static.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_cloudfront_origin_access_control" "static" {
  name                              = "${local.name}-static"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

resource "aws_s3_bucket_policy" "static" {
  bucket = aws_s3_bucket.static.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "AllowCloudFrontOAC"
      Effect    = "Allow"
      Principal = { Service = "cloudfront.amazonaws.com" }
      Action    = "s3:GetObject"
      Resource  = "${aws_s3_bucket.static.arn}/*"
      Condition = {
        StringEquals = { "AWS:SourceArn" = aws_cloudfront_distribution.main.arn }
      }
    }]
  })
}

# --- AWS-managed CloudFront policies -----------------------------------------
data "aws_cloudfront_cache_policy" "optimized" {
  name = "Managed-CachingOptimized"
}

data "aws_cloudfront_cache_policy" "disabled" {
  name = "Managed-CachingDisabled"
}

data "aws_cloudfront_origin_request_policy" "all_viewer_except_host" {
  name = "Managed-AllViewerExceptHostHeader"
}

# --- WAF (must be in us-east-1 for CloudFront) -------------------------------
resource "aws_wafv2_web_acl" "cdn" {
  count    = var.enable_waf ? 1 : 0
  provider = aws.us_east_1

  name  = "${local.name}-cdn"
  scope = "CLOUDFRONT"

  default_action {
    allow {}
  }

  # 1. Per-IP rate limit: stops simple floods and scrapers before they reach EC2.
  rule {
    name     = "rate-limit-per-ip"
    priority = 0
    action {
      block {}
    }
    statement {
      rate_based_statement {
        limit              = var.waf_rate_limit_per_5min
        aggregate_key_type = "IP"
      }
    }
    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "rate-limit-per-ip"
      sampled_requests_enabled   = true
    }
  }

  # 2-4. AWS-managed rule groups: OWASP-style common attacks, known bad
  # inputs (e.g. Log4Shell), SQL injection.
  dynamic "rule" {
    for_each = {
      AWSManagedRulesCommonRuleSet         = 1
      AWSManagedRulesKnownBadInputsRuleSet = 2
      AWSManagedRulesSQLiRuleSet           = 3
    }
    content {
      name     = rule.key
      priority = rule.value
      override_action {
        none {}
      }
      statement {
        managed_rule_group_statement {
          name        = rule.key
          vendor_name = "AWS"
        }
      }
      visibility_config {
        cloudwatch_metrics_enabled = true
        metric_name                = rule.key
        sampled_requests_enabled   = true
      }
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "${local.name}-cdn"
    sampled_requests_enabled   = true
  }
}

# --- The distribution ----------------------------------------------------------
resource "aws_cloudfront_distribution" "main" {
  enabled         = true
  is_ipv6_enabled = true
  http_version    = "http2and3"
  comment         = "${local.name} web app"
  price_class     = var.cloudfront_price_class
  aliases         = local.use_custom_domain ? [var.domain_name] : []
  web_acl_id      = var.enable_waf ? aws_wafv2_web_acl.cdn[0].arn : null

  # Origin 1: the ALB (dynamic pages / API)
  origin {
    origin_id   = "alb"
    domain_name = local.use_custom_domain ? "origin.${var.domain_name}" : aws_lb.main.dns_name

    custom_origin_config {
      http_port              = 80
      https_port             = 443
      origin_protocol_policy = local.use_custom_domain ? "https-only" : "http-only"
      origin_ssl_protocols   = ["TLSv1.2"]
      origin_read_timeout    = 30
    }

    custom_header {
      name  = "X-Origin-Verify"
      value = random_password.origin_verify.result
    }
  }

  # Origin 2: S3 (static assets)
  origin {
    origin_id                = "static"
    domain_name              = aws_s3_bucket.static.bucket_regional_domain_name
    origin_access_control_id = aws_cloudfront_origin_access_control.static.id
  }

  # Default: dynamic content -> ALB, never cached, all headers/cookies forwarded.
  default_cache_behavior {
    target_origin_id         = "alb"
    viewer_protocol_policy   = "redirect-to-https"
    allowed_methods          = ["GET", "HEAD", "OPTIONS", "PUT", "POST", "PATCH", "DELETE"]
    cached_methods           = ["GET", "HEAD"]
    cache_policy_id          = data.aws_cloudfront_cache_policy.disabled.id
    origin_request_policy_id = data.aws_cloudfront_origin_request_policy.all_viewer_except_host.id
    compress                 = true
  }

  # /static/* -> S3, cached at the edge (use content-hashed filenames so a
  # deploy never needs a cache invalidation).
  ordered_cache_behavior {
    path_pattern           = "/static/*"
    target_origin_id       = "static"
    viewer_protocol_policy = "redirect-to-https"
    allowed_methods        = ["GET", "HEAD"]
    cached_methods         = ["GET", "HEAD"]
    cache_policy_id        = data.aws_cloudfront_cache_policy.optimized.id
    compress               = true
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    cloudfront_default_certificate = !local.use_custom_domain
    acm_certificate_arn            = local.use_custom_domain ? var.cloudfront_certificate_arn : null
    ssl_support_method             = local.use_custom_domain ? "sni-only" : null
    minimum_protocol_version       = local.use_custom_domain ? "TLSv1.2_2021" : "TLSv1"
  }

  lifecycle {
    precondition {
      condition = !local.use_custom_domain || (
        var.route53_zone_id != "" && var.alb_certificate_arn != "" && var.cloudfront_certificate_arn != ""
      )
      error_message = "domain_name requires route53_zone_id, alb_certificate_arn and cloudfront_certificate_arn."
    }
  }
}

# --- DNS (only when a custom domain is used) ---------------------------------
resource "aws_route53_record" "origin" {
  count   = local.use_custom_domain ? 1 : 0
  zone_id = var.route53_zone_id
  name    = "origin.${var.domain_name}"
  type    = "A"

  alias {
    name                   = aws_lb.main.dns_name
    zone_id                = aws_lb.main.zone_id
    evaluate_target_health = true
  }
}

resource "aws_route53_record" "app" {
  for_each = local.use_custom_domain ? toset(["A", "AAAA"]) : toset([])
  zone_id  = var.route53_zone_id
  name     = var.domain_name
  type     = each.key

  alias {
    name                   = aws_cloudfront_distribution.main.domain_name
    zone_id                = aws_cloudfront_distribution.main.hosted_zone_id
    evaluate_target_health = false
  }
}