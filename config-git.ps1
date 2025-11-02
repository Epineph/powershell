#!/usr/bin/env pwsh
<#
.SYNOPSIS
  Configure Git with GPG signing and SSH authentication (GitHub-ready).

.DESCRIPTION
  - Prompts (or uses existing config) for Git user.name and user.email.
  - Generates a new GPG key (interactive) or lets you choose an existing secret key.
  - Sets git user.signingkey (and optionally commit.gpgsign=true).
  - Backs up existing SSH keys, generates a new ed25519 SSH key, starts ssh-agent, adds the key.
  - Prints your public SSH key and ASCII-armored GPG public key for GitHub.

.PARAMETER Help
  Show usage/help and exit.

.PARAMETER Quick
  Use non-interactive defaults where possible (still prompts for essentials).

.PARAMETER GpgKeyId
  Use this existing GPG key ID (long form) instead of generating a new one.

.PARAMETER SignAll
  Enable global commit signing by default (git config --global commit.gpgsign true).

.PARAMETER SshEmail
  Email comment to embed in the SSH key (defaults to git user.email).

.EXAMPLE
  .\config-git-ssh.ps1
.EXAMPLE
  .\config-git-ssh.ps1 -Quick -SignAll
.EXAMPLE
  .\config-git-ssh.ps1 -GpgKeyId ABCDEF1234567890 -SshEmail me@example.com -SignAll
#>

[CmdletBinding()]
param(
  [switch]$Help,
  [switch]$Quick,
  [string]$GpgKeyId,
  [switch]$SignAll,
  [string]$SshEmail
)

if ($Help) {
  @"
Usage: .\config-git-ssh.ps1 [-Quick] [-SignAll] [-GpgKeyId <LONG_ID>] [-SshEmail <email>] [-Help]

Steps performed:
  1) Ensure git, gpg, and OpenSSH are available.
  2) Configure git user.name and user.email (prompting if empty).
  3) Generate a new GPG key (interactive) or use -GpgKeyId to select an existing key.
  4) Set git signing key; optionally enable global commit signing (-SignAll).
  5) Backup existing ~/.ssh keys and generate a new ed25519 key; start ssh-agent; ssh-add the key.
  6) Print your SSH public key (for GitHub) and your GPG public key (ASCII-armored).

Tips:
  - Add SSH pubkey at: https://github.com/settings/keys
  - Add GPG pubkey at:  https://github.com/settings/keys (GPG section)
"@ | Write-Host
  exit 0
}

function Assert-Command {
  param([Parameter(Mandatory)][string]$Name,[string]$InstallHint = "")
  if (-not (Get-Command $Name -ErrorAction SilentlyContinue)) {
    $msg = "Required command '$Name' not found."
    if ($InstallHint) { $msg += " $InstallHint" }
    throw $msg
  }
}

function Read-NonEmpty {
  param([string]$Prompt,[string]$Default="")
  while ($true) {
    if ($Default) { $v = Read-Host "$Prompt [$Default]"; if (-not $v) { $v = $Default } }
    else          { $v = Read-Host $Prompt }
    if ($v) { return $v }
    Write-Warning "Value cannot be empty."
    if ($Quick) { throw "Missing required input for '$Prompt' in -Quick mode." }
  }
}

function Configure-GitIdentity {
  $curName  = git config --global user.name  2>$null
  $curEmail = git config --global user.email 2>$null
  $name  = if ($Quick -and $curName)  { $curName }  else { Read-NonEmpty -Prompt "Git user.name"  -Default $curName }
  $email = if ($Quick -and $curEmail) { $curEmail } else { Read-NonEmpty -Prompt "Git user.email" -Default $curEmail }
  git config --global user.name  "$name"
  git config --global user.email "$email"
  return $email
}

function Ensure-SshAgent {
  $svc = Get-Service -Name ssh-agent -ErrorAction SilentlyContinue
  if ($svc) {
    if ($svc.StartType -eq 'Disabled') {
      Set-Service -Name ssh-agent -StartupType Manual
    }
    if ($svc.Status -ne 'Running') {
      Start-Service -Name ssh-agent
    }
  }
  else {
    Write-Warning "OpenSSH agent service not found. Install 'OpenSSH Client' from Optional Features or via winget."
  }
}

