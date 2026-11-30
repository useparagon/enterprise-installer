#!/bin/bash
set +e

function writeLog() {
    echo -e "\n\n$(date -Iseconds) ##### $1\n"
}

# Prefer the host Ubuntu suite for Docker when published; otherwise fall back to noble.
function resolve_docker_dist() {
    local dist
    dist=$(lsb_release -cs)
    if curl -fsSL "https://download.docker.com/linux/ubuntu/dists/$${dist}/InRelease" >/dev/null 2>&1; then
        echo "$dist"
        return 0
    fi
    echo "noble"
}

writeLog "paragon setup starting as $(whoami) from $0"
sudo mkdir -p /etc/apt/keyrings

# enable timestamps in shell history
export HISTTIMEFORMAT="%F %T "
if ! grep -qF 'HISTTIMEFORMAT=' /home/ubuntu/.bashrc 2>/dev/null; then
    echo 'export HISTTIMEFORMAT="%F %T "' >> /home/ubuntu/.bashrc
fi

# unattended support
export DEBIAN_FRONTEND=noninteractive
sudo systemctl stop unattended-upgrades || true

# install misc tools
writeLog "installing misc tools"
sudo apt-get update -y
sudo apt-get install -y \
    apt-transport-https \
    ca-certificates \
    curl \
    gnupg \
    jq \
    lsb-release \
    make \
    redis-tools \
    unzip

# install cloudflare zero trust and register tunnel
# see https://blog.cloudflare.com/automating-cloudflare-tunnel-with-terraform/
if [[ -n "${tunnel_id}" ]]; then
    writeLog "installing cloudflare tunnel"
    curl -fsSL --output cloudflared.deb https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64.deb
    sudo dpkg -i cloudflared.deb

    sudo mkdir -p /etc/cloudflared
    sudo tee /etc/cloudflared/cert.json > /dev/null << EOF
{
    "AccountTag"   : "${account_id}",
    "TunnelID"     : "${tunnel_id}",
    "TunnelName"   : "${tunnel_name}",
    "TunnelSecret" : "${tunnel_secret}"
}
EOF
    sudo chmod 600 /etc/cloudflared/cert.json

    sudo tee /etc/cloudflared/config.yml > /dev/null << EOF
tunnel: ${tunnel_id}
credentials-file: /etc/cloudflared/cert.json
logfile: /var/log/cloudflared.log
loglevel: info

ingress:
  - hostname: ${tunnel_name}
    service: ssh://localhost:22
  - service: http_status:404
EOF

    sudo cloudflared service install
    sudo systemctl start cloudflared

    # Ensure SSH is running and configured for tunnel access (keys only)
    writeLog "configuring SSH for tunnel access"
    if systemctl list-unit-files --type=service 2>/dev/null | grep -q '^ssh\.service'; then
        sudo systemctl enable --now ssh
    else
        sudo systemctl enable --now ssh.socket
    fi

    # Ensure SSH directory and authorized_keys file exist with proper permissions
    sudo mkdir -p /home/ubuntu/.ssh
    sudo chmod 700 /home/ubuntu/.ssh
    sudo chown ubuntu:ubuntu /home/ubuntu/.ssh

    # Wait for GCP metadata service to populate SSH keys
    writeLog "waiting for SSH keys from metadata service"
    sleep 10

    # Ensure authorized_keys file exists and has proper permissions
    sudo touch /home/ubuntu/.ssh/authorized_keys
    sudo chmod 600 /home/ubuntu/.ssh/authorized_keys
    sudo chown ubuntu:ubuntu /home/ubuntu/.ssh/authorized_keys

    # Keep pubkey auth enabled; do not enable password authentication
    if grep -qE '^[#[:space:]]*PubkeyAuthentication' /etc/ssh/sshd_config; then
        sudo sed -i 's/^[#[:space:]]*PubkeyAuthentication.*/PubkeyAuthentication yes/' /etc/ssh/sshd_config
    else
        echo 'PubkeyAuthentication yes' | sudo tee -a /etc/ssh/sshd_config > /dev/null
    fi
    if systemctl list-unit-files --type=service 2>/dev/null | grep -q '^ssh\.service'; then
        sudo systemctl restart ssh
    else
        sudo systemctl restart ssh.socket
    fi

    # Verify services are running and SSH keys are present
    sudo systemctl status ssh --no-pager || sudo systemctl status ssh.socket --no-pager || true
    sudo systemctl status cloudflared --no-pager
    writeLog "SSH authorized_keys content:"
    sudo cat /home/ubuntu/.ssh/authorized_keys
else
    writeLog "skipped cloudflare tunnel"
fi

# install gcp cli
writeLog "installing gcp cli"
curl -fsSL https://packages.cloud.google.com/apt/doc/apt-key.gpg | sudo gpg --dearmor -o /etc/apt/keyrings/cloud.google.gpg
echo "deb [signed-by=/etc/apt/keyrings/cloud.google.gpg] https://packages.cloud.google.com/apt cloud-sdk main" | sudo tee /etc/apt/sources.list.d/google-cloud-sdk.list
sudo apt-get update -y
sudo apt-get install -y google-cloud-cli
gcloud version

# authenticating gcp cli
writeLog "authenticating gcp cli"
gcloud auth activate-service-account -q --key-file=/home/${admin_user}/auth_token.json
gcloud config set project ${project} -q
sudo apt-get install -y google-cloud-cli-gke-gcloud-auth-plugin

