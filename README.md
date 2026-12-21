# Practical GitOps: Terraform + GitHub Actions

This repository holds a small web application and the infrastructure that runs it. Both are
deployed automatically: you change code, push to GitHub, and GitHub Actions builds the app,
provisions the AWS server with Terraform, and gets the new version running. Nobody runs
commands by hand.

> Chapter 5 of *Practical GitOps*: Terraform automation with Git.

---

## 1. What is implemented

| Part | Location | What it does |
|------|----------|--------------|
| **Application** | `app/` | A Spring Boot web app with a Thymeleaf UI for adding, listing, editing and deleting users, stored in PostgreSQL. |
| **Container image** | `app/Dockerfile` | A two-stage build: Maven compiles the app into `gitops.jar`, then a small Java 17 runtime image runs it as a non-root user on port 8080. |
| **App pipeline** | `.github/workflows/app.yaml` | Builds the image and pushes it to DockerHub as `<DOCKERHUB_USERNAME>/gitops-terraform:latest`. |
| **Infrastructure** | `infra/` | Terraform code that creates the AWS resources: an EC2 server, its security groups and an IAM role. |
| **Server bootstrap** | `infra/scripts/user_data.sh` | A script that runs on the server's first boot. It installs Docker and starts the app and its database. |
| **Infra pipeline** | `.github/workflows/infra.yaml` | Checks and plans Terraform changes on pull requests, then applies them to AWS when they reach `main`. |
| **Terraform state** | `infra/backend.tf`, `infra/gha.hcl` | Terraform's record of what it has created is kept in Terraform Cloud (workspace `Terraform_Github-Actions`), not on anyone's laptop. |

---

## 2. Architecture

```mermaid
flowchart LR
    dev([Developer]) -->|push / PR| gh[GitHub repo]

    gh -->|app/** changed| appwf[app.yaml workflow]
    appwf -->|docker build + push| hub[(DockerHub<br/>gitops-terraform:latest)]

    gh -->|infra/** changed| infrawf[infra.yaml workflow]
    infrawf -->|plan / apply| tfc[Terraform Cloud<br/>state + runs]
    tfc -->|creates| aws

    subgraph aws [AWS]
        subgraph ec2 [EC2 · Ubuntu 24.04]
            app[app container<br/>port 80 → 8080]
            db[(postgres container<br/>data volume)]
            app --> db
        end
    end

    hub -->|pulled at boot and every 5 min| app
    user([User's browser]) -->|http://IP/users/list| app
```

---

## 3. How it works, step by step

### Step 1: You push a change

The workflows only run for the folder that changed:

- A change under `app/` triggers **`app.yaml`**.
- A change under `infra/` (or to `infra.yaml` itself) triggers **`infra.yaml`**.
- Changes to README files alone trigger nothing.

### Step 2: The app pipeline builds the image (`app.yaml`)

When `app/` changes on `main`:

1. GitHub checks out the code and logs in to DockerHub with `DOCKERHUB_USERNAME` / `DOCKERHUB_TOKEN`.
2. Docker builds `app/Dockerfile`:
   - **Build stage** (`maven:3.9-eclipse-temurin-17`): downloads dependencies in their own
     cached layer, then runs `mvn package` to produce `target/gitops.jar`.
   - **Run stage** (`eclipse-temurin:17-jre-alpine`): copies only the jar, creates a `boot`
     user and runs `java -jar gitops.jar` on port 8080.
3. The image is pushed as `<DOCKERHUB_USERNAME>/gitops-terraform:latest`.

The pipeline stops at DockerHub. The server picks up the new image by itself (see step 5).

### Step 3: The infra pipeline checks and applies Terraform (`infra.yaml`)

Every run, on both pull requests and pushes, does the following inside `infra/`:

1. **Set app image**: writes `app.auto.tfvars` with
   `app_image = "<DOCKERHUB_USERNAME>/gitops-terraform:latest"`. This tells Terraform which
   image the server should run. It goes in a file because Terraform Cloud runs can't see
   GitHub's environment variables.
2. **`terraform fmt -check`**: fails if any file isn't formatted.
3. **`terraform init`**: connects to the Terraform Cloud workspace in `gha.hcl` using `TF_API_TOKEN`.
4. **`terraform validate`**: checks the configuration for errors.
5. **`terraform plan`**: shows what would change in AWS. The plan runs in Terraform Cloud,
   which holds the AWS credentials.

Then it depends on the event:

| Event | What happens next |
|-------|------------------|
| **Pull request** to `main` | The plan is **posted as a comment on the PR** so reviewers can see what will change. Nothing is applied. |
| **Push / merge** to `main` | **`terraform apply -auto-approve`** makes the changes in AWS. |

Runs never overlap: a `concurrency` group queues them so two applies can't change the state
at the same time.

### Step 4: Terraform creates the AWS resources (`infra/main.tf`)

| Resource | Purpose |
|----------|---------|
| `data.aws_ami.ubuntu` | Looks up the latest official Ubuntu 24.04 image from Canonical. |
| `module.http_sg_ingress` | Security group that allows port **80** in from anywhere, for the website. |
| `module.generic_sg_egress` | Security group that allows outbound TCP, so the server can download packages and images. |
| `module.ssh_sg_ingress` | Port **22**, **only created if** `ssh_allowed_cidrs` is set. Closed by default. |
| `aws_iam_role` + `aws_iam_instance_profile` | Gives the server the `AmazonSSMManagedInstanceCore` policy so you can open a shell with **SSM Session Manager** instead of SSH. |
| `aws_instance.app_server` | The EC2 server (`t3.micro`). It requires IMDSv2, has an encrypted 10 GB gp3 disk and boots with `user_data.sh`. |

