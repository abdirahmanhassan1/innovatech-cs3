output "portal_url" {
  description = "Address of the HR portal (HTTPS certificate from Let's Encrypt through cert-manager)."
  value       = local.portal_url
}

output "cluster_public_ip" {
  value = aws_eip.k3s.public_ip
}

output "kubeconfig_command" {
  description = "Copies the kubeconfig from the k3s server to the admin laptop and points it at the public address."
  value       = "ssh ubuntu@${aws_eip.k3s.public_ip} 'sudo cat /etc/rancher/k3s/k3s.yaml' | sed 's/127.0.0.1/${aws_eip.k3s.public_ip}/' > ~/.kube/innovatech-cs3.yaml && chmod 600 ~/.kube/innovatech-cs3.yaml"
}

output "db_endpoint" {
  value = aws_db_instance.hr.address
}

output "db_secret_arn" {
  value = aws_db_instance.hr.master_user_secret[0].secret_arn
}

output "cognito" {
  value = {
    user_pool_id = aws_cognito_user_pool.workforce.id
    client_id    = aws_cognito_user_pool_client.portal.id
    domain       = "https://${aws_cognito_user_pool_domain.workforce.domain}.auth.${var.region}.amazoncognito.com"
  }
}

output "state_machines" {
  value = {
    onboarding  = aws_sfn_state_machine.onboarding.arn
    offboarding = aws_sfn_state_machine.offboarding.arn
  }
}

# Ready-made configuration for k8s/config.env (no secrets: the database password stays in Secrets Manager).
output "k8s_config_env" {
  value = <<-EOT
    AWS_REGION=${var.region}
    PORTAL_HOST=${local.portal_host}
    PORTAL_URL=${local.portal_url}
    DB_HOST=${aws_db_instance.hr.address}
    DB_NAME=${aws_db_instance.hr.db_name}
    DB_SECRET_ARN=${aws_db_instance.hr.master_user_secret[0].secret_arn}
    COGNITO_USER_POOL_ID=${aws_cognito_user_pool.workforce.id}
    COGNITO_CLIENT_ID=${aws_cognito_user_pool_client.portal.id}
    COGNITO_DOMAIN=https://${aws_cognito_user_pool_domain.workforce.domain}.auth.${var.region}.amazoncognito.com
    ONBOARDING_SFN_ARN=${aws_sfn_state_machine.onboarding.arn}
    OFFBOARDING_SFN_ARN=${aws_sfn_state_machine.offboarding.arn}
  EOT
}
