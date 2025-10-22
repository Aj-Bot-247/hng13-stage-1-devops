# HNG Stage 1 DevOps Task: Automated Deployment Script

This repository contains a robust Bash script (`deploy.sh`) that automates the setup, deployment, and configuration of a Dockerized application on a remote Linux server.

## Description

The `deploy.sh` script is a single, executable file designed to handle a full deployment workflow from a local machine to a remote server. It collects necessary parameters from the user, prepares the remote environment by installing dependencies, deploys a containerized application, and configures Nginx as a reverse proxy. The script includes comprehensive logging, error handling, and is idempotent, meaning it can be run multiple times safely.

## Features

-   **Interactive Parameter Collection:** Gathers Git and SSH details from the user.
-   **Automated Environment Setup:** Installs Docker, Docker Compose, and Nginx on the remote server.
-   **Git Integration:** Clones a repository or pulls the latest changes if it already exists.
-   **Docker Deployment:** Supports deployment using either a `Dockerfile` or a `docker-compose.yml` file.
-   **Nginx Reverse Proxy:** Automatically configures Nginx to forward traffic from port 80 to the application's container port.
-   **Idempotent:** Safe to re-run without causing errors. It handles existing containers and configurations gracefully.
-   **Detailed Logging:** All actions are logged to a timestamped file (e.g., `deploy_20251022_130000.log`).
-   **Cleanup Functionality:** Includes a `--cleanup` flag to remove all deployed resources from the remote server.

## Prerequisites

To run this script on your **local machine**, you will need:
-   `git`
-   `ssh`
-   `scp`
-   `curl`
-   A valid SSH private key that has been added to your remote server's `~/.ssh/authorized_keys` file.

## How to Use

1.  **Clone the repository:**
    ```bash
    git clone [https://github.com/Aj-Bot-247/hng13-stage-1-devops.git](https://github.com/Aj-Bot-247/hng13-stage-1-devops.git)
    cd hng13-stage-1-devops
    ```

2.  **Make the script executable:**
    ```bash
    chmod +x deploy.sh
    ```

3.  **Run the script:**
    ```bash
    ./deploy.sh
    ```

4.  **Follow the prompts:** The script will ask for your Git repository URL, a Personal Access Token (PAT), server IP address, SSH username, path to your SSH key, and the application's port.

## Cleanup

To remove the application, Docker containers, and Nginx configuration from the remote server, run the script with the `--cleanup` flag:
```bash
./deploy.sh --cleanup