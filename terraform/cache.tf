# ---------------------------------------------------------------------------
# ElastiCache (Valkey: open-source Redis fork, wire-compatible with Redis
# clients, and ~20% cheaper than ElastiCache for Redis OSS).
#
# Uses:
#   1. Session store  -> app instances are stateless, no sticky sessions needed
#   2. Cache-aside    -> hot, read-heavy query results served from memory
#                        instead of hitting PostgreSQL every time
#   3. Rate limiting / short-lived counters
#
# Primary in one AZ + replica in another, automatic failover.
# ---------------------------------------------------------------------------

resource "aws_elasticache_subnet_group" "main" {
  name       = local.name
  subnet_ids = aws_subnet.data[*].id
}

resource "aws_elasticache_replication_group" "main" {
  replication_group_id = "${local.name}-cache"
  description          = "Sessions and application cache"

  engine               = "valkey"
  engine_version       = "8.0"
  parameter_group_name = "default.valkey8"
  node_type            = var.cache_node_type
  port                 = 6379

  num_cache_clusters = var.cache_replicas
  # Dev runs a single node: pin it to the second AZ (ap-south-1b). With more
  # than one node, let ElastiCache spread them across AZs itself.
  preferred_cache_cluster_azs = var.cache_replicas == 1 ? [local.azs[1]] : null
  automatic_failover_enabled  = var.cache_replicas > 1
  multi_az_enabled            = var.cache_replicas > 1

  subnet_group_name  = aws_elasticache_subnet_group.main.name
  security_group_ids = [aws_security_group.cache.id]

  at_rest_encryption_enabled = true
  transit_encryption_enabled = true

  snapshot_retention_limit   = 1
  snapshot_window            = "02:00-03:00"
  maintenance_window         = "sun:05:30-sun:06:30"
  auto_minor_version_upgrade = true
  apply_immediately          = false
}