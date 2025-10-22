#!/bin/bash
#
# HNG Stage 1 DevOps Task: Automated Deployment Script
# Author: [Your Fullname Here]
#
# v3: Fixed Bash syntax errors in deploy_application (removed '{' and '}' and added 'then'/'fi').
#
# This script automates the setup, deployment, and configuration
# of a Dockerized application on a remote Linux (Ubuntu/Debian) server.
#
# Features:
# - Collects and validates user input
# - Clones or pulls a Git repository
# - Verifies project structure (Dockerfile or docker-compose.yml)
# - Prepares remote server (installs Docker, Docker Compose, Nginx)
# - Deploys application using Docker or Docker Compose
# - Configures Nginx as a reverse proxy
# - Validates the deployment
# - Logs all actions to a timestamped file
# - Includes error handling and traps
# - Idempotent: safe to re-run
# - Optional --cleanup flag to remove all resources
#

# --- Global Variables & Configuration ---
# Exit immediately if a command exits with a non-zero status.
set -e
# Treat unset variables as an error.
set -o nounset
# Pipelines fail on the first command that fails.
set -o pipefail

SCRIPT_NAME=$(basename "$0")
LOG_FILE="deploy_$(date +%Y%m%d_%H%M%S).log"

# --- Color Codes for Logging ---
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# --- Logging Functions ---
# Logs a message to stdout and to the log file.
log() {
    local level="$1"
    local message="$2"
    local color="$3"
    local timestamp=$(date +'%Y-%m-%d %H:%M:%S')
    
    # Log to console with color
    echo -e "${color}[$timestamp] [$SCRIPT_NAME] [$level] $message${NC}"
    # Log to file without color
    echo "[$timestamp] [$SCRIPT_NAME] [$level] $message" >> "$LOG_FILE"
}

log_info() { log "INFO" "$1" "$BLUE"; }
log_success() { log "SUCCESS" "$1" "$GREEN"; }
log_warn() { log "WARN" "$1" "$YELLOW"; }
log_error() { log "ERROR" "$1" "$RED"; }

# --- Error Handling ---
# This function is called by 'trap' on any script error.
handle_error() {
    local exit_code=$?
    local line_number=$1
    log_error "Script failed at line $line_number with exit code $exit_code."
    log_error "Please check '$LOG_FILE' for more details."
    exit "$exit_code"
}

# Register the error handler
trap 'handle_error $LINENO' ERR

# --- Helper Function: Check Command Existence ---
command_exists() {
    command -v "$1" >/dev/null 2>&1
}

