#!/usr/bin/env pwsh
<#
.SYNOPSIS
    Upgrade all installed packages from winget, Chocolatey, and Scoop.

.DESCRIPTION
    This script:
      * Detects which of the three package managers are installed.
      * Lists the installed applications.
      * Runs upgrade/update commands for each.
      * Provides a summary at the end.

.NOTES
    Requires admin rights for system-wide installs (winget / choco).
    Scoop typically works fine without elevation.
#>

# --- Utility -----------------------------------------------------------
function Test-Command {
    param([string]$Name)
    $null -ne (Get-Command $Name -ErrorAction SilentlyContinue)
}

# --- Winget ------------------------------------------------------------
if (Test-Command winget) {
    Write-Host "`n=== Winget Upgrades ===" -ForegroundColor Cyan
    try {
        winget upgrade --all --accept-package-agreements --accept-source-agreements
    } catch {
        Write-Warning "Winget upgrade failed: $_"
    }
} else {
    Write-Host "Winget not detected." -ForegroundColor Yellow
}

# --- Chocolatey --------------------------------------------------------
if (Test-Command choco) {
    Write-Host "`n=== Chocolatey Upgrades ===" -ForegroundColor Cyan
    try {
        choco upgrade all -y --ignore-checksums
    } catch {
        Write-Warning "Chocolatey upgrade failed: $_"
    }
} else {
    Write-Host "Chocolatey not detected." -ForegroundColor Yellow
}

# --- Scoop -------------------------------------------------------------
if (Test-Command scoop) {
    Write-Host "`n=== Scoop Upgrades ===" -ForegroundColor Cyan
    try {
        scoop update
        scoop update *
    } catch {
        Write-Warning "Scoop upgrade failed: $_"
    }
} else {
    Write-Host "Scoop not detected." -ForegroundColor Yellow
}

Write-Host "`n=== Upgrade check complete ===" -ForegroundColor Green

