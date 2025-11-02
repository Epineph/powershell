#!/usr/bin/env pwsh
#requires -Version 5.1
<#
ps-secret.ps1 — Minimal secret store (DPAPI or passphrase key)

Concept
  - DPAPI mode:   Uses Windows Data Protection API via ConvertFrom-SecureString.
                  Only the same user on the same machine can decrypt.
  - Keyed mode:   Derives a 256-bit key from a user keyword (PBKDF2/SHA-256).
                  Anyone with the blob + keyword can decrypt (portable).

Security notes
  - This is encryption (not mere obfuscation). Strength depends on DPAPI or on
    the keyword + PBKDF2 parameters.
  - Do not store the keyword near the ciphertext. Console printing is risky;
    prefer clipboard copy.

Usage
  - .\ps-secret.ps1 store  -Id <name> -Mode dpapi
  - .\ps-secret.ps1 store  -Id <name> -Mode keyed -Keyword "<passphrase>"
  - .\ps-secret.ps1 reveal -Id <name> [-Keyword "<passphrase>"] [-Copy|-AsPlain]
  - .\ps-secret.ps1 list
  - .\ps-secret.ps1 remove -Id <name>
  - .\ps-secret.ps1 help
#>

param(
  [Parameter(Mandatory=$false)]
  [ValidateSet('store','reveal','list','remove','help')]
  [string]$Command = 'help',

  [string]$Id,
  [ValidateSet('dpapi','keyed')]
  [string]$Mode,
  [string]$Keyword,
  [switch]$Copy,
  [switch]$AsPlain,
  [switch]$Raw
)

# ─────────────────────────────────────────────────────────────────────────────
# Utilities (Windows/PowerShell-native; no external tools)
# ─────────────────────────────────────────────────────────────────────────────

function Show-Help {
  @'
# ps-secret — tiny PowerShell secret store

**Synopsis**
- `ps-secret store  -Id <name> -Mode dpapi`
- `ps-secret store  -Id <name> -Mode keyed -Keyword "<passphrase>"`
- `ps-secret reveal -Id <name> [-Keyword "<passphrase>"] [-Copy|-AsPlain]`
- `ps-secret list`
- `ps-secret remove -Id <name>`
- `ps-secret help`

**Modes**
- DPAPI  : Local-only; simplest and strong for a single Windows account.
- Keyed  : Portable; decrypt with the same keyword (PBKDF2-derived key).

**Examples**
PS> .\ps-secret.ps1 store -Id github -Mode dpapi
PS> .\ps-secret.ps1 reveal -Id github -Copy
PS> .\ps-secret.ps1 store -Id mail -Mode keyed -Keyword "cobalt-hydra"
PS> .\ps-secret.ps1 reveal -Id mail -Keyword "cobalt-hydra" -AsPlain

**Flags**
- -Copy    : Copy revealed plaintext to the clipboard.
- -AsPlain : Print plaintext to stdout (riskier).
- -Raw     : Emit only the plaintext (scripting).

Storage:  $HOME\.ps-secrets\<id>.json
'@ | Write-Host
}

function Get-StoreDir {
  $dir = Join-Path $HOME ".ps-secrets"
  if (-not (Test-Path -LiteralPath $dir)) {
    $null = New-Item -ItemType Directory -Path $dir -Force
  }
  return $dir
}

function Normalize-Id {
  param([string]$Id)
  if ([string]::IsNullOrWhiteSpace($Id)) {
    throw "Id is required."
  }
  $norm = $Id.ToLowerInvariant()
  if ($norm -notmatch '^[a-z0-9._-]{1,64}$') {
    throw "Id must match regex: ^[a-z0-9._-]{1,64}$"
  }
  return $norm
}

function Get-SecretPath {
  param([string]$Id)
  Join-Path (Get-StoreDir) "$Id.json"
}

function New-RandomBytes {
  param([int]$Count = 16)
  # Compatible with Windows PowerShell 5.1 (.NET 4.8)
  $rng = New-Object System.Security.Cryptography.RNGCryptoServiceProvider
  try {
    $buf = New-Object byte[] $Count
    $rng.GetBytes($buf)
    return $buf
  } finally {
    $rng.Dispose()
  }
}

function Derive-Key {
  param(
    [Parameter(Mandatory=$true)][string]$Keyword,
    [byte[]]$Salt,
    [int]$Iterations = 200000,
    [int]$Bytes = 32
  )
  if (-not $Salt) { $Salt = New-RandomBytes 16 }
  $pbkdf2 = New-Object System.Security.Cryptography.Rfc2898DeriveBytes `
    ($Keyword, $Salt, $Iterations, `
     [System.Security.Cryptography.HashAlgorithmName]::SHA256)
  $key = $pbkdf2.GetBytes($Bytes)
  [PSCustomObject]@{
    Key        = $key
    Salt       = $Salt
    Iterations = $Iterations
  }
}

function SecureString-ToPlain {
  param([Parameter(Mandatory=$true)][SecureString]$Secure)
  $ptr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($Secure)
  try {
    [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr)
  } finally {
    [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr)
  }
}

# ─────────────────────────────────────────────────────────────────────────────
# Core operations
# ─────────────────────────────────────────────────────────────────────────────

