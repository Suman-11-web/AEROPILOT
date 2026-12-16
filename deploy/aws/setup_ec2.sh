#!/usr/bin/env bash
set -euo pipefail

# Automated Ubuntu 24.04 AWS EC2 deployment bootstrap for AEROPILOT Cloud Brain.
# Run as root or with sudo on EC2.

APP_DIR="/opt/aeropilot"
DATA_DIR="/var/lib/aeropilot"
ENV_DIR="/etc/aeropilot"

echo "==> [1/6] Installing system packages (Python 3.12, Nginx, Certbot, SQLite)..."
apt-get update -y
apt-get install -y python3.12 python3.12-venv nginx certbot python3-certbot-nginx sqlite3 git

echo "==> [2/6] Creating dedicated non-root service user 'aeropilot'..."
id -u aeropilot >/dev/null 2>&1 || useradd --system --home "${APP_DIR}" --shell /usr/sbin/nologin aeropilot
mkdir -p "${APP_DIR}" "${DATA_DIR}" "${ENV_DIR}"
chown -R aeropilot:aeropilot "${APP_DIR}" "${DATA_DIR}"

echo "==> [3/6] Creating Python virtual environment & installing dependencies..."
python3.12 -m venv "${APP_DIR}/.venv"
"${APP_DIR}/.venv/bin/pip" install --upgrade pip
"${APP_DIR}/.venv/bin/pip" install -e "${APP_DIR}[all]"

echo "==> [4/6] Configuring secure environment file (/etc/aeropilot/aeropilot.env)..."
if [[ ! -f "${ENV_DIR}/aeropilot.env" ]]; then
  TOKEN="$(openssl rand -hex 32)"
  cat > "${ENV_DIR}/aeropilot.env" <<EOF
AEROPILOT_PROVIDER=gemini
AEROPILOT_GEMINI_MODEL=gemini-2.5-flash
GEMINI_API_KEY=REPLACE_WITH_REAL_GEMINI_KEY
AEROPILOT_AUTH_TOKEN=${TOKEN}
AEROPILOT_DB_PATH=/var/lib/aeropilot/aeropilot.db
AEROPILOT_LOG_LEVEL=INFO
EOF
  chown root:aeropilot "${ENV_DIR}/aeropilot.env"
  chmod 640 "${ENV_DIR}/aeropilot.env"
  echo "Generated per-device AEROPILOT_AUTH_TOKEN in ${ENV_DIR}/aeropilot.env"
fi

echo "==> [5/6] Installing systemd unit & Nginx reverse proxy..."
cp "${APP_DIR}/deploy/aws/aeropilot.service" /etc/systemd/system/aeropilot.service
cp "${APP_DIR}/deploy/aws/nginx-aeropilot.conf" /etc/nginx/sites-available/aeropilot
ln -sf /etc/nginx/sites-available/aeropilot /etc/nginx/sites-enabled/aeropilot
rm -f /etc/nginx/sites-enabled/default

systemctl daemon-reload
systemctl enable aeropilot
systemctl restart aeropilot

echo "==> [6/6] Setup complete!"
echo "Next steps:"
echo "  1. Set GEMINI_API_KEY in /etc/aeropilot/aeropilot.env and restart: sudo systemctl restart aeropilot"
echo "  2. Replace SERVER_DOMAIN in /etc/nginx/sites-available/aeropilot, then run: sudo certbot --nginx -d <your-domain>"
echo "  3. Copy AEROPILOT_AUTH_TOKEN into AEROPILOT.app -> Settings -> Device Token (stored in macOS Keychain)."
