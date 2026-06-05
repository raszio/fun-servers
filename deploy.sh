#!/bin/bash

# Exit on error
set -e

echo "--------------------------------------------------------"
echo "   Counter-Strike 1.6 Server Deployment Script"
echo "--------------------------------------------------------"

# Detect OS
if [ -f /etc/os-release ]; then
    . /etc/os-release
    OS=$ID
else
    echo "Error: Cannot detect OS. /etc/os-release not found."
    exit 1
fi

echo "Detected OS: $OS"

# Update and Install Dependencies
if [ "$OS" == "ubuntu" ] || [ "$OS" == "debian" ]; then
    echo "Updating system packages (apt)..."
    sudo apt-get update -y
    sudo apt-get upgrade -y
    echo "Installing Git, Docker, and dependencies..."
    sudo apt-get install -y git docker.io curl tar
elif [ "$OS" == "amzn" ]; then
    echo "Updating system packages (yum/dnf)..."
    sudo yum update -y
    echo "Installing Git, Docker, and dependencies..."
    sudo yum install -y git docker curl tar
else
    echo "Warning: OS '$OS' is not explicitly tested. Attempting generic install..."
    if command -v apt-get >/dev/null; then
        sudo apt-get update -y && sudo apt-get install -y git docker.io curl tar
    elif command -v yum >/dev/null; then
        sudo yum install -y git docker curl tar
    else
        echo "Error: Package manager not found."
        exit 1
    fi
fi

# Install Docker Compose (V2)
echo "Installing Docker Compose..."
DOCKER_CONFIG=${DOCKER_CONFIG:-$HOME/.docker}
mkdir -p $DOCKER_CONFIG/cli-plugins
curl -SL https://github.com/docker/compose/releases/latest/download/docker-compose-linux-x86_64 -o $DOCKER_CONFIG/cli-plugins/docker-compose
chmod +x $DOCKER_CONFIG/cli-plugins/docker-compose

# Verify Docker Compose
docker compose version || echo "Docker compose plugin installed to $DOCKER_CONFIG/cli-plugins"

# Configure Docker to run on startup and without sudo
echo "Configuring Docker service..."
sudo systemctl enable docker
sudo systemctl start docker

echo "Adding $USER to docker group..."
sudo usermod -aG docker $USER

# Clone the repository
REPO_URL="https://github.com/raszio/cs16-server.git"
REPO_DIR="cs16-server"

if [ ! -d "$REPO_DIR" ]; then
    echo "Cloning repository $REPO_URL..."
    git clone $REPO_URL $REPO_DIR
else
    echo "Repository directory $REPO_DIR already exists. Skipping clone."
fi

cd $REPO_DIR

# Download and extract custom maps
MAPS_URL="https://pubbr.raszio.com/davi.dev.br/game/cs16/maps/maps.tar.gz"
echo "Downloading custom maps from $MAPS_URL..."
curl -L $MAPS_URL -o maps.tar.gz

echo "Extracting maps..."
mkdir -p custom_maps
tar -xzf maps.tar.gz -C custom_maps
rm maps.tar.gz

# Setup .env file
if [ ! -f ".env" ]; then
    echo "Creating .env file from .env.example..."
    cp .env.example .env
fi

echo ""
echo "--------------------------------------------------------"
echo "   Deployment Setup Complete!"
echo "--------------------------------------------------------"
echo ""
echo "IMPORTANT: To apply docker group changes without logging out, run:"
echo "  newgrp docker"
echo ""
echo "TO START THE SERVER:"
echo "  cd $REPO_DIR"
echo "  docker compose up -d"
echo ""
echo "TO COPY MAPS TO THE CONTAINER:"
echo "Once the container is running, use the following command to copy all maps:"
echo "  docker cp ./custom_maps/. cs16_dedicated:/home/steam/cstrike/cstrike/maps/"
echo ""
echo "NOTE: If you want maps to persist or load automatically, you can add this line"
echo "to the 'volumes' section in your docker-compose.yml:"
echo "      - ./custom_maps:/home/steam/cstrike/cstrike/maps"
echo ""
echo "Enjoy your CS 1.6 Server!"
echo "--------------------------------------------------------"
