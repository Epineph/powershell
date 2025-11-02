#!/usr/bin/env pwsh
<#
.SYNOPSIS
    Build and (optionally) install a project from source, auto-detecting the build system.

.DESCRIPTION
    * Creates/uses a "build" subdirectory if CMake is detected.
    * Supports common build systems (CMake, Make, Cargo, Python, Node, Go).
    * Can install to a specified directory and append/prepend it to PATH.
    * Can run in auto/noninteractive mode.

.PARAMETER Directory
    Path to the project directory (default: current directory).

.PARAMETER Install
    Perform installation after build.

.PARAMETER PathTarget
    Optional install prefix. Default: "$HOME\bin"

.PARAMETER Auto
    Noninteractive: assume defaults for prompts.
#>

param(
    [string]$Directory = (Get-Location).Path,
    [switch]$Install,
    [string]$PathTarget = "$HOME\bin",
    [switch]$Auto
)

# Ensure install dir exists
$PathTarget = (Resolve-Path -LiteralPath $PathTarget -ErrorAction SilentlyContinue) -or $PathTarget
New-Item -ItemType Directory -Force -Path $PathTarget | Out-Null

function Add-ToPath {
    param(
        [string]$Dir,
        [ValidateSet("User","System")]$Scope = "User",
        [switch]$Prepend
    )
    $target = if ($Scope -eq "System") { "Machine" } else { "User" }
    $current = [Environment]::GetEnvironmentVariable("PATH", $target) -split ';'
    if ($current -contains $Dir) { return }
    if ($Prepend) { $new = ,$Dir + $current } else { $new = $current + $Dir }
    [Environment]::SetEnvironmentVariable("PATH", ($new -join ';'), $target)
    Write-Host "Added $Dir to $Scope PATH"
}

function Build-Project {
    param([string]$Path)
    Push-Location $Path
    try {
        if (Test-Path "CMakeLists.txt") {
            if (-not (Test-Path "build")) { New-Item -ItemType Directory build | Out-Null }
            Set-Location build
            cmake .. -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=$PathTarget
            cmake --build . --config Release --parallel
        }
        elseif (Test-Path "configure") {
            ./configure --prefix=$PathTarget
            make -j
        }
        elseif (Test-Path "Makefile") {
            make -j
        }
        elseif (Test-Path "Cargo.toml") {
            cargo build --release
        }
        elseif (Test-Path "setup.py") {
            python setup.py build
        }
        elseif (Test-Path "pyproject.toml") {
            pip install -e .
        }
        elseif (Test-Path "package.json") {
            if (Get-Command yarn -ErrorAction SilentlyContinue) {
                yarn install; yarn build
            } elseif (Get-Command npm -ErrorAction SilentlyContinue) {
                npm install; npm run build
            }
        }
        elseif (Test-Path "go.mod") {
            go build ./...
        }
        else {
            throw "No recognizable build system found."
        }
    }
    finally {
        Pop-Location
    }
}

function Install-Project {
    param([string]$Path)
    Push-Location $Path
    try {
        if (Test-Path "CMakeLists.txt") {
            Set-Location build
            cmake --install .
        }
        elseif (Test-Path "configure" -or Test-Path "Makefile") {
            make install
        }
        elseif (Test-Path "Cargo.toml") {
            cargo install --path . --root $PathTarget
        }
        elseif (Test-Path "setup.py") {
            python setup.py install --prefix $PathTarget
        }
        elseif (Test-Path "pyproject.toml") {
            pip install --prefix $PathTarget -e .
        }
        elseif (Test-Path "package.json") {
            npm install -g . --prefix $PathTarget
        }
        elseif (Test-Path "go.mod") {
            go install ./...
        }
        else {
            Write-Warning "No recognizable installation method."
        }
        Add-ToPath -Dir $PathTarget -Scope User -Prepend
    }
    finally {
        Pop-Location
    }
}

# --- Main ---
$proj = Resolve-Path $Directory
Write-Host "Building project at $proj" -ForegroundColor Cyan

Build-Project -Path $proj

if ($Install) {
    Install-Project -Path $proj
} elseif (-not $Auto) {
    $ans = Read-Host "Install project to $PathTarget? (y/n)"
    if ($ans -match '^[Yy]') { Install-Project -Path $proj }
}

Write-Host "Done." -ForegroundColor Green

