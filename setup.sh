#!/bin/bash
# Exit on error
set -e

# 1. Update OS packages
sudo dnf update -y

# 2. Install Docker
sudo dnf install docker -y

# 3. Start Docker & enable on system boot
sudo systemctl enable --now docker

# 4. Install Docker Compose CLI plugin
sudo mkdir -p /usr/libexec/docker/cli-plugins
sudo curl -SL "https://github.com/docker/compose/releases/latest/download/docker-compose-linux-$(uname -m)" -o /usr/libexec/docker/cli-plugins/docker-compose
sudo chmod +x /usr/libexec/docker/cli-plugins/docker-compose

# 5. Create symlink for legacy "docker-compose" command
sudo ln -sf /usr/libexec/docker/cli-plugins/docker-compose /usr/local/bin/docker-compose

# 6. Add current user to docker group (no sudo required)
sudo usermod -aG docker $USER

# 7. Install Docker Buildx plugin
sudo curl -SL "https://github.com/docker/buildx/releases/download/v0.19.1/buildx-v0.19.1.linux-$(uname -m | sed 's/x86_64/amd64/;s/aarch64/arm64/')" -o /usr/libexec/docker/cli-plugins/docker-buildx
sudo chmod +x /usr/libexec/docker/cli-plugins/docker-buildx

# 8. Apply Linux Kernel Tweaks for Networking
sudo tee -a /etc/sysctl.conf <<EOF
net.core.default_qdisc=fq
net.ipv4.tcp_congestion_control=bbr
net.core.rmem_max=16777216
net.core.wmem_max=16777216
net.core.rmem_default=262144
net.core.wmem_default=262144
EOF
sudo sysctl -p

# 9. Create Dockerfile (for 32-bit HLDS compatibility)
cat << 'EOF' > Dockerfile
FROM debian:bookworm-slim
RUN dpkg --add-architecture i386 && \
    apt-get update && \
    apt-get install -y libc6:i386 libstdc++6:i386 lib32gcc-s1 && \
    apt-get clean
WORKDIR /cs16
ENTRYPOINT ["taskset", "-c", "0", "./hlds_run"]
EOF

# 10. Build the Docker Image
sudo docker build -t cs16-runner .

# 11. Run the CS 1.6 Server Container
sudo docker run -d \
  --name cs16-server \
  --restart always \
  --net=host \
  -v "$(pwd):/cs16" \
  cs16-runner \
  -game cstrike +ip 0.0.0.0 +maxplayers 16 +map de_dust2 -pingboost 3 -port 27015

echo "Setup complete. Run 'sudo docker logs cs16-server' to check status."