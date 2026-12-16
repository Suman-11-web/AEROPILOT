# AEROPILOT AWS EC2 Cloud Brain Deployment Guide

## Architecture
- **Mac (`AEROPILOT.app`)**: ScreenCaptureKit capture, Accessibility inspection, local `CGEvent`/`AXUIElement` execution, on-device Apple Speech voice capture, and local Double-`Esc` emergency stop. Never stores `GEMINI_API_KEY`.
- **AWS EC2**: FastAPI + Uvicorn bound strictly to `127.0.0.1:8000`, `google-genai` Gemini Brain, TaskManager, SQLite history, and MCP server—exposed only through **Nginx TLS 1.3 (HTTPS + WSS)** on port `443`.

## 1. AWS Security Group Rules
| Port | Protocol | Source | Purpose |
|---|---|---|---|
| `22` | TCP | Your IP only | SSH administration |
| `80` | TCP | `0.0.0.0/0` | Let's Encrypt ACME + HTTP→HTTPS redirect |
| `443` | TCP | `0.0.0.0/0` | Authenticated HTTPS + WSS API |
| `8000` | — | **BLOCKED** | Localhost-only Uvicorn (`127.0.0.1:8000`) |

## 2. Deploy on Ubuntu 24.04 EC2
```bash
sudo git clone <your-repo-url> /opt/aeropilot
sudo chmod +x /opt/aeropilot/deploy/aws/setup_ec2.sh
sudo /opt/aeropilot/deploy/aws/setup_ec2.sh
```

## 3. Configure Secrets & TLS
1. Edit `/etc/aeropilot/aeropilot.env` (`chmod 640`, owned by `root:aeropilot`) and set `GEMINI_API_KEY`.
2. Replace `SERVER_DOMAIN` in `/etc/nginx/sites-available/aeropilot`, then run:
   ```bash
   sudo nginx -t && sudo systemctl reload nginx
   sudo certbot --nginx -d <your-domain>
   sudo systemctl restart aeropilot
   ```

## 4. Connect Mac App
Open **AEROPILOT → Settings & Permissions (`Cmd+,`)**:
- **Brain Backend**: `ec2`
- **EC2 Hostname**: `<your-domain>`
- **Device Token**: paste `AEROPILOT_AUTH_TOKEN` from `/etc/aeropilot/aeropilot.env` (saved in macOS Login Keychain).
- Click **Save & Sync Brain**. Menu bar status updates to `● WSS Connected (EC2)`.

## 5. Health Checks, Logs & Recovery
```bash
sudo systemctl status aeropilot
sudo journalctl -u aeropilot -f
sudo systemctl restart aeropilot
```
