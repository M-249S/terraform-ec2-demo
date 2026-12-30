# Terraform AWS EC2 Demo

A reusable, security-conscious Terraform configuration that provisions an
EC2 instance on AWS and boots it running a real containerized application —
the Flask API from a [companion DevSecOps CI/CD
project](https://github.com/M-249S/devops-cicd-project), pulled live from
GitHub Container Registry.

This isn't two disconnected exercises. The full chain is proven to work
end-to-end: code push → CI/CD (lint, test, SAST, secret scan, dependency
scan) → Docker image published to GHCR → Terraform provisions AWS
infrastructure → the instance pulls and runs that exact image → the API
answers real requests on a public IP → `terraform destroy` tears it all
back down cleanly. (The companion pipeline has since gained an OWASP ZAP
DAST stage, added after this end-to-end run.)

See [SECURITY.md](SECURITY.md) for the security controls, the known gaps, and
what the CI scan does and does not cover.
Changes to main go through a pull request with required CI checks.

## What this creates

- One **security group** allowing SSH (port 22) and HTTP (port 80)
- One **EC2 instance** (Free Tier eligible `t3.micro` by default), running
  the latest official Ubuntu 22.04 AMI — looked up dynamically, never
  hardcoded, so it doesn't go stale
- A **`user_data` boot script** that installs Docker, then pulls and runs
  the Flask app image from GHCR — with the same hardening (`--read-only`,
  `--tmpfs /tmp`) used in that project's own local `docker-compose` setup,
  and the app's `API_KEY` injected at container runtime only, never baked
  into the image or written to disk

## Structure

| File | Purpose |
|---|---|
| `main.tf` | Provider config, AMI lookup, security group, EC2 instance |
| `variables.tf` | All configurable inputs, each with a description and a safe default |
| `outputs.tf` | Instance ID, public IP, and a ready-to-open test URL |
| `user_data.sh.tpl` | Boot script template, rendered with `templatefile()` |
| `terraform.tfvars.example` | Template for overriding defaults locally (never commit the real `terraform.tfvars`) |
| `.github/workflows/terraform.yml` | CI: format check, validate, and an IaC security scan — no AWS credentials required |
| `SECURITY.md` | Security controls, known gaps, and a mapping to the OWASP Top 10:2025 |

## Usage

```bash
terraform init
terraform fmt
terraform validate
terraform plan
```

`allowed_ssh_cidr` has no default, so SSH is never open by accident. Create
your `terraform.tfvars` first (otherwise Terraform stops and asks for it):

```bash
cp terraform.tfvars.example terraform.tfvars
# edit terraform.tfvars — set allowed_ssh_cidr to your own IP in /32 form
# (required), and optionally change project_name or point docker_image at
# a different tag
terraform plan
```

To actually provision (this creates real, billable — though Free Tier
eligible — AWS resources):

```bash
terraform apply
# wait ~60-90s after apply completes: the instance needs to boot, install
# Docker, pull the image from GHCR, and start the container
# then open the printed test_url in a browser
```

Once it's up, the same endpoints from the Flask project itself all work
against the live instance: `/`, `/health`, `/items`, `/metrics`,
`/config-status`.

**Always clean up after testing:**

```bash
terraform destroy
```

Verify destruction independently of Terraform's own output, e.g.:

```bash
aws ec2 describe-instances \
  --query 'Reservations[*].Instances[*].[InstanceId,State.Name]' \
  --output table
```

## Remote state setup

State lives in S3, not on any one machine, with native S3 locking
(`use_lockfile`) so concurrent `apply` runs can't corrupt it. The bucket
and its settings are provisioned **once, manually** — Terraform can't
manage the backend it depends on to run (a chicken-and-egg problem), so
this is a deliberate bootstrap step, not something this config creates
itself.

```bash
# Create the state bucket
aws s3api create-bucket \
  --bucket terraform-state-<your-aws-account-id> \
  --region eu-north-1 \
  --create-bucket-configuration LocationConstraint=eu-north-1

# Version it (recover a prior state if something goes wrong)
aws s3api put-bucket-versioning \
  --bucket terraform-state-<your-aws-account-id> \
  --versioning-configuration Status=Enabled

# Encrypt it at rest
aws s3api put-bucket-encryption \
  --bucket terraform-state-<your-aws-account-id> \
  --server-side-encryption-configuration \
  '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"}}]}'

# Block all public access, unconditionally
aws s3api put-public-access-block \
  --bucket terraform-state-<your-aws-account-id> \
  --public-access-block-configuration \
  BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
```

Then update the `backend "s3"` block in `main.tf` with your bucket name
and run `terraform init -migrate-state`.

**Note:** this project initially used the older DynamoDB-table locking
pattern, then migrated to S3-native locking (`use_lockfile = true`) after
hitting Terraform's own deprecation warning for `dynamodb_table` — one
fewer AWS resource to manage, and the currently recommended approach.

## CI

`.github/workflows/terraform.yml` runs on every push and pull request:

1. **Format & Validate** — `terraform fmt -check` and `terraform validate`.
   Deliberately uses `terraform init -backend=false`, so this stage needs
   **no AWS credentials at all** — it never talks to AWS or the state
   bucket. It also uses `-lockfile=readonly`, so `init` fails instead of
   changing `.terraform.lock.hcl`: a provider version can only change
   through a reviewed commit.
2. **IaC Security Scan (Trivy)** — scans the `.tf` files themselves for
   misconfigurations before anything is ever provisioned. Every action in
   the workflow is pinned to a full commit SHA (see Security notes).

`.github/dependabot.yml` opens a weekly pull request for GitHub Actions
and Terraform provider updates, so pinned SHAs and the lock file are kept
current through CI and review instead of by hand.

## Security notes

- **State is remote** (S3, encrypted, versioned, S3-native locked) instead
  of a local file — see "Remote state setup" above.
- **IMDSv2 is required** (`http_tokens = "required"`) — closes a
  well-known path from SSRF to instance-credential theft via the metadata
  service.
- **Root EBS volume is encrypted at rest.**
- **GitHub Actions are pinned to commit SHAs, not tags or branches.**
  `trivy-action` is pinned to the commit of release v0.35.0. In March 2026
  almost all of that action's version tags were force-pushed to malicious
  code (GHSA-69fq-xp46-6x23), and v0.35.0 was the release that stayed
  safe. Tags and branches can be moved, a commit SHA cannot. The other
  actions (`checkout`, `setup-terraform`) are pinned the same way.
- **SSH has no default.** `allowed_ssh_cidr` is a required variable, and
  Terraform rejects a value that is not a valid CIDR. Set it to your own IP
  in `/32` form (`curl ifconfig.me`). Setting it to `0.0.0.0/0` is still
  possible, but it is now an explicit choice.
- The Trivy finding for ingress open to the internet (`AVD-AWS-0107`) is
  still suppressed in `main.tf`, but only for the HTTP rule, which is a
  public web server by design. Suppressions in `main.tf` carry a reason and
  an expiry date (`:exp:`), so after that date the finding comes back and CI
  fails until someone renews or removes them. A clean Trivy scan still does
  not mean the security group is locked down.
- **Egress is intentionally open** — the instance needs outbound access to
  install Docker and pull the image from GHCR on boot. Documented and
  scanner-suppressed (`AVD-AWS-0104`, with an expiry date) rather than
  silently ignored.
- **The GHCR package is public**, so the instance can `docker pull` it
  with zero credentials. This is a deliberate trade-off for a demo project
  with no sensitive data in the image — in a real production setup, the
  instance would instead assume an IAM role and pull via AWS Secrets
  Manager or a private registry with scoped credentials.
- `.tfstate` files, `.tfvars` (the real one, not `.example`), and the
  `.terraform/` directory are all git-ignored — Terraform state can contain
  sensitive data and should never be committed.
- `.terraform.lock.hcl` **is** committed intentionally, so the AWS provider
  version stays consistent across machines (same principle as a
  `package-lock.json`). CI runs `terraform init -lockfile=readonly`, so the
  lock file cannot change without a reviewed commit.
- IAM access used to run this was a dedicated `terraform-user` with
  `AdministratorAccess`, not the AWS account's root user.
- `app_api_key` is marked `sensitive = true` — Terraform hides it (and, as
  a result, the entire rendered `user_data` script) from plan/apply output
  automatically.

## What I'd add next

- Replace the public-GHCR-package approach with an IAM instance role +
  scoped pull credentials, closer to a real production pattern
- An Application Load Balancer + ACM certificate instead of a bare HTTP
  instance, so the demo isn't served over plain HTTP
- Remove SSH and use SSM Session Manager instead
- Replace the `AdministratorAccess` policy on `terraform-user` with a
  least-privilege policy scoped to the resources this config manages
- 
