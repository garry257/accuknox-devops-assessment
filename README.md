# Wisecow — Containerization, Kubernetes Deployment, TLS, and CI/CD

A complete, production-minded DevOps implementation for **AccuKnox DevOps Trainee Practical Assessment (Problem Statement 1)**: containerizing the original [nyrahul/wisecow](https://github.com/nyrahul/wisecow) application with Docker, deploying it on Kubernetes (Minikube), securing traffic with HTTPS/TLS via the Nginx Ingress Controller, and automating builds and deployments with GitHub Actions.

---

## 1. Project Introduction

**Wisecow** is a lightweight Bash web server that listens on TCP port `4499`. Every time a client sends an HTTP request, it picks a random quote using `fortune`, renders it inside an ASCII cow using `cowsay`, and returns an `HTTP/1.1 200` HTML `<pre>` response.

This project takes that original application—without changing its core behavior—and wraps it in modern DevOps practices: reproducible containerization, declarative Kubernetes orchestration, TLS encryption at the Ingress layer, and automated CI/CD.

---

## 2. Problem Statement & Objectives

**Problem Statement:**
Containerize the Wisecow application, deploy it onto a Kubernetes cluster, expose it internally via a Kubernetes Service, enable secure HTTPS/TLS communication, and automate image builds and deployments using GitHub Actions.

**Objectives:**
1. Preserve and verify the original `wisecow.sh` application locally.
2. Package the application into a lightweight, non-root Docker image (`wisecow-app`).
3. Deploy Wisecow into a dedicated `wisecow` Kubernetes namespace with resource limits, health probes, and multiple replicas.
4. Expose the pods internally with a `ClusterIP` Service.
5. Configure an Nginx Ingress Controller with TLS termination and HTTP-to-HTTPS redirection.
6. Build a GitHub Actions CI/CD pipeline that builds, smoke-tests, and pushes tagged Docker images (`<commit-sha>` and `latest`) and supports configurable Continuous Deployment (CD) to a reachable Kubernetes cluster.

---

## 3. Architecture Diagram

```mermaid
flowchart LR
    User["User / Browser / curl"] -->|"HTTPS :443 (wisecow.local)"| Ingress["Nginx Ingress Controller"]
    User -->|"HTTP :80 (308 Redirect to HTTPS)"| Ingress
    Secret["TLS Secret (wisecow-tls)"] -.->|"Provides Cert & Key"| Ingress
    Ingress -->|"HTTP :80"| Service["ClusterIP Service (wisecow-service)"]
    Service -->|"Targets Port 4499"| Pod1["Wisecow Pod 1 (:4499)"]
    Service -->|"Targets Port 4499"| Pod2["Wisecow Pod 2 (:4499)"]

    subgraph CI_CD["GitHub Actions CI/CD"]
        Dev["Git Push / PR to main"] --> CI["CI: Build & Smoke Test"]
        CI -->|"Push SHA + latest"| Registry["Docker Hub Registry"]
        CI -->|"If CD_ENABLED=true"| CD["CD: kubectl rollout to Remote Cluster"]
    end
```

---

## 4. Technology Stack

| Technology | Purpose (In Simple Terms) |
|---|---|
| **Linux / Ubuntu (`ubuntu:24.04`)** | Operating system environment providing `bash`, `fortune-mod`, `cowsay`, and `netcat-openbsd`. |
| **Git & GitHub** | Version control to track code changes and host the repository. |
| **Docker** | Packages the app and all its dependencies into a portable container image so it runs identically everywhere. |
| **Docker Hub** | Cloud registry that stores and distributes built Docker images. *(GHCR can also be used with `GITHUB_TOKEN`.)* |
| **Kubernetes** | Container orchestrator that runs multiple replicas of the container, monitors health, and restarts failed pods. |
| **Minikube** | Runs a local single-node Kubernetes cluster on your laptop for safe testing. |
| **Nginx Ingress Controller** | Acts as the single front door (reverse proxy) into Kubernetes, routing hostnames and terminating TLS/HTTPS. |
| **OpenSSL / TLS** | Generates cryptographic certificates so traffic between clients and the Ingress Controller is encrypted. |
| **GitHub Actions** | Automation server that builds, tests, pushes Docker images, and deploys updates on every code change. |

---

## 5. Project Folder Structure

```text
AccuKnox_Assessment/
├── Dockerfile                        # Builds the non-root Ubuntu-based wisecow-app container
├── .dockerignore                     # Keeps git metadata, docs, k8s files, and keys out of image context
├── .gitignore                        # Prevents committing TLS private keys, local certs, and FIFO files
├── LICENSE                           # Original Apache-2.0 license from nyrahul/wisecow
├── README.md                         # Project documentation
├── app/
│   └── wisecow.sh                    # Original unmodified Wisecow Bash web server script
├── k8s/
│   ├── namespace.yaml                # Dedicated 'wisecow' Kubernetes namespace
│   ├── deployment.yaml               # 2-replica Deployment with probes, resource limits, non-root securityContext
│   ├── service.yaml                  # ClusterIP Service routing port 80 -> container port 4499
│   ├── ingress.yaml                  # Nginx Ingress with TLS termination and HTTP->HTTPS redirect
│   └── tls-secret.yaml.example       # Safe template showing TLS Secret structure (no real keys)
└── .github/
    └── workflows/
        └── ci-cd.yaml                # GitHub Actions CI build/push + configurable remote CD pipeline
```

> **Note on Structure:** `LICENSE` from the original `nyrahul/wisecow` repository and `.gitignore` were included alongside the expected files to preserve open-source license compliance and protect against accidentally committing local TLS private keys.

---

## 6. Prerequisites

Before running everything locally, install:
- **Linux / Ubuntu** (or **WSL 2 with Ubuntu** on Windows) for local script execution
- **Git** (`git --version`)
- **Docker** / **Docker Desktop** (`docker --version`)
- **kubectl** (`kubectl version --client`)
- **Minikube** (`minikube version`)
- **OpenSSL** (`openssl version`)
- **curl** (`curl --version`)

---

## 7. Local Application Setup (Phase 1)

### How `app/wisecow.sh` Works
- Uses `mkfifo response` to create a Linux named pipe in the current directory.
- Checks that `cowsay` and `fortune` exist in `PATH` (`/usr/games`).
- Runs `nc -lN 4499` (**OpenBSD netcat**) in a loop to accept HTTP connections, generate a random fortune, wrap `cowsay` output in `<pre>...</pre>`, and return `HTTP/1.1 200`.

### Run Locally on Ubuntu / WSL Ubuntu
```bash
# 1. Install dependencies
sudo apt-get update && sudo apt-get install -y fortune-mod cowsay netcat-openbsd

# 2. Ensure /usr/games is in PATH (where Ubuntu installs fortune & cowsay)
export PATH="/usr/games:$PATH"

# 3. Run the application from the app/ directory
cd app
chmod +x wisecow.sh
./wisecow.sh
```

### Verify Locally (in another terminal)
```bash
curl -i http://localhost:4499
```

Expected output:
```text
HTTP/1.1 200


<pre> ____________________________________
< Don't read everything you believe. >
 ------------------------------------
        \   ^__^
         \  (oo)\_______
            (__)\       )\/\
                ||----w |
                ||     ||</pre>
```

---

## 8. Docker Build & Run Instructions (Phase 2)

### Why `ubuntu:24.04`?
`wisecow.sh` relies on `nc -lN 4499`, where `-N` is specific to **OpenBSD netcat (`netcat-openbsd`)**. Lightweight BusyBox-based images (like Alpine) use a different `nc` syntax that would break without modifying the original script. Using `ubuntu:24.04` with `--no-install-recommends` keeps the original script untouched while staying compact (`~42.6 MB` compressed / `188 MB` unpacked).

### Key Security & Best Practices in `Dockerfile`
- Installs only `bash`, `cowsay`, `fortune-mod`, `fortunes-min`, and `netcat-openbsd`, then cleans `/var/lib/apt/lists/*`.
- Adds `/usr/games` to `PATH`.
- Creates a non-root system user `wisecow` (`uid=999`) owning `/app` (required so `mkfifo response` succeeds without root).
- Exposes port `4499` and runs `CMD ["./wisecow.sh"]`.

### Commands: Build, Run, Inspect, Test, Clean Up
```bash
# 1. Build the Docker image
docker build -t wisecow-app:latest .

# 2. Verify image details
docker images wisecow-app:latest

# 3. Run the container in detached mode
docker run -d --name wisecow-container -p 4499:4499 wisecow-app:latest

# 4. Inspect running user (confirms non-root uid=999) and logs
docker exec wisecow-container id
docker logs wisecow-container

# 5. Test HTTP response
curl -i http://localhost:4499

# 6. Stop and remove test container when finished
docker rm -f wisecow-container
```

---

## 9. Kubernetes Setup & Deployment Instructions (Phase 3)

### Start Minikube and Load the Local Image
```bash
# Start local Kubernetes cluster using Docker driver
minikube start --driver=docker

# Load the locally built image into Minikube (avoids pulling from Docker Hub)
minikube image load wisecow-app:latest
```

### Deploy Resources
```bash
kubectl apply -f k8s/namespace.yaml
kubectl apply -f k8s/deployment.yaml
kubectl apply -f k8s/service.yaml

# Wait for both replicas to pass readiness probes
kubectl rollout status deployment/wisecow-deployment -n wisecow --timeout=120s
```

### Inspect & Verify Resources
```bash
# View pods, services, deployments, replicasets, and endpoints
kubectl get all,endpoints -n wisecow

# Check logs from the pods
kubectl logs -l app=wisecow -n wisecow --tail=20

# Test the internal ClusterIP Service from your machine via port-forward
kubectl port-forward svc/wisecow-service 8080:80 -n wisecow
# In another terminal:
curl -i http://127.0.0.1:8080
```

### Troubleshoot & Delete Resources
```bash
# Describe pods or events if a pod is not Ready
kubectl describe pod -l app=wisecow -n wisecow
kubectl get events -n wisecow --sort-by=.lastTimestamp

# Delete all Wisecow Kubernetes resources
kubectl delete -f k8s/ingress.yaml --ignore-not-found
kubectl delete -f k8s/service.yaml
kubectl delete -f k8s/deployment.yaml
kubectl delete -f k8s/namespace.yaml
```

---

## 10. Kubernetes Service Explanation

- **`type: ClusterIP`** ([k8s/service.yaml](file:///c:/Users/kadam/OneDrive/Desktop/AccuKnox_Assessment/k8s/service.yaml)) gives the application a stable internal virtual IP (`10.96.x.x`) inside the cluster. Because pods are ephemeral and get new IPs whenever they restart, other components (like the Ingress Controller) always talk to `wisecow-service` instead of individual pod IPs.
- **Port Mapping (`port: 80` -> `targetPort: http` / `4499`)**: External/Ingress traffic talks to the Service on standard HTTP port `80`, and the Service forwards traffic to container port `4499` on any healthy pod matching `app: wisecow`.
- **Health Probes** ([k8s/deployment.yaml](file:///c:/Users/kadam/OneDrive/Desktop/AccuKnox_Assessment/k8s/deployment.yaml)): Both `readinessProbe` and `livenessProbe` use `httpGet` on `/` port `4499`. Only pods returning `HTTP/1.1 200` are added to Service Endpoints.

---

## 11. TLS Configuration & HTTPS Testing (Phase 4)

### Step 1: Enable the Nginx Ingress Controller
```bash
minikube addons enable ingress

# Wait until the Ingress Controller pod is Ready
kubectl wait --namespace ingress-nginx \
  --for=condition=ready pod \
  --selector=app.kubernetes.io/component=controller \
  --timeout=180s
```

### Step 2: Generate a Self-Signed Certificate & Create the Kubernetes TLS Secret
Generate the certificate in a temporary directory outside the repository so private keys are never committed to Git:

```bash
# Linux / macOS / WSL / Git Bash:
mkdir -p /tmp/wisecow-tls
openssl req -x509 -nodes -days 365 -newkey rsa:2048 \
  -keyout /tmp/wisecow-tls/tls.key \
  -out /tmp/wisecow-tls/tls.crt \
  -subj "/CN=wisecow.local/O=wisecow" \
  -addext "subjectAltName=DNS:wisecow.local"

kubectl create secret tls wisecow-tls \
  --namespace wisecow \
  --cert=/tmp/wisecow-tls/tls.crt \
  --key=/tmp/wisecow-tls/tls.key
```

*(On Windows PowerShell, use `$env:TEMP\wisecow-tls` instead of `/tmp/wisecow-tls`.)*

### Step 3: Apply the Ingress Resource
```bash
kubectl apply -f k8s/ingress.yaml
kubectl get ingress,secret -n wisecow
```

The annotations in [k8s/ingress.yaml](file:///c:/Users/kadam/OneDrive/Desktop/AccuKnox_Assessment/k8s/ingress.yaml):
- `nginx.ingress.kubernetes.io/ssl-redirect: "true"`
- `nginx.ingress.kubernetes.io/force-ssl-redirect: "true"`

automatically redirect plain `http://wisecow.local` requests (`308 Permanent Redirect`) to `https://wisecow.local`.

### Step 4: Verify HTTPS Communication
Forward ports `8443` (HTTPS) and `8080` (HTTP) to the Nginx Ingress Controller service:

```bash
kubectl port-forward -n ingress-nginx svc/ingress-nginx-controller 8443:443 8080:80
```

In a second terminal:
```bash
# 1. Verify HTTP -> HTTPS redirect (returns 308 Permanent Redirect -> https://wisecow.local)
curl -i --resolve wisecow.local:8080:127.0.0.1 http://wisecow.local:8080/

# 2. Verify HTTPS using your generated certificate (strict TLS verification, no -k)
curl -i --cacert /tmp/wisecow-tls/tls.crt \
  --resolve wisecow.local:8443:127.0.0.1 \
  https://wisecow.local:8443/
```

*(Optionally, if you run `minikube tunnel` in an Administrator terminal and map `127.0.0.1 wisecow.local` in your hosts file, you can access `https://wisecow.local` directly on port 443.)*

### About Browser Certificate Warnings
When opening `https://wisecow.local` in a browser using a self-signed certificate, the browser displays a warning such as **`Your connection is not private` (`ERR_CERT_AUTHORITY_INVALID`)**. This happens because the certificate was signed locally by OpenSSL rather than a publicly trusted Certificate Authority (CA) in your OS/browser trust store. Encryption is active, but the browser cannot independently verify identity. For local testing you can proceed past the warning or trust `tls.crt` locally.

### Production TLS with `cert-manager` and Let's Encrypt
In a real production cluster with a public domain name, replace the manual self-signed Secret with **cert-manager** and **Let's Encrypt**:
1. Install cert-manager in the cluster (`kubectl apply -f https://github.com/cert-manager/cert-manager/releases/latest/download/cert-manager.yaml`).
2. Create a `ClusterIssuer` pointing to `https://acme-v02.api.letsencrypt.org/directory` using the `http01` (Nginx Ingress) solver.
3. Add `cert-manager.io/cluster-issuer: "letsencrypt-prod"` to `k8s/ingress.yaml` and point `spec.tls[0].hosts` to your real domain (e.g., `wisecow.example.com`). cert-manager automatically issues and renews trusted TLS certificates into the `wisecow-tls` Secret.

---

## 12. GitHub Actions CI/CD Explanation (Phases 5 & 6)

The pipeline in [.github/workflows/ci-cd.yaml](file:///c:/Users/kadam/OneDrive/Desktop/AccuKnox_Assessment/.github/workflows/ci-cd.yaml) has two jobs:

1. **CI (`build-and-push`) — Runs on `pull_request` and `push` to `main`:**
   - Checks out the repo and sets up Docker Buildx.
   - Builds `wisecow-app` and runs a live container smoke test (`docker run` + `curl` checking `<pre>` output and non-root `id`).
   - On `push` to `main`, authenticates to Docker Hub using GitHub Secrets and pushes two tags:
     - `<DOCKERHUB_USERNAME>/wisecow-app:<git-commit-sha>` (immutable tag for exact rollback/traceability)
     - `<DOCKERHUB_USERNAME>/wisecow-app:latest`
   - Fails immediately if the build, smoke test, login, or push fails.
   - *(Note: If you prefer GitHub Container Registry `ghcr.io`, replace `docker/login-action` credentials with `registry: ghcr.io`, `username: ${{ github.actor }}`, `password: ${{ secrets.GITHUB_TOKEN }}`, and prefix image names with `ghcr.io/${{ github.repository_owner }}`.)*

2. **Configurable CD (`deploy-to-kubernetes`) — Runs only when `CD_ENABLED == 'true'`:**
   - Because a local Minikube cluster on your laptop cannot be reached from GitHub-hosted cloud runners, CD is gated by the repository variable `vars.CD_ENABLED == 'true'`.
   - When enabled against a remotely accessible Kubernetes cluster (EKS, GKE, AKS, or a public-IP cluster), it decodes `secrets.KUBE_CONFIG_DATA`, applies the `k8s/` manifests, updates `wisecow-deployment` to the exact `<git-commit-sha>` image tag (`kubectl set image`), waits for `kubectl rollout status`, verifies pods/services/ingress, and deletes the temporary kubeconfig file (`if: always()`).
   - **Verification note:** Local Minikube deployment and HTTPS Ingress were tested end-to-end on this machine. The remote `deploy-to-kubernetes` job is configured according to best practices, though it has not been executed against a live remote cluster yet.

### Local Minikube Deployment Workflow (After CI Pushes an Image)
When using local Minikube instead of a remote cluster, pull the CI-built image or load your local image and roll out:
```bash
# Option A: Pull image pushed by GitHub Actions
kubectl set image deployment/wisecow-deployment \
  wisecow=<DOCKERHUB_USERNAME>/wisecow-app:<COMMIT_SHA> -n wisecow
kubectl rollout status deployment/wisecow-deployment -n wisecow

# Option B: Use local build in Minikube
docker build -t wisecow-app:latest .
minikube image load wisecow-app:latest
kubectl rollout restart deployment/wisecow-deployment -n wisecow
```

---

## 13. GitHub Secrets & Variables Configuration

Go to your GitHub repository -> **Settings** -> **Secrets and variables** -> **Actions**:

### Repository Secrets (Required)
| Secret Name | Purpose | How to Create |
|---|---|---|
| `DOCKERHUB_USERNAME` | Your Docker Hub username | Enter your Docker Hub account username. |
| `DOCKERHUB_TOKEN` | Docker Hub Personal Access Token | Docker Hub -> Account Settings -> Security -> New Access Token (Read & Write). |
| `KUBE_CONFIG_DATA` | Base64-encoded kubeconfig *(only required if enabling remote CD)* | Run `base64 -w 0 ~/.kube/config` (Linux/macOS) or `[Convert]::ToBase64String([IO.File]::ReadAllBytes("$HOME\.kube\config"))` (PowerShell). |

### Repository Variables (Optional, for Remote CD)
| Variable Name | Value | Purpose |
|---|---|---|
| `CD_ENABLED` | `true` (or omit/`false` for local-only Minikube) | Controls whether the `deploy-to-kubernetes` job runs after `build-and-push`. |

---

## 14. Troubleshooting Common Errors

| Issue | Root Cause | Solution |
|---|---|---|
| `Install prerequisites.` in container | `fortune` and `cowsay` live in `/usr/games`, which is omitted from default non-root `PATH`. | Ensure `ENV PATH="/usr/games:${PATH}"` is set in `Dockerfile`. |
| `nc: invalid option -- 'N'` | BusyBox/Alpine `nc` does not support `-lN`. | Use Ubuntu/Debian with `netcat-openbsd`. |
| `exec ./wisecow.sh: no such file or directory` | Windows CRLF (`\r\n`) line endings in `app/wisecow.sh`. | Convert `app/wisecow.sh` to Linux `LF` (`\n`) line endings. |
| `mkfifo: cannot create fifo 'response': Permission denied` | Non-root user does not own `/app` `WORKDIR`. | Run `chown -R wisecow:wisecow /app` in `Dockerfile` and match `fsGroup: 999` in Kubernetes. |
| `ErrImageNeverPull` or `ImagePullBackOff` in Minikube | Minikube cannot see Docker images built on the host until loaded. | Run `minikube image load wisecow-app:latest` and use `imagePullPolicy: IfNotPresent`. |
| `curl https://wisecow.local` fails with certificate error | Self-signed certificate is not trusted by default CA store. | Pass `--cacert /tmp/wisecow-tls/tls.crt` (or `-k` for quick local check). |

---

## 15. Screenshots

Add your verification screenshots here before submitting:
- `[ ]` Local `wisecow.sh` running on port `4499` and `curl` output
- `[ ]` `docker build` and `docker run` + `curl http://localhost:4499` output
- `[ ]` `kubectl get all,ingress -n wisecow` showing 2/2 Running pods and Ingress address
- `[ ]` Browser / `curl` HTTPS response from `https://wisecow.local` showing TLS certificate details
- `[ ]` GitHub Actions `Wisecow CI/CD Pipeline` run passing on `main`

---

## 16. Final Verification Checklist

- [x] Original `wisecow.sh` preserved and verified locally on port `4499`
- [x] `Dockerfile` builds lightweight Ubuntu image running as non-root user `wisecow` (`uid=999`)
- [x] `.dockerignore` and `.gitignore` exclude secrets, keys, and unnecessary files
- [x] Container tested locally via `docker run` and `curl http://localhost:4499`
- [x] Kubernetes `Namespace`, `Deployment` (2 replicas, resource limits, readiness/liveness probes), and `ClusterIP` `Service` deployed and verified on Minikube
- [x] Nginx Ingress Controller enabled and TLS configured via `wisecow-tls` Secret
- [x] HTTP (`308` redirect) and HTTPS (`200` cowsay response) verified end-to-end through Ingress
- [x] No private keys or hardcoded credentials committed to the repository (`tls-secret.yaml.example` provided)
- [x] GitHub Actions CI/CD workflow created in `.github/workflows/ci-cd.yaml`
- [x] Comprehensive `README.md` with Mermaid diagram, commands, secrets guide, and troubleshooting


---

# Problem Statement 2 – Bash Automation Scripts

## 1. Introduction

This section covers **Problem Statement 2** of the AccuKnox DevOps Trainee Practical Assessment: building two production-minded **Bash automation scripts** to monitor Linux system health and verify HTTP/HTTPS application availability, complete with configurable thresholds/timeouts, structured terminal reports, error handling, and timestamped logging.

---

## 2. Objective 1 – System Health Monitoring

**[scripts/system_monitor.sh](file:///c:/Users/kadam/OneDrive/Desktop/AccuKnox_Assessment/scripts/system_monitor.sh)** inspects real-time Linux resource utilization and active processes, compares metrics against configurable warning thresholds (default: `80%`), prints a formatted report, and logs results and warnings with timestamps.

---

## 3. Objective 4 – Application Health Checker

**[scripts/app_health_checker.sh](file:///c:/Users/kadam/OneDrive/Desktop/AccuKnox_Assessment/scripts/app_health_checker.sh)** probes any HTTP/HTTPS URL with `curl` using a configurable timeout (default: `10` seconds), classifies the application as `UP` (`HTTP 200–299`) or `DOWN` (`HTTP 300–599`, connection refused, DNS failure, or timeout), reports response time, and logs every check.

---

## 4. Features of Both Scripts

### `system_monitor.sh`
- **Real CPU usage** calculated from `/proc/stat` across a 1-second sample window (no hardcoded values).
- **Memory monitoring** via `free -m` (total MB, used MB, and utilization percentage).
- **Root filesystem disk monitoring** via `df -Ph /`.
- **Top 5 CPU-consuming and Top 5 Memory-consuming processes** via `ps`.
- **Customizable thresholds** via CLI flags (`-c`, `-m`, `-d`) or environment variables (`CPU_THRESHOLD`, `MEMORY_THRESHOLD`, `DISK_THRESHOLD`), defaulting to `80%`.
- **Automatic timestamped logging** into `scripts/logs/system_monitor.log` (creates `scripts/logs/` automatically).
- **Graceful error handling** for missing commands, invalid thresholds, and metric read failures.

### `app_health_checker.sh`
- **Accepts target URL** via command-line argument.
- **HTTP/HTTPS status classification**: `200–299` → `UP`; `300–599`, connection refused, DNS error, or timeout → `DOWN`.
- **Measures total response time** in seconds via `curl`.
- **Customizable timeout** via `-t <seconds>` or `TIMEOUT` environment variable (default: `10` seconds), plus optional `-k` for self-signed HTTPS certificates.
- **Clean error handling** for missing `curl`, missing URL, invalid URL syntax, and unreachable hosts without noisy raw errors.
- **Automatic timestamped logging** into `scripts/logs/app_health.log`.

---

## 5. Project Folder Structure

```text
AccuKnox_Assessment/
├── Dockerfile                        # Problem Statement 1
├── .dockerignore
├── .gitignore
├── LICENSE
├── README.md                         # Combined documentation (PS1 + PS2)
├── app/
│   └── wisecow.sh
├── k8s/
│   ├── namespace.yaml
│   ├── deployment.yaml
│   ├── service.yaml
│   ├── ingress.yaml
│   └── tls-secret.yaml.example
├── .github/
│   └── workflows/
│       └── ci-cd.yaml
└── scripts/                          # Problem Statement 2
    ├── system_monitor.sh             # System Health Monitoring script
    ├── app_health_checker.sh         # Application Health Checker script
    └── logs/                         # Created automatically on first run
        ├── system_monitor.log
        └── app_health.log
```

---

## 6. Prerequisites

On Ubuntu / Linux (or WSL 2 Ubuntu on Windows):
- `bash` (4.0+)
- Standard core Linux utilities: `hostname`, `date`, `awk`, `free`, `df`, `ps`, `sleep`
- `curl` (for `app_health_checker.sh`)
- `shellcheck` *(optional, for static script linting)*

---

## 7. Installation Instructions

```bash
# Install curl and optional ShellCheck on Ubuntu/Debian
sudo apt-get update && sudo apt-get install -y curl shellcheck

# Make both scripts executable
chmod +x scripts/system_monitor.sh scripts/app_health_checker.sh
```

---

## 8. Execution Commands

### Run System Health Monitor
```bash
# Run with default 80% thresholds
./scripts/system_monitor.sh

# Customize thresholds via CLI flags (-c CPU, -m Memory, -d Disk)
./scripts/system_monitor.sh -c 75 -m 85 -d 90

# Or via environment variables
CPU_THRESHOLD=70 MEMORY_THRESHOLD=75 DISK_THRESHOLD=85 ./scripts/system_monitor.sh

# View help
./scripts/system_monitor.sh -h
```

### Run Application Health Checker
```bash
# Check an HTTP endpoint (default 10s timeout)
./scripts/app_health_checker.sh http://localhost:4499

# Customize timeout (-t seconds)
./scripts/app_health_checker.sh -t 5 http://localhost:4499

# Check a self-signed HTTPS endpoint (-k)
./scripts/app_health_checker.sh -k -t 5 https://wisecow.local:8443

# View help
./scripts/app_health_checker.sh -h
```

---

## 9. Explanation of Important Bash Commands

| Command / Construct | Purpose (In Simple Language) |
|---|---|
| `read -r ... < /proc/stat` + `awk` | Reads Linux kernel CPU counters twice (1 second apart) and calculates real CPU busy percentage without relying on localized `top` output. |
| `free -m` | Shows system RAM in megabytes (`Mem:` row gives total and used memory). |
| `df -Ph /` | Shows root disk `/` usage in POSIX single-line, human-readable format so `awk` always parses columns reliably. |
| `ps -eo pid,comm,%cpu,%mem --sort=-%cpu \| head -n 6` | Lists running processes sorted from highest CPU usage to lowest, keeping the header + top 5 rows. |
| `curl -s -o /dev/null -w "%{http_code}\|%{time_total}"` | Sends a silent HTTP request, discards the page body, and prints only the HTTP status code and response duration. |
| `getopts` | Built-in Bash option parser for clean CLI flags like `-c`, `-m`, `-d`, `-t`, `-k`, and `-h`. |
| `bash -n <script>` | Checks Bash syntax for errors without executing the script. |
| `shellcheck <script>` | Static analyzer that warns about quoting, portability, or subtle Bash bugs. |

---

## 10. Expected Output Examples

### `system_monitor.sh`
```text
========== SYSTEM HEALTH REPORT ==========

Hostname       : LAPTOP-U28DBK8H
Date           : 2026-12-09 20:26:40

CPU Usage      : 8%
CPU Status     : NORMAL (Threshold: 80%)

Memory Usage   : 26% (1995MB / 7783MB)
Memory Status  : NORMAL (Threshold: 80%)

Disk Usage     : 1% (1.8G / 1007G)
Disk Status    : NORMAL (Threshold: 80%)

Top CPU Processes:
    PID COMMAND         %CPU %MEM
      1 systemd          2.8  0.1
...

Top Memory Processes:
    PID COMMAND         %MEM %CPU
    215 unattended-upgr  0.4  0.8
...

Overall Status : HEALTHY

===========================================
```

### `app_health_checker.sh`
```text
======= APPLICATION HEALTH CHECK =======

Application URL : http://127.0.0.1:18080/ok
HTTP Status     : 200
Response Time   : 0.001420 seconds
Application     : UP
Date            : 2026-12-09 20:27:47

========================================
```

---

## 11. Log File Locations

- **System Monitor Log:** `scripts/logs/system_monitor.log`
- **Application Health Log:** `scripts/logs/app_health.log`

Both scripts automatically create `scripts/logs/` on their first run and append timestamped `[INFO]`, `[WARNING]`, and `[ERROR]` entries.

---

## 12. Testing Procedures

### Syntax & Static Analysis
```bash
bash -n scripts/system_monitor.sh
bash -n scripts/app_health_checker.sh
shellcheck scripts/system_monitor.sh scripts/app_health_checker.sh
```

### System Monitor Test Cases
1. Run `./scripts/system_monitor.sh` (verify real CPU, Memory, Disk, Top 5 processes, and `HEALTHY` status).
2. Run `./scripts/system_monitor.sh -c 1 -m 1 -d 1` (verify `WARNING` triggers when usage exceeds thresholds).
3. Run `./scripts/system_monitor.sh -c 150` (verify invalid threshold error handling).
4. Run `PATH=/nonexistent /bin/bash ./scripts/system_monitor.sh` (verify missing dependency detection).
5. Inspect `scripts/logs/system_monitor.log`.

### Application Health Checker Test Cases
1. Probe a live HTTP `200` server (expect `UP`, exit `0`).
2. Probe an HTTP `404` endpoint (expect `DOWN`, exit `1`).
3. Probe a slow endpoint sleeping 4s with `-t 2` (expect `000 (Request Timeout (2s))`, `DOWN`, exit `1`).
4. Probe an unused local port (expect `000 (Connection Refused)`, `DOWN`, exit `1`).
5. Probe an unresolvable domain (expect `000 (DNS Resolution Failed)`, `DOWN`, exit `1`).
6. Pass an invalid URL `not-a-url` and missing URL (expect helpful error messages, exit `1`).
7. Run with `PATH=/nonexistent` (expect missing `curl` error handling, exit `1`).
8. Inspect `scripts/logs/app_health.log`.

---

## 13. Actual Testing Results

All tests below were executed in **WSL 2 Ubuntu** on this workstation:

- **Syntax & ShellCheck:** `bash -n` and `shellcheck` passed on both `scripts/system_monitor.sh` and `scripts/app_health_checker.sh` with **0 errors and 0 warnings**.
- **`system_monitor.sh`:**
  - Default run: measured `CPU Usage: 8% (NORMAL)`, `Memory Usage: 26% (1995MB / 7783MB) (NORMAL)`, `Disk Usage: 1% (1.8G / 1007G) (NORMAL)`, displayed Top 5 CPU and Top 5 Memory processes, and reported `Overall Status: HEALTHY`.
  - Low-threshold test (`-c 1 -m 1 -d 1`): measured `CPU Usage: 6% (WARNING)` and `Memory Usage: 26% (WARNING)`, reported `Overall Status: WARNING`, and logged `[WARNING]` entries to `scripts/logs/system_monitor.log`.
  - Error handling: `-c 150` exited with `Error: CPU threshold must be an integer between 1 and 100 (got '150').`; empty `PATH` exited cleanly with `Error: Missing required command(s): hostname date awk free df ps sleep`.
- **`app_health_checker.sh`** (tested against a temporary local Python HTTP test server on `127.0.0.1:18080`):
  - `http://127.0.0.1:18080/ok` → `HTTP Status: 200`, `Response Time: 0.001420 seconds`, `Application: UP` (`exit 0`).
  - `http://127.0.0.1:18080/missing` → `HTTP Status: 404`, `Application: DOWN` (`exit 1`).
  - `-t 2 http://127.0.0.1:18080/slow` → `HTTP Status: 000 (Request Timeout (2s))`, `Response Time: 2.002552 seconds`, `Application: DOWN` (`exit 1`).
  - `http://127.0.0.1:18999` → `HTTP Status: 000 (Connection Refused)`, `Application: DOWN` (`exit 1`).
  - `-t 3 http://nonexistent.invalid.local` → `HTTP Status: 000 (DNS Resolution Failed)`, `Application: DOWN` (`exit 1`).
  - Invalid URL (`not-a-url`), missing URL, and missing `curl` (`PATH=/nonexistent`) all exited `1` with clear error messages, and all runs were logged with timestamps in `scripts/logs/app_health.log`.

---

## 14. Screenshots

Add your Problem Statement 2 verification screenshots here before submitting:
- `[ ]` `system_monitor.sh` normal output and threshold warning output
- `[ ]` `app_health_checker.sh` UP (`200`) and DOWN (`404` / connection refused / timeout) outputs
- `[ ]` `scripts/logs/system_monitor.log` and `scripts/logs/app_health.log` contents
- `[ ]` `bash -n` and `shellcheck` verification output
