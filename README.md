# Innovatech Case Study 3: employee lifecycle automation and HR portal

Infrastructure and application code for Case Study 3 of MA-NCA01 (Fontys ICT), Flavor B. The reasoning behind each
choice is in the research document; the technical design is in the design document.

![Architecture of the solution](docs/architecture.png)

## Overview

- **Network:** one VPC (10.30.0.0/16) with three tiers: cluster subnets in two availability zones, a workplace subnet
  without inbound access, and private data subnets without an internet route.
- **Container platform:** k3s (Kubernetes) on two EC2 nodes in two availability zones. Traefik ingress with a
  Let's Encrypt certificate from cert-manager.
- **HR portal:** frontend (nginx) and API (Python, FastAPI), two replicas each, in the `hr-portal` namespace with
  the restricted Pod Security Standard and default-deny network policies.
- **Database:** Amazon RDS PostgreSQL in the data subnets. The password is generated and rotated by RDS and kept in
  AWS Secrets Manager.
- **Identity:** Amazon Cognito user pool. Groups (`hr-staff`, `it-admin`, `developer`, `sales`) are the roles for the
  portal and for the workplaces.
- **Lifecycle automation:** two AWS Step Functions workflows. Onboarding creates the Cognito account, adds the role
  group and starts a workplace; offboarding signs the user out, disables the account, removes the group and
  terminates the workplace. Every execution is kept as an audit trail.
- **Workplaces:** EC2 instances from one launch template per role. The security baseline is applied first, then the
  applications for the role. Managed through AWS Systems Manager; no inbound ports.

## Structure

| Folder | Contents |
| --- | --- |
| `terraform/` | All AWS resources |
| `app/api/` | HR API, unit and integration tests, Dockerfile |
| `app/frontend/` | HR portal frontend, nginx configuration, Dockerfile |
| `k8s/` | Kubernetes manifests (kustomize), network policies, RBAC |
| `.github/workflows/` | CI: tests, Terraform checks, container images |

## Deployment

1. Infrastructure (CloudShell or the admin laptop):

   ```bash
   cd terraform
   cp terraform.tfvars.example terraform.tfvars   # fill in admin_cidr and hr_admin_email
   terraform init
   terraform plan -out=tfplan
   terraform apply tfplan
   terraform output -raw k8s_config_env > ../k8s/config.env
   ```

2. Cluster access (admin laptop): run the command from `terraform output -raw kubeconfig_command`, then
   `export KUBECONFIG=~/.kube/innovatech-cs3.yaml` and check with `kubectl get nodes`.

3. cert-manager and the certificate issuer (once per cluster):

   ```bash
   kubectl apply -f https://github.com/cert-manager/cert-manager/releases/download/v1.16.2/cert-manager.yaml
   kubectl -n cert-manager rollout status deploy/cert-manager-webhook
   kubectl apply -f k8s/cluster/cluster-issuer.yaml
   ```

4. HR portal: `kubectl apply -k k8s/`, then open the address from `terraform output portal_url`.

## Tests

```bash
cd app/api
pip install -r requirements-dev.txt
python -m pytest -v                                         # unit tests only
DATABASE_URL=postgresql://hr:hr@localhost/hr_test python -m pytest -v   # unit and integration tests
```

The CI pipeline runs both against a PostgreSQL service container and only builds images when all tests pass.

## Security notes

- No secrets in this repository: `terraform.tfvars`, `k8s/config.env`, key files and kubeconfigs are excluded.
- The database password exists only in AWS Secrets Manager.
- Container images are built by GitHub-hosted runners; no runner has access to AWS.
