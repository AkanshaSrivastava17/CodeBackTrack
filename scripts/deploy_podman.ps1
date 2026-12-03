<#
.SYNOPSIS
    Builds and deploys the History-RAG full stack onto Podman using a 2-Pod architecture:
      - Pod 1 (historyrag-app): backend (FastAPI :8000), frontend (Nginx :8080), streamlit (:8501)
      - Pod 2 (historyrag-obs): prometheus (:9090), grafana (:3000)
#>
param(
    [switch]$SkipBuild,
    [switch]$SkipStreamlit,
    [switch]$SkipObservability
)

$ErrorActionPreference = "Stop"

$RepoRoot = Split-Path -Parent $PSScriptRoot
Push-Location $RepoRoot

function Assert-LastExit {
    param([string]$StepName)
    if ($LASTEXITCODE -ne 0) {
        throw "Step failed ($StepName) with exit code $LASTEXITCODE"
    }
}

try {
    # 1. Pre-flight: Verify Podman CLI and running Podman machine
    if (-not (Get-Command podman -ErrorAction SilentlyContinue)) {
        Write-Error "Podman CLI is not installed. Run 'wsl --install' (admin + reboot), then 'winget install RedHat.Podman', and 'podman machine init && podman machine start'."
    }

    $machineInfo = podman machine list --format "{{.Name}} {{.Running}}" 2>$null
    if ($LASTEXITCODE -ne 0 -or -not ($machineInfo -match "true")) {
        Write-Host "Starting Podman machine..." -ForegroundColor Yellow
        podman machine start
        Assert-LastExit "podman machine start"
    }

    # 2. Create shared Podman network & Grafana volume if missing
    podman network exists historyrag-net 2>$null
    if ($LASTEXITCODE -ne 0) {
        Write-Host "Creating Podman network 'historyrag-net'..." -ForegroundColor Cyan
        podman network create historyrag-net | Out-Null
        Assert-LastExit "podman network create"
    }

    podman volume exists grafana-storage 2>$null
    if ($LASTEXITCODE -ne 0) {
        Write-Host "Creating Podman volume 'grafana-storage'..." -ForegroundColor Cyan
        podman volume create grafana-storage | Out-Null
        Assert-LastExit "podman volume create"
    }

    # 3. Build multi-stage container images
    if (-not $SkipBuild) {
        Write-Host "Building backend image (historyrag-backend:latest)..." -ForegroundColor Cyan
        podman build -t historyrag-backend:latest -f Containerfile.backend .
        Assert-LastExit "podman build backend"

        Write-Host "Building frontend image (historyrag-frontend:latest)..." -ForegroundColor Cyan
        podman build -t historyrag-frontend:latest -f frontend/Containerfile ./frontend
        Assert-LastExit "podman build frontend"
    }

    # 4. Recreate Application Pod (historyrag-app)
    podman pod exists historyrag-app 2>$null
    if ($LASTEXITCODE -eq 0) {
        Write-Host "Removing existing 'historyrag-app' pod..." -ForegroundColor Yellow
        podman pod rm -f historyrag-app | Out-Null
    }

    $appPorts = @("-p", "8080:80", "-p", "8000:8000")
    if (-not $SkipStreamlit) {
        $appPorts += @("-p", "8501:8501")
    }

    Write-Host "Creating 'historyrag-app' pod..." -ForegroundColor Cyan
    & podman pod create --name historyrag-app --network historyrag-net @appPorts | Out-Null
    Assert-LastExit "podman pod create historyrag-app"

    $DataDir = Join-Path $RepoRoot "data"
    $ConfigsDir = Join-Path $RepoRoot "configs"
    $DashboardsDir = Join-Path $RepoRoot "dashboards"

    Write-Host "Starting backend API container (historyrag-api)..." -ForegroundColor Cyan
    podman run -d `
        --pod historyrag-app `
        --name historyrag-api `
        --restart unless-stopped `
        -e APP_ENV=production `
        -e OLLAMA_HOST=http://host.containers.internal:11434 `
        -v "${DataDir}:/app/data" `
        -v "${ConfigsDir}:/app/configs" `
        historyrag-backend:latest | Out-Null
    Assert-LastExit "podman run historyrag-api"

    Write-Host "Starting frontend Nginx container (historyrag-frontend)..." -ForegroundColor Cyan
    podman run -d `
        --pod historyrag-app `
        --name historyrag-frontend `
        --restart unless-stopped `
        historyrag-frontend:latest | Out-Null
    Assert-LastExit "podman run historyrag-frontend"

    if (-not $SkipStreamlit) {
        Write-Host "Starting Streamlit UI container (historyrag-streamlit)..." -ForegroundColor Cyan
        podman run -d `
            --pod historyrag-app `
            --name historyrag-streamlit `
            --restart unless-stopped `
            -v "${DataDir}:/app/data" `
            -v "${ConfigsDir}:/app/configs" `
            historyrag-backend:latest `
            /opt/venv/bin/streamlit run ui/app.py --server.port 8501 --server.address 0.0.0.0 --server.headless true | Out-Null
        Assert-LastExit "podman run historyrag-streamlit"
    }

    # 5. Recreate Observability Pod (historyrag-obs)
    if (-not $SkipObservability) {
        podman pod exists historyrag-obs 2>$null
        if ($LASTEXITCODE -eq 0) {
            Write-Host "Removing existing 'historyrag-obs' pod..." -ForegroundColor Yellow
            podman pod rm -f historyrag-obs | Out-Null
        }

        Write-Host "Creating 'historyrag-obs' pod..." -ForegroundColor Cyan
        podman pod create --name historyrag-obs --network historyrag-net -p 9090:9090 -p 3000:3000 | Out-Null
        Assert-LastExit "podman pod create historyrag-obs"

        $PromConfig = Join-Path $DashboardsDir "prometheus.yml"
        Write-Host "Starting Prometheus container (historyrag-prometheus)..." -ForegroundColor Cyan
        podman run -d `
            --pod historyrag-obs `
            --name historyrag-prometheus `
            --restart unless-stopped `
            -v "${PromConfig}:/etc/prometheus/prometheus.yml:ro" `
            prom/prometheus:latest `
            --config.file=/etc/prometheus/prometheus.yml --storage.tsdb.retention.time=15d | Out-Null
        Assert-LastExit "podman run historyrag-prometheus"

        Write-Host "Starting Grafana container (historyrag-grafana)..." -ForegroundColor Cyan
        podman run -d `
            --pod historyrag-obs `
            --name historyrag-grafana `
            --restart unless-stopped `
            -e GF_SECURITY_ADMIN_USER=admin `
            -e GF_SECURITY_ADMIN_PASSWORD=admin `
            -e GF_USERS_ALLOW_SIGN_UP=false `
            -v grafana-storage:/var/lib/grafana `
            grafana/grafana:latest | Out-Null
        Assert-LastExit "podman run historyrag-grafana"
    }

    # 6. Smoke check health endpoints
    Write-Host "Waiting for backend /health endpoint..." -ForegroundColor Cyan
    $healthy = $false
    for ($i = 1; $i -le 20; $i++) {
        try {
            $resp = Invoke-RestMethod -Uri "http://127.0.0.1:8000/health" -TimeoutSec 2
            if ($resp.status -eq "healthy") {
                $healthy = $true
                break
            }
        } catch {
            Start-Sleep -Seconds 2
        }
    }

    if ($healthy) {
        Write-Host "Backend health check PASSED." -ForegroundColor Green
    } else {
        Write-Warning "Backend did not become healthy within 40s. Check logs with: podman logs historyrag-api"
    }

    Write-Host "`n=== History-RAG Podman Deployment Ready ===" -ForegroundColor Green
    Write-Host "  React SaaS UI     : http://localhost:8080"
    Write-Host "  FastAPI Swagger   : http://localhost:8000/docs"
    Write-Host "  FastAPI Health    : http://localhost:8000/health"
    if (-not $SkipStreamlit) {
        Write-Host "  Streamlit UI      : http://localhost:8501"
    }
    if (-not $SkipObservability) {
        Write-Host "  Prometheus        : http://localhost:9090"
        Write-Host "  Grafana (admin)   : http://localhost:3000"
    }
}
finally {
    Pop-Location
}
