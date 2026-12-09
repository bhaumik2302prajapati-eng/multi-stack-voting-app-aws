# Multi-Stack Voting App on AWS (Terraform + Ansible + Docker)

A 5-service voting application deployed on AWS with **Infrastructure as Code**. Terraform builds the network and servers, Ansible configures them and starts the Docker containers, and a bastion host protects the private instances.

> The application code (`vote`, `result`, `worker`) was provided as a DevOps practice exercise. **My work is the infrastructure and automation around it:** the VPC, security groups, NAT, remote Terraform state, and the Ansible playbooks that deploy everything.

## Architecture

```mermaid
flowchart TB
    user(["Internet users"])
    admin(["Admin (SSH from allowed IP)"])

    subgraph VPC["VPC 10.0.0.0/16 - us-east-1a (single AZ)"]
        subgraph PUB["Public subnet 10.0.1.0/24"]
            A["Instance A: vote + result (also the bastion host)"]
            NAT["NAT Gateway"]
        end
        subgraph PRIV["Private subnet 10.0.2.0/24"]
            B["Instance B: Redis + worker"]
            C["Instance C: PostgreSQL"]
        end
    end

    IGW["Internet Gateway"]

    user -->|"8080 vote / 8081 result"| A
    admin -->|"22"| A
    A -->|"6379"| B
    B -->|"5432"| C
    A -->|"5432 (result reads)"| C
    PRIV -.->|"outbound only"| NAT
    NAT --> IGW
```

**How a vote flows:** the user votes in the **vote** app (A) → the vote is queued in **Redis** (B) → the **worker** (B) reads it and stores it in **PostgreSQL** (C) → the **result** app (A) reads PostgreSQL and shows live counts.

## What Terraform creates

| Resource | Details |
|---|---|
| VPC | `10.0.0.0/16`, DNS support and hostnames enabled |
| Subnets | 1 public (`10.0.1.0/24`) and private subnets in `us-east-1a` |
| Internet Gateway + public route table | Public subnet routes `0.0.0.0/0` to the IGW |
| NAT Gateway + Elastic IP | Lets private instances reach the internet outbound only (for `dnf` and image pulls) |
| Private route table | Routes `0.0.0.0/0` through the NAT Gateway |
| Security groups | One per tier (app, Redis worker, PostgreSQL), see below |
| EC2 instances | 3 x `t2.micro`, latest Amazon Linux 2023 (looked up with a data source) |
| Remote state | S3 backend with encryption and native state locking (`use_lockfile`, Terraform >= 1.10) |

### Security model

| Group | Inbound |
|---|---|
| App (instance A) | SSH from one allowed IP (`ssh_allowed_cidr` variable), 8080 and 8081 from the internet |
| Redis worker (instance B) | SSH and 6379 **only from the app security group** |
| PostgreSQL (instance C) | SSH **only from the app group**, 5432 only from the app group and the worker group |

The private instances have no public IP. They can only be reached through the bastion (instance A).

## What Ansible does

| File | Purpose |
|---|---|
| `inventory.ini` | Groups: `frontend` (A), `backend` (B), `db` (C) |
| `ansible.cfg` | Inventory path, SSH connection reuse, pipelining, retries |
| `setup.yml` | Connectivity check, prints the hostname of every server |
| `install-docker.yml` | Installs and starts Docker (simple version) |
| `docker-setup.yml` | Installs Docker, pip and the Python Docker SDK that Ansible's `community.docker` modules need |
| `deploy.yml` | Starts PostgreSQL on `db`, Redis + worker on `backend`, vote + result on `frontend` |
| `group_vars/all.yml` | Shared variables: Docker Hub user, private IPs, database settings |

## Repository layout

