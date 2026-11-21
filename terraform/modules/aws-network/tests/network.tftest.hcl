# Unit tests with a mocked AWS provider: no credentials, no API calls, no cost.
mock_provider "aws" {
  mock_data "aws_region" {
    defaults = {
      region = "eu-central-1"
      name   = "eu-central-1"
    }
  }
  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }
  # Mocked computed values are random strings by default; ARN attributes are
  # validated by the provider during apply, so give them a well-formed shape.
  mock_resource "aws_iam_role" {
    defaults = {
      arn = "arn:aws:iam::123456789012:role/platform-test-vpc-flow-logs"
    }
  }
  mock_resource "aws_cloudwatch_log_group" {
    defaults = {
      arn = "arn:aws:logs:eu-central-1:123456789012:log-group:/vpc/platform-test/flow-logs"
    }
  }
}

variables {
  name = "platform-test"
  azs  = ["eu-central-1a", "eu-central-1b", "eu-central-1c"]
  tags = { Owner = "platform" }
}

run "subnet_layout" {
  command = plan

  assert {
    condition     = output.public_subnet_cidrs == ["10.40.0.0/20", "10.40.16.0/20", "10.40.32.0/20"]
    error_message = "public subnets must be the first three /20s"
  }
  assert {
    condition     = output.private_subnet_cidrs == ["10.40.128.0/19", "10.40.160.0/19", "10.40.192.0/19"]
    error_message = "private subnets must be /19s in the upper half"
  }
  assert {
    condition     = alltrue([for s in aws_subnet.public : s.map_public_ip_on_launch == false])
    error_message = "public subnets must not auto-assign public IPs"
  }
  assert {
    condition     = aws_vpc.this.tags["Name"] == "platform-test" && aws_vpc.this.tags["Owner"] == "platform"
    error_message = "tags not merged"
  }
}

run "single_nat_default" {
  command = plan

  assert {
    condition     = length(aws_nat_gateway.this) == 1 && length(aws_eip.nat) == 1
    error_message = "single mode must create exactly one NAT gateway"
  }
  assert {
    condition     = length(aws_route.private_nat) == 3
    error_message = "every private route table needs a default route"
  }
}

run "nat_per_az" {
  command = apply

  variables {
    nat_mode = "per_az"
  }

  assert {
    condition     = length(aws_nat_gateway.this) == 3
    error_message = "per_az mode must create one NAT per AZ"
  }
  assert {
    condition     = alltrue([for i in range(3) : aws_route.private_nat[i].nat_gateway_id == aws_nat_gateway.this[i].id])
    error_message = "each private route table must use the NAT in its own AZ"
  }
}

run "no_nat" {
  command = plan

  variables {
    nat_mode = "none"
  }

  assert {
    condition     = length(aws_nat_gateway.this) == 0 && length(aws_route.private_nat) == 0
    error_message = "none mode must not create NAT gateways or default routes"
  }
}

run "s3_endpoint_uses_region" {
  command = plan

  assert {
    condition     = aws_vpc_endpoint.s3.service_name == "com.amazonaws.eu-central-1.s3"
    error_message = "S3 gateway endpoint must target the current region"
  }
}

run "eks_discovery_tags" {
  command = plan

  variables {
    eks_cluster_name = "platform"
  }

  assert {
    condition     = aws_subnet.private[0].tags["kubernetes.io/role/internal-elb"] == "1"
    error_message = "private subnets need the internal-elb tag for EKS"
  }
  assert {
    condition     = aws_subnet.public[0].tags["kubernetes.io/cluster/platform"] == "shared"
    error_message = "public subnets need the cluster tag for EKS"
  }
}

run "flow_logs_toggle" {
  command = plan

  variables {
    enable_flow_logs = false
  }

  assert {
    condition     = length(aws_flow_log.this) == 0 && length(aws_iam_role.flow_logs) == 0
    error_message = "flow logs must be optional"
  }
}

run "rejects_one_az" {
  command = plan

  variables {
    azs = ["eu-central-1a"]
  }

  expect_failures = [var.azs]
}

run "rejects_small_vpc" {
  command = plan

  variables {
    cidr_block = "10.40.0.0/24"
  }

  expect_failures = [var.cidr_block]
}