The security groups come from a reusable module in `infra/modules/securitygroup/`, which
creates one group with one rule.

`user_data_replace_on_change = true` means a change to the bootstrap script **replaces the
server** with a fresh one, so the server always matches the code.

### Step 5: The server deploys the app (`infra/scripts/user_data.sh`)

On first boot the server runs this script, which:

1. Installs **Docker** and **Docker Compose**.
2. Adds **1 GB of swap** so Postgres and the Java app fit in the t3.micro's 1 GB of RAM.
3. Generates a random **database password** in `/opt/app/.env`. The password exists only on
   the server and never appears in Git, Terraform state or GitHub.
4. Writes `/opt/app/compose.yaml` with two containers:
   - **postgres** (`postgres:16-alpine`) stores its data in the `pgdata` volume and has a health check.
   - **app** (your DockerHub image) starts once Postgres is healthy, gets its DB settings
     from environment variables and maps **port 80 on the server to port 8080 in the container**.
5. Runs `docker compose pull` and `docker compose up -d`. **The app is now live.**
6. Installs a cron job that **every 5 minutes** pulls the image again and restarts the app if
   a new `latest` is there. That cron job is what links step 2 to the running server.

The app reads its database settings in `app/src/main/resources/application.properties`
(`DB_HOST`, `DB_PORT`, `DB_NAME`, `DB_USERNAME`, `DB_PASSWORD`). Hibernate creates the
`users` table on first start.

### Step 6: Use the app

After the first successful apply, Terraform prints these outputs. They are also visible in
Terraform Cloud.

| Output | Example |
|--------|---------|
| `ip_address` | `54.12.34.56` |
| `app_url` | `http://54.12.34.56/users/list` |
| `ssm_session_command` | `aws ssm start-session --region us-east-1 --target i-0abc…` |

Open `app_url` in a browser. Allow a few minutes after the server is created for Docker to
install and the containers to start.

---

## 4. Typical change flows

**Changing the application**

```
edit app/ → push to main → app.yaml builds and pushes :latest
          → within ~5 min the server's cron job pulls it and restarts the app
```

**Changing the infrastructure**

```
edit infra/ on a branch → open PR → infra.yaml posts the plan as a comment
            → review and merge → infra.yaml runs terraform apply → AWS updated
```

---

## 5. One-time setup

**GitHub repository secrets** (Settings → Secrets and variables → Actions):

| Secret | Used for |
|--------|----------|
| `TF_API_TOKEN` | A Terraform Cloud API token, so the workflow can run Terraform. |
| `DOCKERHUB_USERNAME` | Image name, and the DockerHub login. |
| `DOCKERHUB_TOKEN` | A DockerHub access token for pushing images. |

**Terraform Cloud workspace** `Terraform_Github-Actions` (organization in `infra/gha.hcl`):

- Environment variables `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY`. The IAM user needs
  EC2 and IAM permissions, because Terraform creates a role for SSM.
- Optional Terraform variables to override the defaults: `region` (`us-east-1`), `environment` (`dev`).

**DockerHub**: the `gitops-terraform` repository must be **public**, because the server pulls
the image without logging in.

---

## 6. Accessing the server

SSH is **closed by default**. Use SSM Session Manager instead. It needs the AWS CLI and the
Session Manager plugin:

```bash
aws ssm start-session --region <region> --target <instance-id>   # see the ssm_session_command output
cd /opt/app && sudo docker compose ps        # container status
sudo docker compose logs -f app              # app logs
cat /var/log/app-update.log                  # auto-update log
```

To use SSH instead, set your own IP in `infra/terraform.auto.tfvars`
(`0.0.0.0/0` is rejected on purpose):

```hcl
ssh_key_name      = "jenkins-master"
ssh_allowed_cidrs = ["203.0.113.4/32"]
```

---

## 7. Running locally

**App only** (from `app/`):

```bash
docker compose up        # app + Postgres, then open http://127.0.0.1:8080/users/list
```

**Terraform plan from your machine** (from `infra/`; needs a Terraform Cloud login):

```bash
terraform login
terraform init -backend-config=gha.hcl
terraform plan -var app_image=<dockerhub-user>/gitops-terraform:latest
```

---

## 8. Repository layout

```
.
├── .github/workflows/
│   ├── app.yaml                 # build + push Docker image
│   └── infra.yaml               # fmt/validate/plan on PR, apply on main
├── app/
│   ├── Dockerfile               # two-stage Maven → JRE image
│   ├── docker-compose.yaml      # local development stack
│   ├── pom.xml
│   └── src/                     # Spring Boot source, templates, CSS
└── infra/
    ├── backend.tf, gha.hcl      # Terraform Cloud backend
    ├── providers.tf             # AWS provider ~> 5.0
    ├── variables.tf             # inputs and defaults
    ├── terraform.auto.tfvars    # instance type, optional SSH settings
    ├── main.tf                  # AMI, security groups, IAM role, EC2 instance
    ├── output.tf                # IP, app URL, SSM command
    ├── .terraform.lock.hcl      # pinned provider versions
    ├── modules/securitygroup/   # reusable one-rule security group
    └── scripts/user_data.sh     # server bootstrap: Docker + app + Postgres
```