```
.
├── main.tf              # All AWS infrastructure
├── ansible.cfg
├── inventory.ini
├── setup.yml            # Connectivity test
├── install-docker.yml
├── docker-setup.yml     # Docker + Docker SDK
├── deploy.yml           # Deploys the 5 services
├── group_vars/all.yml
├── docker-compose.yml   # Run the whole stack locally
├── healthchecks/        # Health check scripts for Redis and PostgreSQL
├── vote/                # Python (Flask) voting UI
├── result/              # Node.js results UI
└── worker/              # .NET worker
```

## Prerequisites

- AWS account and credentials configured (`aws configure`)
- Terraform >= 1.10
- Ansible with the Docker collection: `ansible-galaxy collection install community.docker`
- An existing EC2 key pair in `us-east-1` (default name in `main.tf`: `bhaumik_sep26`) and its `.pem` file in `~/.ssh/`
- An S3 bucket for Terraform state (update the `backend "s3"` block with your own bucket name)
- Docker Hub images for `vote`, `result` and `worker`, with your username set in `group_vars/all.yml` (`dockerhub_user`)

## Deploy

### 1. Build the infrastructure

```bash
terraform init
terraform plan -var="ssh_allowed_cidr=YOUR_PUBLIC_IP/32"
terraform apply -var="ssh_allowed_cidr=YOUR_PUBLIC_IP/32"
```

Terraform prints the public IP of instance A and the private IPs of B and C.

### 2. Configure SSH access through the bastion

The inventory uses the aliases `frontend-1`, `backend-1` and `db-1`. Define them in `~/.ssh/config` with instance A as the jump host (replace the placeholders with the Terraform outputs):

```
Host frontend-1
    HostName <PUBLIC_IP_OF_A>
    User ec2-user
    IdentityFile ~/.ssh/bhaumik_sep26.pem

Host backend-1
    HostName <PRIVATE_IP_OF_B>
    User ec2-user
    IdentityFile ~/.ssh/bhaumik_sep26.pem
    ProxyJump frontend-1

Host db-1
    HostName <PRIVATE_IP_OF_C>
    User ec2-user
    IdentityFile ~/.ssh/bhaumik_sep26.pem
    ProxyJump frontend-1
```

Then put the private IPs of B and C into `group_vars/all.yml` (`backend_private_ip`, `db_private_ip`).

### 3. Configure the servers and deploy

```bash
ansible-playbook setup.yml          # check that all 3 servers are reachable
ansible-playbook docker-setup.yml   # install Docker and the Docker SDK
ansible-playbook deploy.yml         # start all containers
```

### 4. Use the app

- Vote: `http://<PUBLIC_IP_OF_A>:8080`
- Results: `http://<PUBLIC_IP_OF_A>:8081`

### 5. Clean up (important: the NAT Gateway costs roughly $1 per day)

```bash
terraform destroy -var="ssh_allowed_cidr=YOUR_PUBLIC_IP/32"
```

## Run locally with Docker Compose

```bash
docker compose up
```

Vote at <http://localhost:8080>, results at <http://localhost:8081>.

## Secrets

Do not commit real credentials. `.gitignore` excludes `*.pem`, `*.key`, `.env`, `*.tfvars`, `*.tfstate*` and `.terraform/`. The values in `group_vars/all.yml` are lab placeholders for an environment that has been destroyed. For real deployments, use Ansible Vault or AWS Secrets Manager.

## Possible improvements

- Multi-AZ deployment with an Application Load Balancer in front of the vote and result apps
- Move secrets to Ansible Vault or AWS Secrets Manager
- Split `main.tf` into modules and files (`network`, `security`, `compute`)
- Generate the Ansible inventory and SSH config from Terraform outputs instead of copying IPs by hand
- Replace the NAT Gateway with VPC endpoints or a NAT instance to cut costs
- Add a GitHub Actions workflow for `terraform fmt`, `validate`, `tflint` and `ansible-lint`
- Remove the unused private subnet (`10.0.5.0/24`) and set `ssh_allowed_cidr` without a default so no personal IP lives in the repo

## License

Apache-2.0, see [LICENSE](LICENSE).
