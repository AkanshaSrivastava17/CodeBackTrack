<#
.SYNOPSIS
    Stops and optionally removes History-RAG Podman pods.
#>
param(
    [switch]$Remove
)

$pods = @("historyrag-app", "historyrag-obs")

foreach ($pod in $pods) {
    podman pod exists $pod 2>$null
    if ($LASTEXITCODE -eq 0) {
        if ($Remove) {
            Write-Host "Removing pod '$pod'..." -ForegroundColor Yellow
            podman pod rm -f $pod | Out-Null
        } else {
            Write-Host "Stopping pod '$pod'..." -ForegroundColor Yellow
            podman pod stop $pod | Out-Null
        }
    } else {
        Write-Host "Pod '$pod' does not exist." -ForegroundColor DarkGray
    }
}

Write-Host "Done." -ForegroundColor Green
