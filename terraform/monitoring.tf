# Monitoring with CloudWatch (REQ-NCA-P3-05, P3-11): HR API logs, metrics from the logs, alarms and one dashboard.
# Every alarm is linked to a risk and publishes to the same SNS topic as the budget alerts.

locals {
  metrics_namespace = "Innovatech/HRPortal"
  workflows = {
    onboarding  = aws_sfn_state_machine.onboarding.arn
    offboarding = aws_sfn_state_machine.offboarding.arn
  }
  nodes = {
    k3s-server = aws_instance.server.id
    k3s-agent  = aws_instance.agent.id
  }
}

# ---------- HR API logs (shipped by Fluent Bit, see k8s/monitoring) ----------

resource "aws_cloudwatch_log_group" "hr_api" {
  name              = "/${var.project}/hr-api"
  retention_in_days = 30
  tags              = { CostCenter = "platform" }
}

resource "aws_iam_role_policy" "node_logs" {
  name = "ship-hr-api-logs"
  role = aws_iam_role.node.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid      = "WriteHrApiLogs"
      Effect   = "Allow"
      Action   = ["logs:CreateLogStream", "logs:PutLogEvents", "logs:DescribeLogStreams"]
      Resource = ["${aws_cloudwatch_log_group.hr_api.arn}:*"]
    }]
  })
}

# Metrics from the JSON request log of the HR API.
resource "aws_cloudwatch_log_metric_filter" "api" {
  for_each = {
    ApiRequests     = "{ $.event = \"request\" }"
    ApiServerErrors = "{ $.event = \"request\" && $.status >= 500 }"
    ApiRefused      = "{ $.event = \"request\" && ($.status = 401 || $.status = 403) }"
  }
  name           = each.key
  log_group_name = aws_cloudwatch_log_group.hr_api.name
  pattern        = each.value

  metric_transformation {
    name          = each.key
    namespace     = local.metrics_namespace
    value         = "1"
    default_value = "0"
  }
}

# ---------- Alarms ----------

resource "aws_cloudwatch_metric_alarm" "workflow_failed" {
  for_each            = local.workflows
  alarm_name          = "${var.project}-${each.key}-failed"
  alarm_description   = "A ${each.key} workflow failed: an employee may have no access, or a former employee may still have it."
  namespace           = "AWS/States"
  metric_name         = "ExecutionsFailed"
  dimensions          = { StateMachineArn = each.value }
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = 1
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
}

resource "aws_cloudwatch_metric_alarm" "api_errors" {
  alarm_name          = "${var.project}-api-errors"
  alarm_description   = "The HR API returned 5 or more server errors in 5 minutes: HR cannot use the portal."
  namespace           = local.metrics_namespace
  metric_name         = "ApiServerErrors"
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = 5
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
}

resource "aws_cloudwatch_metric_alarm" "db_storage" {
  alarm_name          = "${var.project}-db-storage-low"
  alarm_description   = "Less than 2 GB free storage on the employee database."
  namespace           = "AWS/RDS"
  metric_name         = "FreeStorageSpace"
  dimensions          = { DBInstanceIdentifier = aws_db_instance.hr.identifier }
  statistic           = "Minimum"
  period              = 300
  evaluation_periods  = 1
  comparison_operator = "LessThanThreshold"
  threshold           = 2000000000
  alarm_actions       = [aws_sns_topic.alerts.arn]
}

resource "aws_cloudwatch_metric_alarm" "db_cpu" {
  alarm_name          = "${var.project}-db-cpu-high"
  alarm_description   = "Database CPU above 80 percent for 10 minutes."
  namespace           = "AWS/RDS"
  metric_name         = "CPUUtilization"
  dimensions          = { DBInstanceIdentifier = aws_db_instance.hr.identifier }
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 2
  comparison_operator = "GreaterThanThreshold"
  threshold           = 80
  alarm_actions       = [aws_sns_topic.alerts.arn]
}

resource "aws_cloudwatch_metric_alarm" "node_cpu" {
  for_each            = local.nodes
  alarm_name          = "${var.project}-${each.key}-cpu-high"
  alarm_description   = "CPU of ${each.key} above 85 percent for 10 minutes."
  namespace           = "AWS/EC2"
  metric_name         = "CPUUtilization"
  dimensions          = { InstanceId = each.value }
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 2
  comparison_operator = "GreaterThanThreshold"
  threshold           = 85
  alarm_actions       = [aws_sns_topic.alerts.arn]
}

locals {
  alarm_arns = concat(
    [for a in aws_cloudwatch_metric_alarm.workflow_failed : a.arn],
    [aws_cloudwatch_metric_alarm.api_errors.arn, aws_cloudwatch_metric_alarm.db_storage.arn, aws_cloudwatch_metric_alarm.db_cpu.arn],
    [for a in aws_cloudwatch_metric_alarm.node_cpu : a.arn],
  )
}

