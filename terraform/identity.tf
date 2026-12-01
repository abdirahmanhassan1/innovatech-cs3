# Central identity provider (REQ-NCA-P3-10): one Cognito user pool for all employees.
# Groups are the roles: they decide what a user may do in the HR portal and which applications their workplace gets.

resource "aws_cognito_user_pool" "workforce" {
  name                     = "${var.project}-workforce"
  username_attributes      = ["email"]
  auto_verified_attributes = ["email"]
  deletion_protection      = "INACTIVE"

  # Only administrators (the onboarding workflow) create accounts. Nobody can sign up on their own.
  admin_create_user_config {
    allow_admin_create_user_only = true
    invite_message_template {
      email_subject = "Your Innovatech account"
      email_message = "Welcome to Innovatech. Your username is {username} and your temporary password is {####}. You must choose a new password at first sign-in."
      sms_message   = "Your Innovatech username is {username} and temporary password {####}."
    }
  }

  password_policy {
    minimum_length                   = 12
    require_lowercase                = true
    require_uppercase                = true
    require_numbers                  = true
    require_symbols                  = true
    temporary_password_validity_days = 3
  }

  mfa_configuration = "OPTIONAL"
  software_token_mfa_configuration {
    enabled = true
  }

  account_recovery_setting {
    recovery_mechanism {
      name     = "verified_email"
      priority = 1
    }
  }

  schema {
    name                = "department"
    attribute_data_type = "String"
    mutable             = true
    string_attribute_constraints {
      min_length = 1
      max_length = 64
    }
  }

  tags = { CostCenter = "identity" }
}

resource "aws_cognito_user_group" "roles" {
  for_each = {
    "hr-staff"  = "HR staff: may onboard and offboard employees in the HR portal"
    "it-admin"  = "IT administrators: read access to all employees and workflows"
    "developer" = "Developers: workplace with development tools"
    "sales"     = "Sales: workplace with office applications"
  }
  user_pool_id = aws_cognito_user_pool.workforce.id
  name         = each.key
  description  = each.value
}

resource "random_id" "domain" {
  byte_length = 3
}

# Hosted sign-in page. The portal sends users here and gets an ID token back.
resource "aws_cognito_user_pool_domain" "workforce" {
  domain       = "innovatech-hr-${random_id.domain.hex}"
  user_pool_id = aws_cognito_user_pool.workforce.id
}

resource "aws_cognito_user_pool_client" "portal" {
  name         = "hr-portal"
  user_pool_id = aws_cognito_user_pool.workforce.id

  # A browser application cannot keep a secret, so it uses the authorization code flow with PKCE.
  generate_secret                      = false
  allowed_oauth_flows_user_pool_client = true
  allowed_oauth_flows                  = ["code"]
  allowed_oauth_scopes                 = ["openid", "email", "profile"]
  supported_identity_providers         = ["COGNITO"]
  callback_urls                        = ["${local.portal_url}/", "http://localhost:8080/"]
  logout_urls                          = ["${local.portal_url}/", "http://localhost:8080/"]

  id_token_validity      = 60
  access_token_validity  = 60
  refresh_token_validity = 8
  token_validity_units {
    id_token      = "minutes"
    access_token  = "minutes"
    refresh_token = "hours"
  }

  prevent_user_existence_errors = "ENABLED"
  explicit_auth_flows           = ["ALLOW_REFRESH_TOKEN_AUTH"]
}

# The first HR user. Cognito emails a temporary password; the user must change it at first sign-in.
resource "aws_cognito_user" "hr_admin" {
  user_pool_id = aws_cognito_user_pool.workforce.id
  username     = var.hr_admin_email
  attributes = {
    email          = var.hr_admin_email
    email_verified = true
  }
  desired_delivery_mediums = ["EMAIL"]
}

resource "aws_cognito_user_in_group" "hr_admin" {
  user_pool_id = aws_cognito_user_pool.workforce.id
  group_name   = aws_cognito_user_group.roles["hr-staff"].name
  username     = aws_cognito_user.hr_admin.sub
}