# --- Task 1: Collect Parameters ---
get_user_input() {
    log_info "Collecting user parameters..."

    read -p "Enter Git Repository URL (https): " GIT_URL
    while [[ -z "$GIT_URL" ]]; do
        log_warn "Git URL cannot be empty."
        read -p "Enter Git Repository URL: " GIT_URL
    done

    read -sp "Enter Personal Access Token (PAT): " GIT_PAT
    echo
    while [[ -z "$GIT_PAT" ]]; do
        log_warn "PAT cannot be empty."
        read -sp "Enter Personal Access Token (PAT): " GIT_PAT
        echo
    done

    read -p "Enter Branch name (default: main): " GIT_BRANCH
    GIT_BRANCH=${GIT_BRANCH:-main}

    read -p "Enter Remote Server IP Address: " SERVER_IP
    while [[ -z "$SERVER_IP" ]]; do
        log_warn "Server IP cannot be empty."
        read -p "Enter Remote Server IP Address: " SERVER_IP
    done

    read -p "Enter Remote Server SSH Username: " SERVER_USER
    while [[ -z "$SERVER_USER" ]]; do
        log_warn "SSH Username cannot be empty."
        read -p "Enter Remote Server SSH Username: " SERVER_USER
    done

    read -p "Enter path to SSH Private Key (e.g., ~/.ssh/id_rsa): " SSH_KEY
    while [[ ! -f "$SSH_KEY" ]]; do
        log_warn "SSH key file not found at '$SSH_KEY'."
        log_warn "Please enter the FULL absolute path (e.g., /c/Users/YourUser/.ssh/id_rsa)"
        read -p "Enter path to SSH Private Key: " SSH_KEY
    done
    SSH_KEY=$(realpath "$SSH_KEY") # Get absolute path

    read -p "Enter Application Port (internal container port, e.g., 3000): " APP_PORT
    while ! [[ "$APP_PORT" =~ ^[0-9]+$ ]] || [ "$APP_PORT" -lt 1 ] || [ "$APP_PORT" -gt 65535 ]; do
        log_warn "Please enter a valid port number (1-65535)."
        read -p "Enter Application Port: " APP_PORT
    done

    # --- Define derived variables ---
    REPO_NAME=$(basename "$GIT_URL" .git)
    REPO_DIR="./$REPO_NAME"
    # Create authenticated URL for cloning
    AUTH_GIT_URL=$(echo "$GIT_URL" | sed "s|https://|https://oauth2:${GIT_PAT}@|")
    
    # SSH/SCP command helpers
    log_warn "Using 'StrictHostKeyChecking=no' for SSH. This is insecure and for testing only."
    SSH_CMD="ssh -i $SSH_KEY -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null ${SERVER_USER}@${SERVER_IP}"
    SCP_CMD="scp -i $SSH_KEY -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -r"

    log_success "All parameters collected."
}

# --- Task 2: Clone the Repository ---
clone_or_pull_repo() {
    log_info "Cloning/Pulling repository: $GIT_URL"
    
    if [ -d "$REPO_DIR" ]; then
        log_info "Directory '$REPO_DIR' already exists. Pulling latest changes..."
        (cd "$REPO_DIR" && git pull origin "$GIT_BRANCH" && git checkout "$GIT_BRANCH")
    else
        log_info "Cloning new repository..."
        git clone --branch "$GIT_BRANCH" "$AUTH_GIT_URL" "$REPO_DIR"
    fi
    log_success "Repository is up to date at '$REPO_DIR'."
}

# --- Task 3: Navigate and Verify Project ---
verify_project() {
    log_info "Navigating into '$REPO_DIR' and verifying project structure..."
    if ! cd "$REPO_DIR"; then
        log_error "Failed to cd into '$REPO_DIR'."
        exit 2
    fi

    if [ -f "docker-compose.yml" ]; then
        log_success "Found 'docker-compose.yml'. Using Docker Compose strategy."
        DEPLOY_METHOD="compose"
    elif [ -f "Dockerfile" ]; then
        log_success "Found 'Dockerfile'. Using Dockerfile strategy."
        DEPLOY_METHOD="dockerfile"
    else
        log_error "Neither 'docker-compose.yml' nor 'Dockerfile' found in project root."
        cd .. # Go back up
        exit 3
    fi
    
    # Go back to original directory for scp
    cd ..
    log_info "Project structure verified."
}

