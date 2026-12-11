# ---------------------------------------------------------------------------
# RDS PostgreSQL
#
#  primary (AZ-a) ==sync replication==> standby (AZ-b)      <- Multi-AZ: HA, not readable
#      \--async replication--> read replica(s)              <- scale reads
#  app --> RDS Proxy --> primary                            <- connection pooling
# ---------------------------------------------------------------------------

resource "aws_db_subnet_group" "main" {
  name       = local.name
  subnet_ids = aws_subnet.data[*].id
}

resource "aws_db_parameter_group" "postgres" {
  name_prefix = "${local.name}-pg${var.db_engine_version}-"
  family      = "postgres${var.db_engine_version}"

  # Per-query statistics: "which queries use the most total time?"
  parameter {
    name         = "shared_preload_libraries"
    value        = "pg_stat_statements"
    apply_method = "pending-reboot"
  }

  # Log any statement slower than 500 ms -> slow-query log in CloudWatch.
  parameter {
    name  = "log_min_duration_statement"
    value = "500"
  }

  # Log when a session waits on a lock longer than deadlock_timeout (1s).
  parameter {
    name  = "log_lock_waits"
    value = "1"
  }

  # Kill sessions that open a transaction and then go idle (they hold locks
  # and block vacuum) after 60 s.
  parameter {
    name  = "idle_in_transaction_session_timeout"
    value = "60000"
  }

  # Encrypted connections only.
  parameter {
    name         = "rds.force_ssl"
    value        = "1"
    apply_method = "pending-reboot"
  }

  lifecycle {
    create_before_destroy = true
  }
}

# Enhanced Monitoring: OS-level metrics (per-process CPU, memory, IO) every 60 s.
resource "aws_iam_role" "rds_monitoring" {
  name = "${local.name}-rds-monitoring"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "monitoring.rds.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "rds_monitoring" {
  role       = aws_iam_role.rds_monitoring.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonRDSEnhancedMonitoringRole"
}

resource "aws_db_instance" "primary" {
  identifier     = "${local.name}-db"
  engine         = "postgres"
  engine_version = var.db_engine_version
  instance_class = var.db_instance_class

  db_name  = "app"
  username = "app_admin"
  # RDS generates the password, stores it in Secrets Manager and rotates it.
  # It never appears in Terraform code, state, or CI logs.
  manage_master_user_password = true

  # gp3 storage with autoscaling: grows automatically when nearly full.
  storage_type          = "gp3"
  allocated_storage     = var.db_allocated_storage
  max_allocated_storage = var.db_max_allocated_storage
  storage_encrypted     = true

  # High availability: synchronous standby in another AZ, automatic failover
  # (DNS endpoint flips to the standby, typically 60-120 s).
  multi_az = var.db_multi_az

  db_subnet_group_name   = aws_db_subnet_group.main.name
  vpc_security_group_ids = [aws_security_group.db.id]
  publicly_accessible    = false
  parameter_group_name   = aws_db_parameter_group.postgres.name

  # Backups & maintenance in low-traffic hours (UTC).
  backup_retention_period    = var.db_backup_retention_days
  backup_window              = "03:00-04:00"
  maintenance_window         = "sun:04:30-sun:05:30"
  auto_minor_version_upgrade = true
  copy_tags_to_snapshot      = true

  deletion_protection       = var.db_deletion_protection
  skip_final_snapshot       = var.environment != "prod"
  final_snapshot_identifier = "${local.name}-db-final"

  # Observability: top SQL + wait events, OS metrics, logs to CloudWatch.
  # (Performance Insights isn't available on the tiny *.micro dev classes.)
  performance_insights_enabled          = !strcontains(var.db_instance_class, "micro")
  performance_insights_retention_period = !strcontains(var.db_instance_class, "micro") ? 7 : null
  monitoring_interval                   = 60
  monitoring_role_arn                   = aws_iam_role.rds_monitoring.arn
  enabled_cloudwatch_logs_exports       = ["postgresql", "upgrade"]

  # Changes wait for the maintenance window unless you deliberately override.
  apply_immediately = false

  depends_on = [aws_iam_role_policy_attachment.rds_monitoring]
}