# ---------- Dashboard ----------

resource "aws_cloudwatch_dashboard" "platform" {
  dashboard_name = "${var.project}-platform"
  dashboard_body = jsonencode({
    # Keep the period of each widget instead of the automatic period of the dashboard.
    periodOverride = "inherit"
    widgets = [
      {
        type       = "text", x = 0, y = 0, width = 24, height = 1,
        properties = { markdown = "## Innovatech HR platform: every alarm is linked to a risk. Budget alerts: AWS Budgets (50 USD)." }
      },
      # Row 1: service health at a glance
      {
        type       = "alarm", x = 0, y = 1, width = 8, height = 6,
        properties = { title = "Alarm status", alarms = local.alarm_arns }
      },
      {
        type = "metric", x = 8, y = 1, width = 8, height = 6,
        properties = {
          title                = "Failed workflows (selected time range)", view = "singleValue", region = var.region, stat = "Sum", period = 300,
          setPeriodToTimeRange = true,
          metrics              = [for k, v in local.workflows : ["AWS/States", "ExecutionsFailed", "StateMachineArn", v, { label = k }]]
        }
      },
      {
        type = "metric", x = 16, y = 1, width = 8, height = 6,
        properties = {
          title                = "Succeeded workflows (selected time range)", view = "singleValue", region = var.region, stat = "Sum", period = 300,
          setPeriodToTimeRange = true,
          metrics              = [for k, v in local.workflows : ["AWS/States", "ExecutionsSucceeded", "StateMachineArn", v, { label = k }]]
        }
      },
      # Row 2: HR API
      {
        type = "metric", x = 0, y = 7, width = 12, height = 6,
        properties = {
          title = "HR API requests and server errors", view = "timeSeries", region = var.region, stat = "Sum", period = 300,
          metrics = [
            [local.metrics_namespace, "ApiRequests", { label = "requests" }],
            [local.metrics_namespace, "ApiServerErrors", { label = "5xx errors", color = "#d62728" }],
          ]
        }
      },
      {
        type = "metric", x = 12, y = 7, width = 12, height = 6,
        properties = {
          title   = "Refused requests (401 and 403)", view = "timeSeries", region = var.region, stat = "Sum", period = 300,
          metrics = [[local.metrics_namespace, "ApiRefused", { label = "refused", color = "#ff7f0e" }]]
        }
      },
      # Row 3: platform
      {
        type = "metric", x = 0, y = 13, width = 8, height = 6,
        properties = {
          title   = "Node CPU (%)", view = "timeSeries", region = var.region, stat = "Average", period = 300,
          metrics = [for k, v in local.nodes : ["AWS/EC2", "CPUUtilization", "InstanceId", v, { label = k }]]
        }
      },
      {
        type = "metric", x = 8, y = 13, width = 8, height = 6,
        properties = {
          title = "Database CPU (%) and connections", view = "timeSeries", region = var.region, stat = "Average", period = 300,
          metrics = [
            ["AWS/RDS", "CPUUtilization", "DBInstanceIdentifier", aws_db_instance.hr.identifier, { label = "CPU" }],
            ["AWS/RDS", "DatabaseConnections", "DBInstanceIdentifier", aws_db_instance.hr.identifier, { label = "connections", yAxis = "right" }],
          ]
        }
      },
      {
        type = "metric", x = 16, y = 13, width = 8, height = 6,
        properties = {
          title   = "Database free storage (bytes)", view = "timeSeries", region = var.region, stat = "Minimum", period = 300,
          metrics = [["AWS/RDS", "FreeStorageSpace", "DBInstanceIdentifier", aws_db_instance.hr.identifier, { label = "free storage" }]]
        }
      },
      # Row 4: audit and lifecycle events
      {
        type = "log", x = 0, y = 19, width = 12, height = 7,
        properties = {
          title = "Audit events (HR API)", region = var.region, view = "table",
          query = "SOURCE '${aws_cloudwatch_log_group.hr_api.name}' | fields @timestamp, actor, action, employee_id | filter event = \"audit\" | sort @timestamp desc | limit 20"
        }
      },
      {
        type = "log", x = 12, y = 19, width = 12, height = 7,
        properties = {
          title = "Workflow results (Step Functions)", region = var.region, view = "table",
          query = "SOURCE '${aws_cloudwatch_log_group.lifecycle.name}' | fields @timestamp, type, execution_arn | filter type in [\"ExecutionSucceeded\", \"ExecutionFailed\"] | sort @timestamp desc | limit 20"
        }
      },
    ]
  })
}