# --- Task 4 & 5: Prepare the Remote Environment ---
prepare_remote_server() {
    log_info "Connecting to $SERVER_USER@$SERVER_IP to prepare environment..."
    
    # Task 4: SSH Connectivity Check
    if ! $SSH_CMD "exit"; then
           log_error "SSH connection failed. Check IP, user, and key."
           exit 4
    fi
    log_success "SSH connection to $SERVER_IP successful."

    # Task 5: Prepare Environment
    log_info "Updating packages and installing dependencies (Docker, Docker Compose, Nginx)..."
    
    # Use SSH Here Document for cleaner remote execution
    # The 'EOF' is quoted to prevent local shell expansion.
    $SSH_CMD 'bash -s' << 'EOF' 2>&1 | tee -a "$LOG_FILE"
        set -e
        echo "--- Remote: Updating packages ---" | tee -a /tmp/deploy.log
        sudo DEBIAN_FRONTEND=noninteractive apt-get update -y
        
        echo "--- Remote: Installing prerequisites (curl, gnupg, nginx) ---" | tee -a /tmp/deploy.log
        sudo DEBIAN_FRONTEND=noninteractive apt-get install -y apt-transport-https ca-certificates curl gnupg lsb-release nginx
        
        echo "--- Remote: Checking Docker ---" | tee -a /tmp/deploy.log
        if ! command -v docker &> /dev/null; then
            echo "--- Remote: Installing Docker ---" | tee -a /tmp/deploy.log
            sudo mkdir -p /etc/apt/keyrings
            curl -fsSL https://download.docker.com/linux/ubuntu/gpg | sudo gpg --dearmor -o /etc/apt/keyrings/docker.gpg
            echo \
              "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu \
              $(lsb_release -cs) stable" | sudo tee /etc/apt/sources.list.d/docker.list > /dev/null
            sudo apt-get update -y
            sudo apt-get install -y docker-ce docker-ce-cli containerd.io
        else
            echo "--- Remote: Docker is already installed ---" | tee -a /tmp/deploy.log
        fi

        echo "--- Remote: Checking Docker Compose (v1) ---" | tee -a /tmp/deploy.log
        if ! command -v docker-compose &> /dev/null; then
            echo "--- Remote: Installing Docker Compose (v1) ---" | tee -a /tmp/deploy.log
            # This method of getting the latest version is robust
            COMPOSE_VERSION=$(curl -s https://api.github.com/repos/docker/compose/releases/latest | grep '"tag_name":' | sed -E 's/.*"([^"]+)".*/\1/')
            if [ -z "$COMPOSE_VERSION" ]; then
                echo "--- Remote: ERROR: Could not get Docker Compose version. Installing fixed fallback. ---"
                COMPOSE_VERSION="v2.24.6" # Hardcoded fallback version
            fi
            echo "--- Remote: Installing Docker Compose version $COMPOSE_VERSION ---"
            sudo curl -L "https://github.com/docker/compose/releases/download/$COMPOSE_VERSION/docker-compose-$(uname -s)-$(uname -m)" -o /usr/local/bin/docker-compose
            sudo chmod +x /usr/local/bin/docker-compose
        else
            echo "--- Remote: Docker Compose is already installed ---" | tee -a /tmp/deploy.log
        fi

        echo "--- Remote: Adding user $USER to docker group (new login required to take effect) ---" | tee -a /tmp/deploy.log
        # $USER is the remote user (e.g., 'root')
        sudo usermod -aG docker $USER || echo "User already in docker group or usermod failed (non-critical)"

        echo "--- Remote: Enabling and starting services ---" | tee -a /tmp/deploy.log
        sudo systemctl enable docker && sudo systemctl start docker
        sudo systemctl enable nginx && sudo systemctl start nginx

        echo "--- Remote: Verifying installations ---" | tee -a /tmp/deploy.log
        docker --version
        docker-compose --version
        nginx -v
        
        echo "--- Remote: Environment preparation complete ---" | tee -a /tmp/deploy.log
EOF
    # End of Here Document

    # Check the exit status of the SSH command (index 0 of PIPESTATUS array)
    local ssh_exit_status=${PIPESTATUS[0]}
    if [ $ssh_exit_status -ne 0 ]; then
        log_error "Remote environment preparation failed with exit code $ssh_exit_status."
        exit 5 # Use a unique exit code
    fi
    
    log_success "Remote server environment is ready."
}

# --- Task 6: Deploy the Dockerized Application (with Idempotency) ---
deploy_application() {
    log_info "Deploying application to remote server..."
    local remote_project_dir="${REPO_NAME}"
    
    # 1. Transfer project files
    log_info "Transferring project files via scp..."
    $SCP_CMD "$REPO_DIR" "${SERVER_USER}@${SERVER_IP}:~/"
    log_success "Files transferred to $remote_project_dir."

    # 2. Build and Run
    log_info "Building and running containers on remote server (Method: $DEPLOY_METHOD)..."
    
    # *** FIX: Changed '{' to 'then' and removed the closing '}' before elif ***
    if [ "$DEPLOY_METHOD" == "compose" ]; then
        # Use docker-compose for idempotent deployment
        # Note: 'EOF' is NOT quoted, so $remote_project_dir expands locally.
        $SSH_CMD 'bash -s' << EOF 2>&1 | tee -a "$LOG_FILE"
            set -e
            echo "--- Remote: Navigating to $remote_project_dir ---"
            cd "$remote_project_dir"
            
            echo "--- Remote: Stopping and removing old containers (docker-compose down) ---"
            sudo docker-compose down --remove-orphans
            
            echo "--- Remote: Building and starting new containers (docker-compose up) ---"
            sudo docker-compose up --build -d
            
            echo "--- Remote: Checking container status ---"
            sudo docker-compose ps
EOF
        
    # *** FIX: Changed '{' to 'then' and removed the closing '}' before fi ***
    elif [ "$DEPLOY_METHOD" == "dockerfile" ]; then
        # Use docker build/run for idempotent deployment
        local container_name="my_app_${REPO_NAME}" # Define a consistent container name
        local image_name="${REPO_NAME,,}-img:latest" # Docker image names must be lowercase
        
        # Note: 'EOF' is NOT quoted.
        # Local variables: $remote_project_dir, $container_name, $image_name, $APP_PORT
        # are expanded by the local shell before being sent to the remote.
        $SSH_CMD 'bash -s' << EOF 2>&1 | tee -a "$LOG_FILE"
            set -e
            echo "--- Remote: Navigating to $remote_project_dir ---"
            cd "$remote_project_dir"
            
            echo "--- Remote: Stopping and removing old container $container_name (if exists) ---"
            sudo docker stop "$container_name" 2>/dev/null || echo "Container not running."
            sudo docker rm "$container_name" 2>/dev/null || echo "Container not found."

            echo "--- Remote: Building image $image_name ---"
            sudo docker build -t "$image_name" .

            echo "--- Remote: Running container $container_name on 127.0.0.1:$APP_PORT ---"
            # Bind to 127.0.0.1 so it's only accessible to Nginx, not the public
            sudo docker run -d -p 127.0.0.1:$APP_PORT:$APP_PORT --name "$container_name" --restart always "$image_name"
            
            echo "--- Remote: Checking container status ---"
            sudo docker ps -f name="$container_name"
EOF
    fi

    local ssh_exit_status=${PIPESTATUS[0]}
    if [ $ssh_exit_status -ne 0 ]; then
        log_error "Remote application deployment failed with exit code $ssh_exit_status."
        exit 6 # Use a unique exit code
    fi
    
    log_success "Application deployed."
}

# --- Task 7: Configure Nginx as a Reverse Proxy ---
configure_nginx() {
    log_info "Configuring Nginx as a reverse proxy..."
    
    local nginx_config_file="$REPO_NAME"
    local remote_config_path="/etc/nginx/sites-available/$nginx_config_file"
    local remote_symlink_path="/etc/nginx/sites-enabled/$nginx_config_file"

    # Create the Nginx config content
    # $SERVER_IP and $APP_PORT are expanded locally.
    # Nginx variables like \$host are escaped to be literal.
    NGINX_CONFIG=$(cat <<EOF
server {
    listen 80;
    listen [::]:80;

    server_name $SERVER_IP _; # Listen on the server's IP and as default

    location / {
        proxy_pass http://127.0.0.1:$APP_PORT;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_connect_timeout 60s;
        proxy_read_timeout 60s;
    }
}
EOF
)
    
    log_info "Writing Nginx configuration on remote server..."
    
    # This simple command is fine as is.
    echo "$NGINX_CONFIG" | $SSH_CMD "sudo tee $remote_config_path > /dev/null"

    # Use quoted EOF ('EOF') here to prevent local shell expansion of variables 
    # that are meant to be expanded by the remote shell (like $USER) if they were present.
    $SSH_CMD 'bash -s' << EOF 2>&1 | tee -a "$LOG_FILE"
        set -e
        echo "--- Remote: Removing default Nginx config (if it exists) ---"
        sudo rm -f /etc/nginx/sites-enabled/default
        
        echo "--- Remote: Creating Nginx symlink ---"
        # The variables $remote_config_path and $remote_symlink_path are expanded 
        # locally by the shell *before* the here-doc is executed on the remote server.
        sudo ln -sf "$remote_config_path" "$remote_symlink_path"
        
        echo "--- Remote: Testing Nginx configuration ---"
        sudo nginx -t
        
        echo "--- Remote: Reloading Nginx ---"
        sudo systemctl reload nginx
EOF
    # End of Here Document

    local ssh_exit_status=${PIPESTATUS[0]}
    if [ $ssh_exit_status -ne 0 ]; then
        log_error "Remote Nginx configuration failed with exit code $ssh_exit_status."
        exit 7 # Use a unique exit code
    fi
    
    log_success "Nginx configured and reloaded."
}

# --- Task 8: Validate Deployment ---
validate_deployment() {
    local remote_project_dir="${REPO_NAME}"
    log_info "Validating deployment..."
    
    # 1. Check services are active
    log_info "Checking Docker and Nginx services on remote..."
    $SSH_CMD "sudo systemctl is-active --quiet docker"
    log_success "Remote Docker service is active."
    $SSH_CMD "sudo systemctl is-active --quiet nginx"
    log_success "Remote Nginx service is active."
    
    # 2. Check container status
    log_info "Checking container health..."
    if [ "$DEPLOY_METHOD" == "compose" ]; then
       $SSH_CMD "cd $remote_project_dir && sudo docker-compose ps" 2>&1 | tee -a "$LOG_FILE"
        # A more robust check would parse the 'State' column
    else
        local container_name="my_app_${REPO_NAME}"
        local status=$($SSH_CMD "sudo docker ps -f name=$container_name --format '{{.Status}}'")
        if [[ "$status" == Up* ]]; then
            log_success "Container $container_name is running (Status: $status)."
        else
            log_error "Container $container_name is not running (Status: $status)."
            $SSH_CMD "sudo docker logs $container_name" 2>&1 | tee -a "$LOG_FILE"
            exit 8
        fi
    fi
    
    # 3. Test endpoint from remote (localhost)
    log_info "Testing Nginx proxy from remote (curl http://localhost)..."
    local remote_http_code=$($SSH_CMD "curl -s -o /dev/null -w '%{http_code}' http://localhost")
    if [[ "$remote_http_code" == "200" || "$remote_http_code" == "301" || "$remote_http_code" == "302" ]]; then
        log_success "Remote curl to localhost returned HTTP $remote_http_code."
    else
        log_warn "Remote curl to localhost returned HTTP $remote_http_code. Proxy may be misconfigured."
    fi
    
    # 4. Test endpoint from local machine (public IP)
    log_info "Testing public endpoint from local script (curl http://$SERVER_IP)..."
    log_warn "Waiting 5 seconds for application to initialize..."
    sleep 5
    
    local public_http_code=$(curl -s -o /dev/null -w '%{http_code}' "http://$SERVER_IP" --connect-timeout 10)
    
    if [[ "$public_http_code" == "200" || "$public_http_code" == "301" || "$public_http_code" == "302" ]]; then
        log_success "--- 🚀 DEPLOYMENT SUCCESSFUL! 🚀 ---"
        log_success "Application is live at: http://$SERVER_IP"
    else
        log_error "--- 💥 DEPLOYMENT FAILED! 💥 ---"
        log_error "Local curl to http://$SERVER_IP returned HTTP $public_http_code."
        log_warn "Please check server firewall (e.g., ufw, security groups) to ensure port 80 is open."
        log_warn "Also, check application logs on the remote server."
        exit 9
    fi
}

# --- Task 10 (Optional): Cleanup Function ---
# This function is called if the script is run with --cleanup
main_cleanup() {
    log_warn "--- 🧹 CLEANUP MODE 🧹 ---"
    log_warn "This will attempt to remove the application, Nginx config, and Docker containers."
    read -p "Are you sure you want to continue? (y/N): " confirm
    if [[ "$confirm" != "y" && "$confirm" != "Y" ]]; then
        log_info "Cleanup aborted."
        exit 0
    fi

    log_info "Please provide details for the server to clean..."
    read -p "Enter Remote Server IP Address: " SERVER_IP
    read -p "Enter Remote Server SSH Username: " SERVER_USER
    read -p "Enter path to SSH Private Key (e.g., ~/.ssh/id_rsa): " SSH_KEY
    read -p "Enter the Git Repo URL (to derive project/container names): " GIT_URL

    if [[ -z "$SERVER_IP" || -z "$SERVER_USER" || ! -f "$SSH_KEY" || -z "$GIT_URL" ]]; then
        log_error "Missing required information for cleanup."
        exit 1
    fi

    local REPO_NAME=$(basename "$GIT_URL" .git)
    local remote_project_dir="~/${REPO_NAME}"
    local nginx_config_file="$REPO_NAME"
    local container_name="my_app_${REPO_NAME}"
    
    SSH_KEY=$(realpath "$SSH_KEY")
    SSH_CMD="ssh -i $SSH_KEY -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null ${SERVER_USER}@${SERVER_IP}"
    
    log_info "Connecting to $SERVER_IP to remove resources..."
    
    # Use unquoted EOF to expand local variables
    $SSH_CMD 'bash -s' << EOF 2>&1 | tee -a "$LOG_FILE"
        # We remove 'set -e' here to try all cleanup steps
        echo "--- Remote: Stopping and removing Docker containers..."
        
        # Try compose first
        if [ -f "$remote_project_dir/docker-compose.yml" ]; then
            (cd "$remote_project_dir" && sudo docker-compose down --remove-orphans) || echo "Compose down failed or dir not found."
        else
            # Try manual container name
            (sudo docker stop "$container_name" && sudo docker rm "$container_name") || echo "Container $container_name not found or failed to remove."
        fi
        
        echo "--- Remote: Removing Nginx configuration..."
        sudo rm -f "/etc/nginx/sites-available/$nginx_config_file"
        sudo rm -f "/etc/nginx/sites-enabled/$nginx_config_file"
        
        echo "--- Remote: Restoring default Nginx config..."
        if [ ! -L /etc/nginx/sites-enabled/default ] && [ -f /etc/nginx/sites-available/default ]; then
             sudo ln -s /etc/nginx/sites-available/default /etc/nginx/sites-enabled/default || echo "No default config to restore."
        fi
        (sudo nginx -t && sudo systemctl reload nginx) || echo "Nginx reload failed."
        
        echo "--- Remote: Removing project directory..."
        sudo rm -rf "$remote_project_dir"
        
        echo "--- Remote: Cleanup complete ---"
EOF
    
    log_success "Cleanup finished."
    exit 0
}

# --- Main Deployment Function ---
main_deploy() {
    log_info "Starting new deployment..."
    
    # Check local dependencies
    if ! command_exists git || ! command_exists curl || ! command_exists ssh || ! command_exists scp; then
        log_error "Missing local dependencies. Please install 'git', 'curl', 'ssh', and 'scp'."
        exit 1
    fi
    
    get_user_input
    clone_or_pull_repo
    verify_project
    prepare_remote_server
    deploy_application
    configure_nginx
    validate_deployment
    
    log_success "--- 🥳 ENTIRE DEPLOYMENT COMPLETE ---"
}

# --- Script Entry Point ---
# Check for --cleanup flag
if [ "${1:-}" == "--cleanup" ]; then
    main_cleanup
else
    main_deploy
fi

exit 0