# install kubectl
KUBECTL_MINOR=${cluster_version}
writeLog "installing kubectl $KUBECTL_MINOR"
curl -fsSL https://pkgs.k8s.io/core:/stable:/v$KUBECTL_MINOR/deb/Release.key | sudo gpg --dearmor -o /etc/apt/keyrings/kubernetes.gpg
echo "deb [signed-by=/etc/apt/keyrings/kubernetes.gpg] https://pkgs.k8s.io/core:/stable:/v$KUBECTL_MINOR/deb/ /" | sudo tee /etc/apt/sources.list.d/kubernetes.list
sudo apt-get update -y
sudo apt-get install -y kubectl
kubectl version --client

# install helm
writeLog "installing helm"
curl -fsSL https://packages.buildkite.com/helm-linux/helm-debian/gpgkey | sudo gpg --dearmor -o /etc/apt/keyrings/helm.gpg
echo "deb [signed-by=/etc/apt/keyrings/helm.gpg] https://packages.buildkite.com/helm-linux/helm-debian/any/ any main" | sudo tee /etc/apt/sources.list.d/helm-stable-debian.list
sudo apt-get update -y
sudo apt-get install -y helm
helm version

# install nodejs
NODE_MAJOR=24
writeLog "installing node $NODE_MAJOR"
sudo mkdir -p /etc/apt/keyrings
curl -fsSL https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key | sudo gpg --dearmor -o /etc/apt/keyrings/nodesource.gpg
echo "deb [signed-by=/etc/apt/keyrings/nodesource.gpg] https://deb.nodesource.com/node_$NODE_MAJOR.x nodistro main" | sudo tee /etc/apt/sources.list.d/nodesource.list
sudo apt-get update -y
sudo apt-get install -y nodejs
node --version

# install docker and terraform agent when tfc_agent_token is set
if [[ -n "${tfc_agent_token}" ]]; then
    # install docker
    writeLog "installing docker"
    DOCKER_DIST=$(resolve_docker_dist)
    writeLog "using docker apt suite: $DOCKER_DIST"
    curl -fsSL https://download.docker.com/linux/ubuntu/gpg | sudo gpg --dearmor -o /etc/apt/keyrings/docker.gpg
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu $${DOCKER_DIST} stable" | sudo tee /etc/apt/sources.list.d/docker.list
    sudo apt-get update -y
    sudo apt-get install -y \
        containerd.io \
        docker-ce \
        docker-ce-cli \
        docker-compose-plugin
    sudo usermod -a -G docker ubuntu
    sudo systemctl enable docker
    sudo systemctl start docker
    # wait for docker daemon to be ready
    sleep 2

    # install terraform agent
    writeLog "installing terraform agent"
    sudo docker run -d \
        --platform=linux/amd64 \
        --restart=unless-stopped \
        --name tfc-agent \
        -e TFC_AGENT_TOKEN="${tfc_agent_token}" \
        -e TFC_AGENT_NAME="${tunnel_name}" \
        hashicorp/tfc-agent:latest

    # allow restarting with a new token
    cat > /home/ubuntu/start-tfc-agent.sh << EOF
#!/bin/sh

set -e
if sudo docker inspect tfc-agent >/dev/null 2>&1; then
  sudo docker rm -f tfc-agent >/dev/null
fi
sudo docker run -d --platform=linux/amd64 --restart=unless-stopped --name tfc-agent -e TFC_AGENT_TOKEN="\$1" -e TFC_AGENT_NAME="${tunnel_name}" hashicorp/tfc-agent:latest
EOF
    chmod +x /home/ubuntu/start-tfc-agent.sh

else
    writeLog "skipped docker and terraform agent installation"
fi

# create and configure aliases file
writeLog "configuring aliases for ubuntu"
cat > /home/ubuntu/.bash_aliases << 'EOF'
# Kubernetes aliases
alias k=kubectl
alias kd="kubectl describe"
alias kev="kubectl get events --sort-by='.lastTimestamp'"
alias kex="kubectl exec -it"
alias kg="kubectl get"
alias kl="kubectl logs"
alias krr="kubectl get deployments --no-headers -o custom-columns=\":metadata.name\" | xargs -I {} kubectl rollout restart deployment/{}"
alias kw="watch kubectl get pods"
alias kwf="watch -- 'kubectl get pods | grep -v fluent | grep -v node-exporter'"
alias kwn='watch -- "kubectl get pods | grep -v '\'' Running * 0'\''"'

kls() {
  local name=$1
  if [ -z "$name" ]; then
    echo "Usage: kls <service-name>"
    return 1
  fi
  shift
  kubectl logs -n paragon -l app.kubernetes.io/name="$name" --all-containers=true --prefix=true "$@"
}

ksec() {
  local name=$${1:-paragon-secrets}
  kubectl get secret $name -o jsonpath='{.data}' | jq -r 'to_entries[] | "\(.key): \(.value | @base64d)"' | sort
}

# Common aliases
alias ll="ls -Ahl"
alias hi="history | grep"
EOF

# ensure proper permissions
chown ubuntu:ubuntu /home/ubuntu/.bash_aliases
chmod 644 /home/ubuntu/.bash_aliases

# configure gke and kubectl
writeLog "configuring k8s tools as ubuntu"
sudo -u ubuntu gcloud container clusters get-credentials --region ${region} ${cluster_name}
sudo -u ubuntu kubectl config set-context --current --namespace=paragon

writeLog "paragon setup complete"
