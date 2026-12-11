# Dev: same architecture, smallest/cheapest settings.
environment = "dev"
aws_region  = "ap-south-1"

az_count           = 2
single_nat_gateway = true # one shared NAT (saves ~$33/month)

instance_type        = "t3.small"
asg_min_size         = 1
asg_desired_capacity = 1
asg_max_size         = 2

db_instance_class      = "db.t4g.micro"
db_multi_az            = false
db_read_replica_count  = 0
enable_rds_proxy       = false
db_deletion_protection = false

cache_node_type = "cache.t4g.micro"
cache_replicas  = 1

enable_waf = false
