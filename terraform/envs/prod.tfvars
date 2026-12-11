# Production: HA everywhere, sized for ~100 concurrent users at launch,
# able to grow to 1,000+ without any code change.
environment = "prod"
aws_region  = "ap-south-1"

az_count           = 2
single_nat_gateway = false # one NAT per AZ

# Compute: 2 x t3.medium (1 per AZ). Scales out to 10.
instance_type        = "t3.medium"
asg_min_size         = 2
asg_desired_capacity = 2
asg_max_size         = 10

# Database: non-burstable, Multi-AZ. Add replicas when reads dominate.
db_instance_class      = "db.m6g.large"
db_multi_az            = true
db_read_replica_count  = 0
enable_rds_proxy       = true
db_deletion_protection = true

cache_node_type = "cache.t4g.small"
cache_replicas  = 2

alarm_email = "" # set to your on-call address

# Optional custom domain (leave empty to use the *.cloudfront.net URL)
# domain_name                = "app.example.com"
# route53_zone_id            = "Z0123456789ABC"
# alb_certificate_arn        = "arn:aws:acm:ap-south-1:111111111111:certificate/..."  # same region as the stack
# cloudfront_certificate_arn = "arn:aws:acm:us-east-1:111111111111:certificate/..."