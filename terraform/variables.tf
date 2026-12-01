variable "region" {
  type    = string
  default = "eu-central-1"
}

variable "project" {
  type    = string
  default = "innovatech-cs3"
}

variable "azs" {
  type    = list(string)
  default = ["eu-central-1a", "eu-central-1b"]
}

variable "vpc_cidr" {
  type    = string
  default = "10.30.0.0/16"
}

variable "admin_cidr" {
  description = "Public IP of the admin laptop in CIDR notation, for example 203.0.113.10/32. Only this address can reach SSH and the Kubernetes API."
  type        = string
}

variable "key_name" {
  description = "Name of an existing EC2 key pair for SSH access to the cluster nodes."
  type        = string
  default     = "innovatech-key"
}

variable "server_instance_type" {
  description = "k3s server: control plane plus workloads."
  type        = string
  default     = "t3.medium"
}

variable "agent_instance_type" {
  description = "k3s agent: second node, so pods are spread over two availability zones."
  type        = string
  default     = "t3.small"
}

variable "workplace_instance_type" {
  type    = string
  default = "t3.micro"
}

variable "db_instance_class" {
  type    = string
  default = "db.t4g.micro"
}

variable "hr_admin_email" {
  description = "Email of the first HR user. Cognito sends a temporary password to this address."
  type        = string
}

variable "alert_email" {
  description = "Email that receives budget alerts through SNS. Leave empty to skip."
  type        = string
  default     = ""
}

variable "budget_limit_usd" {
  type    = number
  default = 50
}

variable "workplace_roles" {
  description = "Roles that get a digital workplace, with the applications installed for each role."
  type        = map(list(string))
  default = {
    "developer" = ["git", "code"]
    "sales"     = ["libreoffice-calc", "firefox"]
    "hr-staff"  = ["libreoffice-writer", "firefox"]
  }
}