function Store-Secret {
  param(
    [Parameter(Mandatory=$true)][string]$Id,
    [Parameter(Mandatory=$true)][ValidateSet('dpapi','keyed')]$Mode,
    [string]$Keyword
  )

  $Id   = Normalize-Id $Id
  $path = Get-SecretPath $Id

  $secret = Read-Host -AsSecureString -Prompt "Enter secret for '$Id'"
  if (-not $secret) { throw "Empty secret refused." }

  $meta = [ordered]@{
    id         = $Id
    mode       = $Mode
    created    = (Get-Date).ToUniversalTime().ToString("o")
    salt       = $null
    iterations = $null
    cipher     = $null
  }

  if ($Mode -eq 'dpapi') {
    $meta.cipher = $secret | ConvertFrom-SecureString
  } else {
    if ([string]::IsNullOrWhiteSpace($Keyword)) {
      throw "Keyword is required for -Mode keyed."
    }
    $d = Derive-Key -Keyword $Keyword
    $meta.salt       = [Convert]::ToBase64String($d.Salt)
    $meta.iterations = $d.Iterations
    $meta.cipher     = $secret | ConvertFrom-SecureString -Key $d.Key
    [Array]::Clear($d.Key, 0, $d.Key.Length) | Out-Null
  }

  $json = $meta | ConvertTo-Json -Depth 3
  $json | Set-Content -Encoding UTF8 -LiteralPath $path
  Write-Host "Stored '$Id' at $path ($Mode)."
}

function Reveal-Secret {
  param(
    [Parameter(Mandatory=$true)][string]$Id,
    [string]$Keyword,
    [switch]$Copy,
    [switch]$AsPlain,
    [switch]$Raw
  )
  $Id   = Normalize-Id $Id
  $path = Get-SecretPath $Id

  if (-not (Test-Path -LiteralPath $path)) {
    throw "No such secret: '$Id'."
  }

  $meta   = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
  $mode   = "$($meta.mode)".ToLowerInvariant()
  $cipher = [string]$meta.cipher

  switch ($mode) {
    'dpapi' {
      $sec = ConvertTo-SecureString $cipher
    }
    'keyed' {
      if ([string]::IsNullOrWhiteSpace($Keyword)) {
        throw "Keyword required to reveal '$Id' (keyed mode)."
      }
      $salt  = [Convert]::FromBase64String([string]$meta.salt)
      $iters = [int]$meta.iterations
      $d     = Derive-Key -Keyword $Keyword -Salt $salt -Iterations $iters
      $sec   = ConvertTo-SecureString $cipher -Key $d.Key
      [Array]::Clear($d.Key, 0, $d.Key.Length) | Out-Null
    }
    default { throw "Unknown mode '$mode' in metadata." }
  }

  $plain = SecureString-ToPlain $sec

  if ($Copy) {
    try {
      # PowerShell 5.1+ Set-Clipboard; if unavailable, fall back to printing info
      if (Get-Command Set-Clipboard -ErrorAction SilentlyContinue) {
        Set-Clipboard -Value $plain
        if (-not $Raw) { Write-Host "Secret '$Id' copied to clipboard." }
        return
      } else {
        if (-not $Raw) {
          Write-Warning "Set-Clipboard not available; printing is safer disabled."
        }
      }
    } finally {
      $plain = ' ' * 1  # best-effort quick clear
    }
  }

  if ($AsPlain -or $Raw) {
    if ($Raw) { Write-Output $plain } else { Write-Host $plain }
    return
  }

  Write-Host "Secret '$Id' decrypted (not printed). Use -Copy or -AsPlain."
}

function List-Secrets {
  Get-ChildItem -LiteralPath (Get-StoreDir) -Filter *.json |
    ForEach-Object {
      $m = Get-Content -LiteralPath $_.FullName -Raw | ConvertFrom-Json
      "{0,-24}  {1,-6}  {2}" -f $m.id, $m.mode, $m.created
    }
}

function Remove-Secret {
  param([Parameter(Mandatory=$true)][string]$Id)
  $Id   = Normalize-Id $Id
  $path = Get-SecretPath $Id
  if (Test-Path -LiteralPath $path) {
    Remove-Item -LiteralPath $path -Force
    Write-Host "Removed '$Id'."
  } else {
    throw "No such secret: '$Id'."
  }
}

# ─────────────────────────────────────────────────────────────────────────────
# Dispatch
# ─────────────────────────────────────────────────────────────────────────────

try {
  switch ($Command) {
    'help'   { Show-Help }
    'list'   { List-Secrets }
    'store'  {
      if (-not $Id -or -not $Mode) { throw "Use: store -Id <id> -Mode <dpapi|keyed>" }
      Store-Secret -Id $Id -Mode $Mode -Keyword $Keyword
    }
    'reveal' {
      if (-not $Id) { throw "Use: reveal -Id <id> [-Keyword <kw>] [-Copy|-AsPlain]" }
      Reveal-Secret -Id $Id -Keyword $Keyword -Copy:$Copy -AsPlain:$AsPlain -Raw:$Raw
    }
    'remove' {
      if (-not $Id) { throw "Use: remove -Id <id>" }
      Remove-Secret -Id $Id
    }
    default { Show-Help }
  }
} catch {
  Write-Error $_.Exception.Message
  exit 1
}

