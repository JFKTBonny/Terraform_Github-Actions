#!/bin/bash
# Rendered by Terraform templatefile(): $${...} is a literal bash expansion,
# while ${app_image} is filled in by Terraform.
set -euxo pipefail

export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get install -y docker.io docker-compose-v2
systemctl enable --now docker

# 1 GiB swap so Postgres and the JVM fit on a t3.micro
if [ ! -f /swapfile ]; then
  fallocate -l 1G /swapfile
  chmod 600 /swapfile
  mkswap /swapfile
  swapon /swapfile
  echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi

mkdir -p /opt/app
cd /opt/app

# Database password generated on the instance, so it never appears in
# Terraform state or in the user data.
if [ ! -f .env ]; then
  echo "DB_PASSWORD=$(openssl rand -hex 24)" > .env
  chmod 600 .env
fi

cat > compose.yaml <<'COMPOSE'
services:
  postgres:
    image: postgres:16-alpine
    restart: always
    environment:
      POSTGRES_USER: app
      POSTGRES_PASSWORD: $${DB_PASSWORD}
      POSTGRES_DB: app
    volumes:
      - pgdata:/var/lib/postgresql/data
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U app -d app"]
      interval: 5s
      retries: 10

  app:
    image: ${app_image}
    restart: always
    depends_on:
      postgres:
        condition: service_healthy
    environment:
      DB_HOST: postgres
      DB_PORT: "5432"
      DB_NAME: app
      DB_USERNAME: app
      DB_PASSWORD: $${DB_PASSWORD}
      JAVA_TOOL_OPTIONS: "-Xmx384m"
    ports:
      - "80:8080"

volumes:
  pgdata:
COMPOSE

docker compose pull
docker compose up -d

# Pick up new images that the app workflow pushes to DockerHub
cat > /etc/cron.d/app-update <<'CRON'
*/5 * * * * root cd /opt/app && docker compose pull -q app && docker compose up -d app >> /var/log/app-update.log 2>&1
CRON