function Backup-SSHKeys {
  $sshDir = Join-Path $HOME ".ssh"
  if (-not (Test-Path $sshDir)) { return $null }
  $hasKeys = Get-ChildItem -Path $sshDir -Filter "id_*" -ErrorAction SilentlyContinue
  if (-not $hasKeys) { return $null }
  $stamp = Get-Date -Format "yyyyMMdd-HHmmss"
  $backup = Join-Path $HOME ".ssh_backup\$stamp"
  New-Item -ItemType Directory -Force -Path $backup | Out-Null
  Copy-Item -Path (Join-Path $sshDir "*") -Destination $backup -Recurse -Force
  Write-Host "Backed up existing SSH keys to $backup" -ForegroundColor Yellow
  return $backup
}

function Generate-SSHKey {
  param([string]$EmailForKey)
  Assert-Command ssh-keygen "Install OpenSSH Client."
  $sshDir = Join-Path $HOME ".ssh"
  New-Item -ItemType Directory -Force -Path $sshDir | Out-Null
  $keyBase = Join-Path $sshDir "id_ed25519"
  if (Test-Path $keyBase) {
    $yn = if ($Quick) { 'y' } else { Read-Host "SSH key exists at $keyBase. Generate a new one and backup old? (y/n)" }
    if ($yn -match '^[Yy]') {
      $null = Backup-SSHKeys
      Remove-Item -Force -ErrorAction SilentlyContinue "$keyBase","$keyBase.pub"
    } else {
      return $keyBase
    }
  }
  ssh-keygen -t ed25519 -C "$EmailForKey" -f "$keyBase"
  Ensure-SshAgent
  Assert-Command ssh-add "Install OpenSSH Client."
  ssh-add "$keyBase" | Out-Null
  return $keyBase
}

function Generate-GpgKeyInteractive {
  Assert-Command gpg "Install GnuPG (e.g., Gpg4win)."
  Write-Host "Starting interactive GPG key generation..." -ForegroundColor Cyan
  & gpg --full-generate-key
}

function Select-GpgKey {
  Assert-Command gpg
  Write-Host "`nYour GPG secret keys:" -ForegroundColor Cyan
  & gpg --list-secret-keys --keyid-format=long
  $id = if ($GpgKeyId) {
    $GpgKeyId
  } else {
    if ($Quick) { throw "No -GpgKeyId provided in -Quick mode." }
    Read-NonEmpty -Prompt "Enter the LONG GPG key ID to use for signing"
  }
  return $id
}

function Export-GpgPublic {
  param([Parameter(Mandatory)][string]$KeyId)
  Assert-Command gpg
  Write-Host "`nYour ASCII-armored GPG public key (copy into GitHub > GPG keys):" -ForegroundColor Cyan
  & gpg --armor --export "$KeyId"
}

function Configure-GitGpg {
  param([Parameter(Mandatory)][string]$KeyId,[switch]$EnableSignAll)
  $gpgPath = (Get-Command gpg).Path
  git config --global user.signingkey "$KeyId"
  git config --global gpg.program    "$gpgPath"
  try { git config --global gpg.format openpgp } catch {}
  if ($EnableSignAll) {
    git config --global commit.gpgsign true
  }
}

# --------------------------- Main flow ---------------------------
try {
  Assert-Command git "Install Git."
  Assert-Command gpg "Install GnuPG (Gpg4win)."
  Assert-Command ssh "Install OpenSSH Client."

  $email = Configure-GitIdentity
  if (-not $GpgKeyId) { Generate-GpgKeyInteractive }
  $keyId = Select-GpgKey
  Configure-GitGpg -KeyId $keyId -EnableSignAll:$SignAll
  Export-GpgPublic -KeyId $keyId

  $sshEmailEff = if ($SshEmail) { $SshEmail } else { $email }
  $sshKeyPath  = Generate-SSHKey -EmailForKey $sshEmailEff
  Write-Host "`nYour SSH public key (copy into GitHub > SSH keys):" -ForegroundColor Cyan
  Get-Content "${sshKeyPath}.pub"

  Write-Host "`nAll done." -ForegroundColor Green
  Write-Host "Open GitHub SSH keys: https://github.com/settings/keys"
  Write-Host "Open GitHub GPG keys: https://github.com/settings/keys"
}
catch {
  Write-Error $_
  exit 1
}

