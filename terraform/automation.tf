# Employee lifecycle automation (REQ-NCA-P3-01): two Step Functions workflows.
# They call Cognito and EC2 directly (AWS SDK integrations), so there is no function code to maintain.
# Every execution keeps its input, each step and its result for 90 days: this is the audit trail.

locals {
  pool_arn = aws_cognito_user_pool.workforce.arn
  pool_id  = aws_cognito_user_pool.workforce.id
}

resource "aws_cloudwatch_log_group" "lifecycle" {
  name              = "/aws/states/${var.project}-lifecycle"
  retention_in_days = 90
}

data "aws_iam_policy_document" "sfn_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["states.amazonaws.com"]
    }
  }
}

# Permissions Step Functions needs to write execution logs to CloudWatch.
data "aws_iam_policy_document" "sfn_logging" {
  statement {
    actions = [
      "logs:CreateLogDelivery", "logs:GetLogDelivery", "logs:UpdateLogDelivery", "logs:DeleteLogDelivery",
      "logs:ListLogDeliveries", "logs:PutResourcePolicy", "logs:DescribeResourcePolicies", "logs:DescribeLogGroups"
    ]
    resources = ["*"]
  }
}

# ---------- Onboarding ----------

resource "aws_iam_role" "onboarding" {
  name               = "${var.project}-onboarding"
  assume_role_policy = data.aws_iam_policy_document.sfn_assume.json
}

data "aws_iam_policy_document" "onboarding" {
  source_policy_documents = [data.aws_iam_policy_document.sfn_logging.json]

  statement {
    sid       = "ManageAccounts"
    actions   = ["cognito-idp:AdminCreateUser", "cognito-idp:AdminAddUserToGroup", "cognito-idp:AdminDeleteUser"]
    resources = [local.pool_arn]
  }

  # Instances may only be started from one of the workplace launch templates, without overriding its settings.
  statement {
    sid       = "StartWorkplaceFromTemplateOnly"
    actions   = ["ec2:RunInstances"]
    resources = ["*"]
    condition {
      test     = "ArnLike"
      variable = "ec2:LaunchTemplate"
      values   = [for lt in aws_launch_template.workplace : lt.arn]
    }
    condition {
      test     = "Bool"
      variable = "ec2:IsLaunchTemplateResource"
      values   = ["true"]
    }
  }

  statement {
    sid       = "TagOnLaunch"
    actions   = ["ec2:CreateTags"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "ec2:CreateAction"
      values   = ["RunInstances"]
    }
  }

  statement {
    sid       = "PassWorkplaceRole"
    actions   = ["iam:PassRole"]
    resources = [aws_iam_role.workplace.arn]
  }
}

resource "aws_iam_role_policy" "onboarding" {
  name   = "onboarding"
  role   = aws_iam_role.onboarding.id
  policy = data.aws_iam_policy_document.onboarding.json
}

resource "aws_sfn_state_machine" "onboarding" {
  name     = "${var.project}-onboarding"
  role_arn = aws_iam_role.onboarding.arn
  type     = "STANDARD"

  logging_configuration {
    log_destination        = "${aws_cloudwatch_log_group.lifecycle.arn}:*"
    include_execution_data = true
    level                  = "ALL"
  }

  definition = jsonencode({
    Comment       = "Onboarding: account in Cognito, role group, workplace for the role. On failure the account is removed again."
    QueryLanguage = "JSONata"
    StartAt       = "CreateAccount"
    States = {
      CreateAccount = {
        Type     = "Task"
        Resource = "arn:aws:states:::aws-sdk:cognitoidentityprovider:adminCreateUser"
        Arguments = {
          UserPoolId = local.pool_id
          Username   = "{% $states.input.email %}"
          UserAttributes = [
            { Name = "email", Value = "{% $states.input.email %}" },
            { Name = "email_verified", Value = "true" },
            { Name = "name", Value = "{% $states.input.name %}" },
            { Name = "custom:department", Value = "{% $states.input.department %}" }
          ]
          DesiredDeliveryMediums = ["EMAIL"]
        }
        Assign = { employee = "{% $states.input %}" }
        Retry  = [{ ErrorEquals = ["CognitoIdentityProvider.TooManyRequestsException"], IntervalSeconds = 2, MaxAttempts = 3, BackoffRate = 2 }]
        Next   = "AddToRoleGroup"
      }
      AddToRoleGroup = {
        Type     = "Task"
        Resource = "arn:aws:states:::aws-sdk:cognitoidentityprovider:adminAddUserToGroup"
        Arguments = {
          UserPoolId = local.pool_id
          Username   = "{% $employee.email %}"
          GroupName  = "{% $employee.role %}"
        }
        Catch = [{ ErrorEquals = ["States.ALL"], Next = "RemoveAccount" }]
        Next  = "StartWorkplace"
      }
      StartWorkplace = {
        Type     = "Task"
        Resource = "arn:aws:states:::aws-sdk:ec2:runInstances"
        Arguments = {
          MinCount       = 1
          MaxCount       = 1
          LaunchTemplate = { LaunchTemplateName = "{% '${var.project}-workplace-' & $employee.role %}", Version = "$Latest" }
          TagSpecifications = [{
            ResourceType = "instance"
            Tags = [
              { Key = "Name", Value = "{% 'workplace-' & $string($employee.employee_id) %}" },
              { Key = "EmployeeId", Value = "{% $string($employee.employee_id) %}" },
              { Key = "EmployeeEmail", Value = "{% $employee.email %}" }
            ]
          }]
        }
        Output = { instance_id = "{% $states.result.Instances[0].InstanceId %}" }
        Catch  = [{ ErrorEquals = ["States.ALL"], Next = "RemoveAccount" }]
        End    = true
      }
      # Compensation: a half-finished onboarding must not leave an account behind.
      RemoveAccount = {
        Type     = "Task"
        Resource = "arn:aws:states:::aws-sdk:cognitoidentityprovider:adminDeleteUser"
        Arguments = {
          UserPoolId = local.pool_id
          Username   = "{% $employee.email %}"
        }
        Next = "OnboardingFailed"
      }
      OnboardingFailed = {
        Type  = "Fail"
        Error = "OnboardingFailed"
        Cause = "A step failed; the account was removed again. See the execution history for the failed step."
      }
    }
  })

  tags = { CostCenter = "automation" }
}

