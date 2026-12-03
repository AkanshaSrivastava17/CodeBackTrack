# Podman Multi-Container Deployment Guide

This setup deploys History-RAG as a **modular monolith** split into lightweight, single-responsibility containers across two Podman pods sharing `historyrag-net`:

| Pod | Container | Port | Purpose |
|---|---|---|---|
| `historyrag-app` | `historyrag-frontend` | `8080` -> `80` | Multi-stage `nginx:alpine` serving React `dist/` and proxying `/api/*` to `127.0.0.1:8000/` |
| `historyrag-app` | `historyrag-api` | `8000` -> `8000` | Multi-stage `python:3.11-slim` running FastAPI (`uvicorn --workers 1`) |
| `historyrag-app` | `historyrag-streamlit` | `8501` -> `8501` | Optional Streamlit workbench sharing `./data` and `./configs` |
| `historyrag-obs` | `historyrag-prometheus` | `9090` -> `9090` | Scrapes `historyrag-app:8000/metrics` |
| `historyrag-obs` | `historyrag-grafana` | `3000` -> `3000` | Dashboards (`admin` / `admin`) |

## Prerequisites (Windows)

```powershell
# 1. Install WSL2 (Administrator PowerShell, then reboot)
wsl --install

# 2. Install Podman
winget install RedHat.Podman

# 3. Initialize & start Podman Linux VM
podman machine init --cpus 4 --memory 4096 --disk-size 30
podman machine start
```

## Deploy Full Stack

```powershell
cd c:\Users\radhi\Desktop\AIDevops
.\scripts\deploy_podman.ps1
```

Optional flags:
- `.\scripts\deploy_podman.ps1 -SkipObservability` — deploy only `historyrag-app`
- `.\scripts\deploy_podman.ps1 -SkipStreamlit` — omit the legacy Streamlit UI container
- `.\scripts\deploy_podman.ps1 -SkipBuild` — recreate pods using existing local images

## Stop or Remove Pods

```powershell
.\scripts\stop_podman.ps1           # Stop pods (preserves containers)
.\scripts\stop_podman.ps1 -Remove   # Force remove pods and containers (host data/ & configs/ remain intact)
```
