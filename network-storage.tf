resource "aws_vpc" "project" {
  cidr_block           = "10.84.0.0/16"
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = { Name = var.project }
}
resource "aws_vpc" "data_hosts" {
  region               = var.data_region
  cidr_block           = "10.85.0.0/16"
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = { Name = "${var.project}-data" }
}
locals {
  host_vpc_ids = { platform = aws_vpc.project.id, data = aws_vpc.data_hosts.id }
  host_cidrs   = { platform = aws_vpc.project.cidr_block, data = aws_vpc.data_hosts.cidr_block }
}
resource "aws_internet_gateway" "project" {
  region   = local.team_regions[each.key]
  for_each = local.teams
  vpc_id   = local.host_vpc_ids[each.key]
}
resource "aws_subnet" "hosts" {
  region            = local.team_regions[each.key]
  for_each          = local.teams
  vpc_id            = local.host_vpc_ids[each.key]
  cidr_block        = cidrsubnet(local.host_cidrs[each.key], 8, 0)
  availability_zone = data.aws_availability_zones.host[each.key].names[0]
  tags              = { Name = "${var.project}-${each.key}-hosts" }
}
resource "aws_subnet" "db" {
  for_each          = local.teams
  vpc_id            = aws_vpc.project.id
  cidr_block        = cidrsubnet(aws_vpc.project.cidr_block, 8, each.value + 10)
  availability_zone = data.aws_availability_zones.available.names[each.value]
  tags              = { Name = "${var.project}-db-${each.value}" }
}
resource "aws_route_table" "outbound" {
  region   = local.team_regions[each.key]
  for_each = local.teams
  vpc_id   = local.host_vpc_ids[each.key]
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.project[each.key].id
  }
}
resource "aws_route_table_association" "hosts" {
  region         = local.team_regions[each.key]
  for_each       = local.teams
  subnet_id      = aws_subnet.hosts[each.key].id
  route_table_id = aws_route_table.outbound[each.key].id
}
resource "aws_security_group" "host" {
  region   = local.team_regions[each.key]
  for_each = local.teams
  name     = "${var.project}-${each.key}-host"
  vpc_id   = local.host_vpc_ids[each.key]
}
resource "aws_security_group" "efs" {
  region   = local.team_regions[each.key]
  for_each = local.teams
  name     = "${var.project}-${each.key}-efs"
  vpc_id   = local.host_vpc_ids[each.key]
}
resource "aws_vpc_security_group_egress_rule" "https" {
  region            = local.team_regions[each.key]
  for_each          = local.teams
  security_group_id = aws_security_group.host[each.key].id
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"
}
resource "aws_vpc_security_group_egress_rule" "nfs" {
  region                       = local.team_regions[each.key]
  for_each                     = local.teams
  security_group_id            = aws_security_group.host[each.key].id
  referenced_security_group_id = aws_security_group.efs[each.key].id
  ip_protocol                  = "tcp"
  from_port                    = 2049
  to_port                      = 2049
}
resource "aws_vpc_security_group_ingress_rule" "nfs" {
  region                       = local.team_regions[each.key]
  for_each                     = local.teams
  security_group_id            = aws_security_group.efs[each.key].id
  referenced_security_group_id = aws_security_group.host[each.key].id
  ip_protocol                  = "tcp"
  from_port                    = 2049
  to_port                      = 2049
}
resource "aws_efs_file_system" "team" {
  region         = local.team_regions[each.key]
  for_each       = local.teams
  creation_token = "${var.project}-${each.key}"
  kms_key_id     = local.kms_keys[each.key]
  encrypted      = true
  tags           = { Name = "${var.project}-${each.key}", Team = each.key }
}
resource "aws_efs_mount_target" "team" {
  region          = local.team_regions[each.key]
  for_each        = local.teams
  file_system_id  = aws_efs_file_system.team[each.key].id
  subnet_id       = aws_subnet.hosts[each.key].id
  security_groups = [aws_security_group.efs[each.key].id]
}
resource "aws_security_group" "db" {
  name        = "${var.project}-db"
  vpc_id      = aws_vpc.project.id
  description = "MySQL inbound only from the project Lambda security group"
}
resource "aws_security_group" "lambda" {
  name   = "${var.project}-lambda"
  vpc_id = aws_vpc.project.id
}
resource "aws_security_group" "secrets" {
  name   = "${var.project}-secrets-endpoint"
  vpc_id = aws_vpc.project.id
}
resource "aws_vpc_security_group_ingress_rule" "mysql" {
  security_group_id            = aws_security_group.db.id
  referenced_security_group_id = aws_security_group.lambda.id
  ip_protocol                  = "tcp"
  from_port                    = 3306
  to_port                      = 3306
}
resource "aws_vpc_security_group_egress_rule" "mysql" {
  security_group_id            = aws_security_group.lambda.id
  referenced_security_group_id = aws_security_group.db.id
  ip_protocol                  = "tcp"
  from_port                    = 3306
  to_port                      = 3306
}
resource "aws_vpc_security_group_ingress_rule" "secrets" {
  security_group_id            = aws_security_group.secrets.id
  referenced_security_group_id = aws_security_group.lambda.id
  ip_protocol                  = "tcp"
  from_port                    = 443
  to_port                      = 443
}
resource "aws_vpc_security_group_egress_rule" "secrets" {
  security_group_id            = aws_security_group.lambda.id
  referenced_security_group_id = aws_security_group.secrets.id
  ip_protocol                  = "tcp"
  from_port                    = 443
  to_port                      = 443
}
resource "aws_vpc_endpoint" "secrets" {
  vpc_id              = aws_vpc.project.id
  service_name        = "com.amazonaws.${var.region}.secretsmanager"
  vpc_endpoint_type   = "Interface"
  private_dns_enabled = true
  subnet_ids          = [for subnet in aws_subnet.db : subnet.id]
  security_group_ids  = [aws_security_group.secrets.id]
}
resource "aws_db_subnet_group" "db" {
  name       = "${var.project}-db"
  subnet_ids = [for subnet in aws_subnet.db : subnet.id]
}
resource "aws_db_instance" "leads" {
  identifier                      = "${var.project}-db"
  engine                          = "mysql"
  engine_version                  = var.db_engine_version
  instance_class                  = "db.t4g.micro"
  allocated_storage               = 20
  storage_type                    = "gp3"
  db_name                         = "leads"
  username                        = "leadadmin"
  manage_master_user_password     = true
  kms_key_id                      = local.platform_key
  master_user_secret_kms_key_id   = local.platform_key
  storage_encrypted               = true
  publicly_accessible             = false
  db_subnet_group_name            = aws_db_subnet_group.db.name
  vpc_security_group_ids          = [aws_security_group.db.id]
  backup_retention_period         = 7
  deletion_protection             = !var.allow_demo_data_deletion
  skip_final_snapshot             = var.allow_demo_data_deletion
  final_snapshot_identifier       = var.allow_demo_data_deletion ? null : "${var.project}-db-final"
  delete_automated_backups        = var.allow_demo_data_deletion
  enabled_cloudwatch_logs_exports = ["error"]
  copy_tags_to_snapshot           = true
  depends_on                      = [aws_cloudwatch_log_group.mysql]
}
resource "aws_iam_role" "host" {
  for_each           = local.teams
  name               = "${var.project}-${each.key}-host"
  assume_role_policy = jsonencode({ Version = "2012-10-17", Statement = [{ Effect = "Allow", Action = "sts:AssumeRole", Principal = { Service = "ec2.amazonaws.com" } }] })
}
resource "aws_iam_role_policy_attachment" "ssm" {
  for_each   = local.teams
  role       = aws_iam_role.host[each.key].name
  policy_arn = "arn:${local.partition}:iam::aws:policy/AmazonSSMManagedInstanceCore"
}
resource "aws_iam_role_policy" "host_logs" {
  for_each = local.teams
  role     = aws_iam_role.host[each.key].name
  policy   = jsonencode({ Version = "2012-10-17", Statement = [{ Effect = "Allow", Action = ["logs:CreateLogStream", "logs:PutLogEvents", "logs:DescribeLogStreams"], Resource = ["${aws_cloudwatch_log_group.host[each.key].arn}:*"] }, { Effect = "Allow", Action = "logs:DescribeLogGroups", Resource = "*" }] })
}
resource "aws_iam_instance_profile" "host" {
  for_each = local.teams
  name     = "${var.project}-${each.key}"
  role     = aws_iam_role.host[each.key].name
}
resource "aws_instance" "team" {
  region                      = local.team_regions[each.key]
  for_each                    = local.teams
  ami                         = data.aws_ssm_parameter.al2023[each.key].value
  instance_type               = "t3.micro"
  subnet_id                   = aws_subnet.hosts[each.key].id
  associate_public_ip_address = true
  vpc_security_group_ids      = [aws_security_group.host[each.key].id]
  iam_instance_profile        = aws_iam_instance_profile.host[each.key].name
  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
  }
  root_block_device {
    kms_key_id            = local.kms_keys[each.key]
    encrypted             = true
    volume_type           = "gp3"
    volume_size           = 10
    delete_on_termination = true
  }
  ebs_block_device {
    device_name           = "/dev/sdf"
    kms_key_id            = local.kms_keys[each.key]
    encrypted             = true
    volume_type           = "gp3"
    volume_size           = 8
    delete_on_termination = var.allow_demo_data_deletion
    tags                  = { Team = each.key, Name = "${var.project}-${each.key}-data" }
  }
  user_data = templatefile("${path.module}/ec2.sh.tftpl", {
    log_region = var.region
    efs_id     = aws_efs_file_system.team[each.key].id
    log_group  = aws_cloudwatch_log_group.host[each.key].name
  })
  user_data_replace_on_change = true
  tags                        = { Name = "${var.project}-${each.key}", Team = each.key }
  depends_on = [
    aws_route_table_association.hosts, aws_efs_mount_target.team,
    aws_vpc_security_group_egress_rule.https, aws_vpc_security_group_ingress_rule.nfs,
    aws_vpc_security_group_egress_rule.nfs, aws_iam_role_policy_attachment.ssm,
    aws_iam_role_policy.host_logs
  ]
}