# --- Read replicas: async copies that serve SELECT queries ----------------------
# Set db_read_replica_count = 1..2 as traffic grows. The app sends writes and
# read-your-own-write queries to the primary, everything else to replicas.
resource "aws_db_instance" "replica" {
  count = var.db_read_replica_count

  identifier          = "${local.name}-db-replica-${count.index + 1}"
  replicate_source_db = aws_db_instance.primary.identifier
  instance_class      = var.db_replica_instance_class

  storage_type          = "gp3"
  max_allocated_storage = var.db_max_allocated_storage
  storage_encrypted     = true

  vpc_security_group_ids = [aws_security_group.db.id]
  publicly_accessible    = false
  parameter_group_name   = aws_db_parameter_group.postgres.name

  auto_minor_version_upgrade            = true
  backup_retention_period               = 0
  skip_final_snapshot                   = true
  performance_insights_enabled          = true
  performance_insights_retention_period = 7
  monitoring_interval                   = 60
  monitoring_role_arn                   = aws_iam_role.rds_monitoring.arn
}

# --- RDS Proxy: connection pooling -----------------------------------------------
# 10 instances x 4 app workers x 10-connection pools = 400 DB connections, and
# every Postgres connection costs ~5-10 MB RAM on the DB. The proxy multiplexes
# thousands of client connections onto a small pool of real ones, and keeps
# client connections open during a Multi-AZ failover (faster recovery).
resource "aws_iam_role" "rds_proxy" {
  count = var.enable_rds_proxy ? 1 : 0
  name  = "${local.name}-rds-proxy"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "rds.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "rds_proxy" {
  count = var.enable_rds_proxy ? 1 : 0
  name  = "read-db-secret"
  role  = aws_iam_role.rds_proxy[0].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["secretsmanager:GetSecretValue"]
        Resource = aws_db_instance.primary.master_user_secret[0].secret_arn
      },
      {
        Effect    = "Allow"
        Action    = ["kms:Decrypt"]
        Resource  = "*"
        Condition = { StringEquals = { "kms:ViaService" = "secretsmanager.${local.region}.amazonaws.com" } }
      },
    ]
  })
}

resource "aws_db_proxy" "main" {
  count = var.enable_rds_proxy ? 1 : 0

  name                   = "${local.name}-proxy"
  engine_family          = "POSTGRESQL"
  role_arn               = aws_iam_role.rds_proxy[0].arn
  vpc_subnet_ids         = aws_subnet.data[*].id
  vpc_security_group_ids = [aws_security_group.db.id]
  require_tls            = true
  idle_client_timeout    = 1800

  auth {
    auth_scheme               = "SECRETS"
    iam_auth                  = "DISABLED"
    secret_arn                = aws_db_instance.primary.master_user_secret[0].secret_arn
    client_password_auth_type = "POSTGRES_SCRAM_SHA_256"
  }
}

resource "aws_db_proxy_default_target_group" "main" {
  count         = var.enable_rds_proxy ? 1 : 0
  db_proxy_name = aws_db_proxy.main[0].name

  connection_pool_config {
    max_connections_percent      = 90 # leave 10% of max_connections for admins/migrations
    max_idle_connections_percent = 50
    connection_borrow_timeout    = 120
  }
}

resource "aws_db_proxy_target" "main" {
  count                  = var.enable_rds_proxy ? 1 : 0
  db_proxy_name          = aws_db_proxy.main[0].name
  target_group_name      = aws_db_proxy_default_target_group.main[0].name
  db_instance_identifier = aws_db_instance.primary.identifier
}

locals {
  db_write_endpoint = var.enable_rds_proxy ? aws_db_proxy.main[0].endpoint : aws_db_instance.primary.address
  db_read_endpoints = var.db_read_replica_count > 0 ? aws_db_instance.replica[*].address : [local.db_write_endpoint]
}