# ---------- Offboarding ----------

resource "aws_iam_role" "offboarding" {
  name               = "${var.project}-offboarding"
  assume_role_policy = data.aws_iam_policy_document.sfn_assume.json
}

data "aws_iam_policy_document" "offboarding" {
  source_policy_documents = [data.aws_iam_policy_document.sfn_logging.json]

  statement {
    sid       = "DisableAccounts"
    actions   = ["cognito-idp:AdminUserGlobalSignOut", "cognito-idp:AdminDisableUser", "cognito-idp:AdminRemoveUserFromGroup"]
    resources = [local.pool_arn]
  }

  statement {
    sid       = "FindWorkplaces"
    actions   = ["ec2:DescribeInstances"]
    resources = ["*"]
  }

  # Only instances started by the onboarding workflow can be terminated.
  statement {
    sid       = "TerminateWorkplacesOnly"
    actions   = ["ec2:TerminateInstances"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/ManagedBy"
      values   = ["onboarding-workflow"]
    }
  }
}

resource "aws_iam_role_policy" "offboarding" {
  name   = "offboarding"
  role   = aws_iam_role.offboarding.id
  policy = data.aws_iam_policy_document.offboarding.json
}

resource "aws_sfn_state_machine" "offboarding" {
  name     = "${var.project}-offboarding"
  role_arn = aws_iam_role.offboarding.arn
  type     = "STANDARD"

  logging_configuration {
    log_destination        = "${aws_cloudwatch_log_group.lifecycle.arn}:*"
    include_execution_data = true
    level                  = "ALL"
  }

  definition = jsonencode({
    Comment       = "Offboarding: end all sessions, disable the account, remove the role group, terminate the workplace."
    QueryLanguage = "JSONata"
    StartAt       = "SignOutEverywhere"
    States = {
      SignOutEverywhere = {
        Type      = "Task"
        Resource  = "arn:aws:states:::aws-sdk:cognitoidentityprovider:adminUserGlobalSignOut"
        Arguments = { UserPoolId = local.pool_id, Username = "{% $states.input.email %}" }
        Assign    = { employee = "{% $states.input %}" }
        Next      = "DisableAccount"
      }
      # The account is disabled, not deleted: the record stays available for the audit trail.
      DisableAccount = {
        Type      = "Task"
        Resource  = "arn:aws:states:::aws-sdk:cognitoidentityprovider:adminDisableUser"
        Arguments = { UserPoolId = local.pool_id, Username = "{% $employee.email %}" }
        Next      = "RemoveFromRoleGroup"
      }
      RemoveFromRoleGroup = {
        Type      = "Task"
        Resource  = "arn:aws:states:::aws-sdk:cognitoidentityprovider:adminRemoveUserFromGroup"
        Arguments = { UserPoolId = local.pool_id, Username = "{% $employee.email %}", GroupName = "{% $employee.role %}" }
        Next      = "FindWorkplace"
      }
      FindWorkplace = {
        Type     = "Task"
        Resource = "arn:aws:states:::aws-sdk:ec2:describeInstances"
        Arguments = {
          Filters = [
            { Name = "tag:EmployeeId", Values = ["{% $string($employee.employee_id) %}"] },
            { Name = "instance-state-name", Values = ["pending", "running", "stopping", "stopped"] }
          ]
        }
        Assign = { workplaces = "{% [$states.result.Reservations.Instances.InstanceId] %}" }
        Next   = "HasWorkplace"
      }
      HasWorkplace = {
        Type    = "Choice"
        Choices = [{ Condition = "{% $count($workplaces) > 0 %}", Next = "TerminateWorkplace" }]
        Default = "OffboardingDone"
      }
      TerminateWorkplace = {
        Type      = "Task"
        Resource  = "arn:aws:states:::aws-sdk:ec2:terminateInstances"
        Arguments = { InstanceIds = "{% $workplaces %}" }
        Next      = "OffboardingDone"
      }
      OffboardingDone = {
        Type   = "Succeed"
        Output = { terminated = "{% $workplaces %}" }
      }
    }
  })

  tags = { CostCenter = "automation" }
}
