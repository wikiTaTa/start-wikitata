<#
 onboard-windows.ps1 — wikiTaTa Windows onboarding (card ce413352 / ONBOARD-M5).
 Runs on the PowerShell every Windows 10/11 has (Windows PowerShell 5.1) and on PowerShell 7.
 Invoked per onboard.html:
   $env:WT_USERNAME="you"; $env:WT_JWT="<session jwt>"; irm https://start.wikitata.com/onboard-windows.ps1 | iex
 Mirrors scripts/onboard-linux.sh stages. Logging contract: JSONL to
 $env:APPDATA\wikitata\install.jsonl AND best-effort upsert to user_service_configs.
 Secrets: WT_JWT + the self-heal device token are stored DPAPI-protected; they are
 never echoed and never logged (names/lengths only).
#>
$ErrorActionPreference = 'Stop'
# S1314 (task d1693cca): a clean Windows 11 has execution policy Restricted, so npm.ps1 and other .ps1 shims refuse to
# load ("running scripts is disabled on this system"). This run only: Process scope ends with this window, needs no
# admin and changes nothing on the machine.
try { Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass -Force } catch { }
# Windows PowerShell 5.1 does not load System.Security on its own, and [DataProtectionScope] is resolved where it is
# written (Stage 6), before ProtectToFile runs its own Add-Type (S1314: "Unable to find type").
Add-Type -AssemblyName System.Security

# ── Config / contract ─────────────────────────────────────────────────────────
# The tenant plane (user rows, RLS by the sign-in's sub): its address and publishable key travel as ONE pair (task
# f0bb02cc). The /i/<code> shim sets both from the same server config; when only part of the pair arrives, the
# built-in pair is used — never one database's key against another's address (that was "Invalid API key").
$WtTenantUrlDefault = 'https://qfvnynyjeydxchtrwznk.supabase.co'
$WtTenantKeyDefault = 'sb_publishable_xizlPDZaiw3dusGhPqul3A_28vmrpfu'
if ($env:WT_TENANT_URL -and $env:WT_SB_ANON_KEY) { $WT_SB_URL = $env:WT_TENANT_URL; $WT_SB_ANON_KEY = $env:WT_SB_ANON_KEY }
else { $WT_SB_URL = $WtTenantUrlDefault; $WT_SB_ANON_KEY = $WtTenantKeyDefault }
$WT_USERNAME    = $env:WT_USERNAME
$WT_JWT         = $env:WT_JWT
$CfgDir   = Join-Path $env:APPDATA 'wikitata'
$DataDir  = Join-Path $env:PROGRAMDATA 'wikitata'
$LogFile  = Join-Path $CfgDir 'install.jsonl'
$RepoDir  = Join-Path $env:USERPROFILE 'git\wikitata'
$SelfHealDir = Join-Path $RepoDir 'tools\self-heal'
$script:Errors = 0

# ── Helpers (parity with onboard-linux.sh) ───────────────────────────────────
function Banner([string]$t, [string]$d) { Write-Host "`n===== $t =====" -ForegroundColor Cyan; if ($d) { Write-Host "  $d" -ForegroundColor DarkGray } }
function Ok([string]$m)    { Write-Host "  OK: $m" -ForegroundColor Green }
function Warn2([string]$m) { Write-Host "  WARN: $m" -ForegroundColor Yellow; $script:Errors++ }
function Why([string]$m)   { Write-Host "  Why: $m" -ForegroundColor DarkGray }
function LogLocal([string]$stage, [string]$status, [string]$detail = '') {
  New-Item -ItemType Directory -Force -Path $CfgDir | Out-Null
  $row = @{ ts = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ'); stage = $stage; status = $status; detail = $detail; platform = 'windows'; user = $WT_USERNAME } | ConvertTo-Json -Compress
  Add-Content -Path $LogFile -Value $row
}
function Invoke-Retry([int]$Attempts, [int]$DelaySec, [scriptblock]$Body) {
  for ($i = 1; $i -le $Attempts; $i++) {
    try { return & $Body } catch {
      if ($i -eq $Attempts) { throw }
      Write-Host "  attempt $i/$Attempts failed — retrying in ${DelaySec}s..." -ForegroundColor Yellow
      Start-Sleep -Seconds $DelaySec; $DelaySec *= 2
    }
  }
}
# Runs a native command with its stderr dropped. Windows PowerShell 5.1 turns every stderr line of a native command
# into an error record when 2> is redirected, and with $ErrorActionPreference = 'Stop' that ends the whole run — S1314:
# git's "Permanently added 'github.com' to the list of known hosts" stopped Stage 5, and `claude mcp get` on a fresh
# machine ("No MCP server found") would have skipped the MCP registration. Exit codes still land in $LASTEXITCODE.
function Invoke-Native([scriptblock]$Cmd) {
  $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  try { & $Cmd 2>$null } finally { $ErrorActionPreference = $prev }
}
function WtSvcUpsert([string]$svc, $port, [string]$path, [string]$status, [string]$detail) {
  if (-not $WT_JWT -or -not $WT_SB_ANON_KEY) { LogLocal "db:$svc" 'skipped' 'no_jwt'; return }
  # service_slug is the tenant plane's key (`service` is generated from it); device_id lets a re-run update its own row.
  $body = @{ service_slug = $svc; device_id = $(if ($DeviceId) { $DeviceId } else { $null }); port = $port; local_path = $path; status = $status; created_by = $WT_USERNAME; config = @{ detail = $detail; platform = 'windows' } } | ConvertTo-Json -Compress
  try {
    Invoke-RestMethod -Method Post -Uri "$WT_SB_URL/rest/v1/user_service_configs?on_conflict=user_id,device_id,service_slug" -TimeoutSec 10 `
      -Headers @{ apikey = $WT_SB_ANON_KEY; Authorization = "Bearer $WT_JWT"; Prefer = 'resolution=merge-duplicates'; 'Content-Profile' = 'wikitata' } `
      -ContentType 'application/json; charset=utf-8' -Body $body | Out-Null
    LogLocal "db:$svc" 'ok' $detail
  } catch { Warn2 "Status row $svc was refused: $($_.Exception.Message)"; LogLocal "db:$svc" 'refused' $_.Exception.Message }
}
function ProtectToFile([string]$plain, [string]$file, [System.Security.Cryptography.DataProtectionScope]$scope) {
  Add-Type -AssemblyName System.Security
  $bytes = [System.Security.Cryptography.ProtectedData]::Protect([Text.Encoding]::UTF8.GetBytes($plain), $null, $scope)
  [IO.File]::WriteAllBytes($file, $bytes)
}

# ── Opening brief ─────────────────────────────────────────────────────────────
Write-Host ""
Write-Host "  ================================================================" -ForegroundColor DarkGray
Write-Host "  wikiTaTa Developer Setup — What this installs and why" -ForegroundColor White
Write-Host "  ================================================================" -ForegroundColor DarkGray
Write-Host ""
Write-Host "  → Installs the tools Claude Code depends on" -ForegroundColor Cyan
Write-Host "    Node.js and git are the runtime foundation. Claude Code and the" -ForegroundColor DarkGray
Write-Host "    wikiTaTa MCP server both run on Node.js." -ForegroundColor DarkGray
Write-Host ""
Write-Host "  → Connects Claude to the hosted wikiTaTa MCP (mcp.wikitata.com)" -ForegroundColor Cyan
Write-Host "    The MCP bridges Claude to your workspace. Without it," -ForegroundColor DarkGray
Write-Host "    Claude is a generic AI — not your AI. Nothing MCP-related runs locally." -ForegroundColor DarkGray
Write-Host ""
Write-Host "  → Stores your credentials securely (DPAPI, never plaintext)" -ForegroundColor Cyan
Write-Host "    Your JWT is encrypted to your Windows account — only this machine" -ForegroundColor DarkGray
Write-Host "    can read it. No passwords exposed in environment variables." -ForegroundColor DarkGray
Write-Host ""
Write-Host "  → Registers this device and sets up self-monitoring" -ForegroundColor Cyan
Write-Host "    Self-heal detects connection problems and fixes them automatically." -ForegroundColor DarkGray
Write-Host "    Device registration links this machine to your workspace." -ForegroundColor DarkGray
Write-Host ""
Write-Host "  Every stage checks before installing. Safe to re-run." -ForegroundColor DarkGray
Write-Host "  Fresh machine: about 5 minutes." -ForegroundColor DarkGray
Write-Host ""
Write-Host "  ================================================================" -ForegroundColor DarkGray
Write-Host ""
Read-Host "  Ready to begin? Press Enter"

# ── STAGE 0 — Identity & prerequisites ────────────────────────────────────────
Banner 'STAGE 0 — Identity & Prerequisites' 'Verifying credentials and environment'
Why 'Your username and JWT come pre-filled from my.wikitata.com/setup. They tell'
Why 'each stage who you are and authorize the database calls that follow.'
if (-not $WT_USERNAME) { throw 'WT_USERNAME env var is required (set it per the start.wikitata.com instructions)' }
if (-not $WT_JWT)      { Warn2 'WT_JWT missing — DB logging, device registration and self-heal will be skipped' }
if (-not $WT_SB_ANON_KEY) { Warn2 'WT_SB_ANON_KEY missing — REST calls disabled' }
# The sign-in itself is checked by the activation exchange (Stage 7a), the same one exchange onboard-linux.sh uses.
# (S1314: the old REST probe here asked onoujm to accept the /setup sign-in token directly; it never does, so every
# clean run printed a 401 WARN and counted an issue.)
LogLocal 'stage0' 'ok' "user:$WT_USERNAME jwt_len:$($WT_JWT.Length)"

# ── STAGE 1 — Platform detect ─────────────────────────────────────────────────
Banner 'STAGE 1 — Platform' 'Windows version + package manager'
Why 'Confirms your Windows version and whether winget is available. winget is the'
Why 'preferred installer — if missing, some steps fall back to manual prompts.'
$os = Get-CimInstance Win32_OperatingSystem
Ok "$($os.Caption) (build $($os.BuildNumber)) · PowerShell $($PSVersionTable.PSVersion)"
$HasWinget = [bool](Get-Command winget -ErrorAction SilentlyContinue)
if ($HasWinget) { Ok 'winget available' } else { Warn2 'winget not found — installs fall back to manual prompts' }
LogLocal 'stage1' 'ok' "build:$($os.BuildNumber) winget:$HasWinget"
WtSvcUpsert 'onboard:platform' $null $env:COMPUTERNAME 'active' "windows build $($os.BuildNumber)"

# ── STAGE 1b — Google Chrome (S1115, task dd2ad641) — installed only with a yes ──
Banner 'STAGE 1b — Google Chrome' 'the browser wikiTaTa and its helper are built and tested on'
Why 'wikiTaTa runs in your browser, and the wikiTaTa browser helper is a Chrome extension.'
$ChromePaths = @("$env:ProgramFiles\Google\Chrome\Application\chrome.exe", "${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe", "$env:LOCALAPPDATA\Google\Chrome\Application\chrome.exe")
$ChromeExe = $ChromePaths | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
if ($ChromeExe) {
  Ok "Google Chrome $((Get-Item $ChromeExe).VersionInfo.ProductVersion)"
} elseif (-not $HasWinget) {
  Warn2 'Google Chrome not found and winget unavailable — install it from https://www.google.com/chrome'
} else {
  $yn = Read-Host '  Google Chrome is not installed. Install it now with winget? [y/N]'
  if ($yn -match '^(y|yes)$') {
    try { Invoke-Retry 3 2 { winget install --id Google.Chrome -e --accept-source-agreements --accept-package-agreements --silent | Out-Null } } catch { }
    $ChromeExe = $ChromePaths | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
    if ($ChromeExe) { Ok "Google Chrome installed — $((Get-Item $ChromeExe).VersionInfo.ProductVersion)" }
    else { Warn2 'Chrome did not install — download it from https://www.google.com/chrome' }
  } else { Write-Host '  Skipped — you can install Chrome any time from https://www.google.com/chrome' -ForegroundColor DarkGray }
}
LogLocal 'stage1b' 'ok' "chrome:$([bool]$ChromeExe)"

# ── STAGE 1c — wikiTaTa desktop app (optional; task 29d56685: the ONE desktop installer, my.wikitata.com/i/desktop.ps1) ──
Banner 'STAGE 1c — wikiTaTa desktop app (optional)' 'wikiTaTa in its own window — it keeps itself up to date'
Why 'The same wikiTaTa you use in the browser, in its own app window. You can skip this.'
if (-not $WT_JWT) {
  Write-Host '  Skipped — the download needs your sign-in; run the command from https://my.wikitata.com/setup' -ForegroundColor DarkGray
} else {
  $yn = Read-Host '  Install the wikiTaTa desktop app? [y/N]'
  if ($yn -match '^(y|yes)$') {
    try {
      $deskPs = Invoke-RestMethod 'https://my.wikitata.com/i/desktop.ps1' -TimeoutSec 30
      # The sign-in reaches the installer as a variable in its own script text: never argv, never the environment.
      Invoke-Expression ("`$WtDesktopJwt = '" + $WT_JWT + "'`n" + $deskPs)
      Ok 'wikiTaTa desktop app installer finished'
      LogLocal 'stage1c' 'ok' 'desktop'
    } catch { Warn2 "The desktop app didn't install: $($_.Exception.Message)"; LogLocal 'stage1c' 'fail' $_.Exception.Message }
    finally { $deskPs = $null }
  } else { Write-Host '  Skipped — wikiTaTa works in Chrome at https://my.wikitata.com' -ForegroundColor DarkGray }
}

# ── STAGE 1d — wikiTaTa browser helper (optional; task c5c1c3f2: browser-helper.ps1, the Windows twin of browser-helper.sh) ──
Banner 'STAGE 1d — wikiTaTa browser helper (optional)' 'a small Chrome extension that opens wikiTaTa links in the app, or in one wikiTaTa tab'
try {
  $helperPs = Invoke-RestMethod "$(if ($env:WT_BASE) { $env:WT_BASE } else { 'https://start.wikitata.com' })/browser-helper.ps1" -TimeoutSec 30
  $WtHelperRc = 1
  Invoke-Expression $helperPs
  switch ($WtHelperRc) {
    0 { LogLocal 'stage1d' 'ok' 'helper' }
    { $_ -in 3, 4 } { LogLocal 'stage1d' 'skip' 'helper' }
    default { Warn2 "The browser helper didn't install (see above) — wikiTaTa works in your browser"; LogLocal 'stage1d' 'fail' 'helper' }
  }
} catch {
  Write-Host '  Couldn''t download the browser helper installer — add it later: irm https://start.wikitata.com/browser-helper.ps1 | iex' -ForegroundColor DarkGray
  LogLocal 'stage1d' 'skip' 'helper-download'
} finally { $helperPs = $null }

# ── STAGE 2 — Dependencies (git) ─────────────────────────────────────────────
Banner 'STAGE 2 — Dependencies' 'git'
Why 'git is needed to clone the wikiTaTa repo and pull future updates.'
Why 'Already installed? This stage skips in under a second.'
if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
  if ($HasWinget) {
    Invoke-Retry 3 2 { winget install --id Git.Git -e --accept-source-agreements --accept-package-agreements --silent | Out-Null }
    $env:Path = [Environment]::GetEnvironmentVariable('Path','Machine') + ';' + [Environment]::GetEnvironmentVariable('Path','User')
  } else { throw 'git missing and winget unavailable — install Git for Windows, then re-run' }
}
Ok "git $((git --version) -replace 'git version ','')"
LogLocal 'stage2' 'ok' 'git'

# ── STAGE 3 — Node.js ────────────────────────────────────────────────────────
Banner 'STAGE 3 — Node.js' 'LTS runtime for Claude Code + MCP server + poller'
Why 'Claude Code runs on Node.js. The wikiTaTa MCP server — the bridge between'
Why 'Claude and your workspace — also runs on Node.js. Both need it at runtime.'
if (-not (Get-Command node -ErrorAction SilentlyContinue)) {
  if ($HasWinget) {
    Invoke-Retry 3 2 { winget install --id OpenJS.NodeJS.LTS -e --accept-source-agreements --accept-package-agreements --silent | Out-Null }
    $env:Path = [Environment]::GetEnvironmentVariable('Path','Machine') + ';' + [Environment]::GetEnvironmentVariable('Path','User')
  } else { throw 'node missing and winget unavailable — install Node LTS, then re-run' }
}
Ok "node $(node --version)"
LogLocal 'stage3' 'ok' (node --version)

# ── STAGE 4 — Claude Code CLI ────────────────────────────────────────────────
Banner 'STAGE 4 — Claude Code' 'Anthropic native installer (claude.exe)'
Why 'Claude Code is the AI assistant you will use every day. This is the CLI that'
Why 'loads your MCP servers, manages your config, and runs your sessions.'
# S1314 (task d1693cca): the npm package installs claude.ps1, which a default Windows (execution policy Restricted)
# refuses to run in every NEW PowerShell window. The native installer ships claude.exe into ~\.local\bin.
$ClaudeBin = Join-Path $env:USERPROFILE '.local\bin'
$cc = Get-Command claude -ErrorAction SilentlyContinue
if (-not $cc -or $cc.CommandType -ne 'Application') {
  Invoke-Retry 3 3 { Invoke-RestMethod 'https://claude.ai/install.ps1' | Invoke-Expression | Out-Null }
  $userPath = [Environment]::GetEnvironmentVariable('Path','User')
  if (-not (($userPath -split ';') -contains $ClaudeBin)) {
    [Environment]::SetEnvironmentVariable('Path', ($ClaudeBin + ';' + $userPath).TrimEnd(';'), 'User')
    Ok "Added $ClaudeBin to your PATH (new terminals find claude)"
  }
  $env:Path = $ClaudeBin + ';' + [Environment]::GetEnvironmentVariable('Path','Machine') + ';' + [Environment]::GetEnvironmentVariable('Path','User')
}
if (-not (Get-Command claude -ErrorAction SilentlyContinue)) { throw "Claude Code did not install — run: irm https://claude.ai/install.ps1 | iex, then re-run this command" }
Ok "claude $(Invoke-Native { claude --version })"
LogLocal 'stage4' 'ok' 'claude-code'

# ── STAGE 4b — Hook tools: jq + Python 3 (S1314, task d1693cca) ──────────────
# The starter kit's safety hooks are shell scripts that call jq and python3 (Claude Code runs them in Git Bash).
# A clean Windows has neither — `python3` is only the Microsoft Store stub — so the system check found 2 dead hooks.
# Both install per user (no admin prompt). python3 gets a one-line shim in ~\.local\bin, which is ahead of the Store
# stub on PATH (python.org's Windows build ships python.exe only).
Banner 'STAGE 4b — Hook tools' 'jq + Python 3 for the starter kit safety hooks'
Why 'The safety checks that keep Claude from leaking secrets are small scripts;'
Why 'they read JSON with jq and Python. Installed for you only, no admin prompt.'
if ($HasWinget) {
  if (-not (Get-Command jq -ErrorAction SilentlyContinue)) {
    try { Invoke-Retry 3 2 { winget install --id jqlang.jq -e --scope user --accept-source-agreements --accept-package-agreements --silent | Out-Null } } catch { }
  }
  $pyOk = $false
  try { $pyOk = ((Invoke-Native { python --version }) -match '^Python 3') } catch { }
  if (-not $pyOk) {
    try { Invoke-Retry 3 2 { winget install --id Python.Python.3.13 -e --scope user --accept-source-agreements --accept-package-agreements --silent | Out-Null } } catch { }
  }
  $env:Path = $ClaudeBin + ';' + [Environment]::GetEnvironmentVariable('Path','Machine') + ';' + [Environment]::GetEnvironmentVariable('Path','User')
}
New-Item -ItemType Directory -Force -Path $ClaudeBin | Out-Null
$Py3Shim = Join-Path $ClaudeBin 'python3'
if (-not (Test-Path $Py3Shim)) { [IO.File]::WriteAllText($Py3Shim, "#!/bin/sh`nexec python `"`$@`"`n") }
$userPath = [Environment]::GetEnvironmentVariable('Path','User')
if (-not (($userPath -split ';') -contains $ClaudeBin)) { [Environment]::SetEnvironmentVariable('Path', ($ClaudeBin + ';' + $userPath).TrimEnd(';'), 'User') }
$jqV = Invoke-Native { jq --version }; $pyV = Invoke-Native { python --version }
if ($jqV) { Ok "jq $jqV" } else { Warn2 'jq not installed — install it with: winget install jqlang.jq' }
if ("$pyV" -match '^Python 3') { Ok "$pyV (python3 → $Py3Shim)" } else { Warn2 'Python 3 not installed — install it with: winget install Python.Python.3.13' }
LogLocal 'stage4b' 'ok' "jq:$([bool]$jqV) python:$("$pyV" -match '^Python 3')"

# ── STAGE 5 — wikiTaTa repo (optional: self-heal tools) ─────────────────────
# S1253: the MCP is hosted (mcp.wikitata.com) — no local MCP server is cloned or built. The private repo only carries the
# self-heal poller. The clone never prompts (Git Credential Manager used to open a sign-in on a fresh machine) and a
# miss is a warning, as on macOS and Linux.
Banner 'STAGE 5 — wikiTaTa repo (optional)' 'self-heal tools only'
Why 'The wikiTaTa MCP is hosted, so nothing is built here. The repo only carries the'
Why 'self-heal poller; without a GitHub key for it this stage is skipped.'
if (-not (Test-Path (Join-Path $RepoDir '.git'))) {
  New-Item -ItemType Directory -Force -Path (Split-Path $RepoDir) | Out-Null
  $env:GIT_TERMINAL_PROMPT = '0'; $env:GCM_INTERACTIVE = 'never'
  $env:GIT_SSH_COMMAND = 'ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=15'
  Invoke-Native { git clone --depth 1 --quiet git@github.com:wikiTaTa/wikitata.git $RepoDir } | Out-Null
  Remove-Item Env:GIT_SSH_COMMAND -ErrorAction SilentlyContinue
}
if (Test-Path (Join-Path $RepoDir '.git')) { Ok "Repo ready: $RepoDir"; LogLocal 'stage5' 'ok' $RepoDir }
else { Write-Host '  Skipped — repo not cloned (no GitHub key for it yet). wikiTaTa works without it.' -ForegroundColor DarkGray; LogLocal 'stage5' 'skipped' 'no_clone' }

# ── STAGE 6 — Credential storage (DPAPI, never plaintext) ────────────────────
Banner 'STAGE 6 — Credential storage' 'WT_JWT → DPAPI-protected file (CurrentUser scope)'
Why 'Your JWT is encrypted using Windows DPAPI — only your Windows account can'
Why 'decrypt it. Never written to env vars, never logged, never exposed in ps output.'
if ($WT_JWT) {
  New-Item -ItemType Directory -Force -Path $CfgDir | Out-Null
  ProtectToFile $WT_JWT (Join-Path $CfgDir 'wt-jwt.dpapi') ([System.Security.Cryptography.DataProtectionScope]::CurrentUser)
  Ok "JWT stored DPAPI-protected ($CfgDir\wt-jwt.dpapi)"
  LogLocal 'stage6' 'ok' 'dpapi-currentuser'
} else { LogLocal 'stage6' 'skipped' 'no_jwt' }

# ── STAGE 7 — Claude MCP registration ────────────────────────────────────────
# S1216 (task 03860769): the MCP is HOSTED over HTTPS — the same registration wt-connect.sh and onboard-linux.sh make.
Banner 'STAGE 7 — Claude MCP registration' 'claude mcp add --transport http (user scope)'
Why 'Tells Claude Code where the hosted wikiTaTa MCP lives. Sign-in opens in your'
Why 'browser on first launch (/mcp). Nothing runs locally, no secret on disk.'
$WtMcpUrl = 'https://mcp.wikitata.com/mcp'
# S1253 (task 81e3f575, card 9f04ed77 §0): when your Claude account already has the claude.ai wikiTaTa connector, a
# `wikitata` row from `claude mcp add` is the same server twice — skip it. Same rule as wt-connect.sh (macOS / Linux).
$ConnectorRe = '(?m)^claude\.ai [^:]+: https://mcp\.wikitata\.com/mcp'
try {
  $mcpListNow = (Invoke-Native { claude mcp list } | Out-String)
  $cur = (Invoke-Native { claude mcp get wikitata } | Out-String)
  if ($mcpListNow -match $ConnectorRe) {
    Ok 'claude.ai wikiTaTa connector found on your Claude account — skipping claude mcp add (no duplicate)'
    if ($cur -match [regex]::Escape($WtMcpUrl) -and ($mcpListNow -match ($ConnectorRe + '.*Connected'))) {
      Invoke-Native { claude mcp remove wikitata -s user } | Out-Null
      Write-Host '  removed the duplicate user-scope wikitata entry — the connector serves the same tools' -ForegroundColor Yellow
    }
    LogLocal 'stage7' 'ok' 'connector_present'
  } elseif ($cur -match [regex]::Escape($WtMcpUrl)) {
    Ok 'wikiTaTa MCP already registered (HTTPS, user scope) — skipping claude mcp add'
    LogLocal 'stage7' 'ok' 'already_registered'
  } else {
    if ($cur) { Invoke-Native { claude mcp remove wikitata -s user } | Out-Null }
    Invoke-Native { claude mcp add --scope user --transport http wikitata $WtMcpUrl } | Out-Null
    Ok "wikiTaTa MCP registered: $WtMcpUrl (user scope, ~\.claude.json)"
    LogLocal 'stage7' 'ok' 'mcp_registered_http'
  }
} catch { Warn2 "MCP registration failed — run: claude mcp add --scope user --transport http wikitata $WtMcpUrl"; LogLocal 'stage7' 'fail' $_.Exception.Message }

# ── STAGE 7a — wikiTaTa activation exchange (S549) ──────────────────────────
# The CACP coordination token is delivered ONLY via the activate edge fn (the
# anon bootstrap RPC is revoked). The same exchange registers the device
# server-side over a direct DB connection. It runs FIRST (S1314): the client-side RPC below is refused for /setup
# tokens (lobby and tenant JWTs carry no wt_user claim), so it is only the fallback. And it runs before the golden
# seed (S1314): the seed's parity report must carry this seat token — the tokenless call is refused since s1076d step 7.
Banner 'STAGE 7a — wikiTaTa activation' 'CACP coordination token + server-side device registration'
Why 'The CACP token lets Claude sessions on this machine coordinate through the'
Why 'Now Board. It is delivered only by this one authenticated exchange.'
$SelfHealTokenFile = Join-Path $DataDir 'selfheal-token.dpapi'
$SelfHealHash = ''
try {
  New-Item -ItemType Directory -Force -Path $DataDir | Out-Null
  if (-not (Test-Path $SelfHealTokenFile)) {
    $rng = [byte[]]::new(32); [System.Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($rng)
    $tokenPlain = -join ($rng | ForEach-Object { $_.ToString('x2') })
    ProtectToFile $tokenPlain $SelfHealTokenFile ([System.Security.Cryptography.DataProtectionScope]::LocalMachine)
  } else {
    $tokenPlain = [Text.Encoding]::UTF8.GetString([System.Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes($SelfHealTokenFile), $null, 'LocalMachine'))
  }
  $sha = [System.Security.Cryptography.SHA256]::Create()
  $SelfHealHash = -join ($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($tokenPlain)) | ForEach-Object { $_.ToString('x2') })
  Remove-Variable tokenPlain
} catch { LogLocal 'stage7a' 'selfheal_token' $_.Exception.Message }
$SelfHealRegistered = $false
$DeviceId = ''
if ($WT_JWT) {
  try {
    $actBody = @{ mode = 'setup'; jwt = $WT_JWT; username = $WT_USERNAME; selfheal_token_hash = $SelfHealHash; hostname = $env:COMPUTERNAME; platform = 'windows'; device_label = "Windows — $env:COMPUTERNAME" } | ConvertTo-Json
    $act = Invoke-RestMethod -Method Post -Uri 'https://onoujmfhlrhvcqzjniei.supabase.co/functions/v1/activate' -TimeoutSec 25 -ContentType 'application/json; charset=utf-8' -Body $actBody
    if ($act.ok -and $act.cacp_token) {
      ProtectToFile "$($act.cacp_token)" (Join-Path $CfgDir 'wt-cacp.dpapi') ([System.Security.Cryptography.DataProtectionScope]::CurrentUser)
      Ok "CACP token stored DPAPI-protected ($CfgDir\wt-cacp.dpapi)"
      LogLocal 'stage8b' 'cacp_stored' 'dpapi-currentuser'
    } else {
      Warn2 'CACP token not delivered — first Claude session can re-fetch'
      LogLocal 'stage8b' 'cacp_missing' ''
    }
    if ($act.selfheal_registered) { $SelfHealRegistered = $true }
    if ($act.device_registered) {
      $DeviceId = "$($act.device_id)"
      Ok "Device registered via exchange: $DeviceId"
      LogLocal 'stage8b' 'device_registered' $DeviceId
    }
  } catch { Warn2 "Activation exchange failed: $($_.Exception.Message)"; LogLocal 'stage8b' 'fail' $_.Exception.Message }
} else { LogLocal 'stage8b' 'skipped' 'no_jwt' }

# ── STAGE 7b — Golden seed: the ONE seed step every installer runs (S1216, task 03860769) ──
# Next to this script when cloned, otherwise fetched from WT_BASE (an `irm | iex` run has no script directory).
# The seed writes ~/.claude/hooks/.cacp-user, installs + applies the signed bundle twice, exits 0 only at parity.
Banner 'STAGE 7b — Golden seed' 'signed golden bundle → hooks, CLAUDE.md, settings, parity'
$WtBase = if ($env:WT_BASE) { $env:WT_BASE } else { 'https://start.wikitata.com' }
$SeedMjs = Join-Path $RepoDir 'install-golden-bootstrap.mjs'
if (-not (Test-Path $SeedMjs)) {
  $SeedMjs = Join-Path $CfgDir 'install-golden-bootstrap.mjs'
  try { Invoke-RestMethod "$WtBase/install-golden-bootstrap.mjs" -OutFile $SeedMjs } catch { Remove-Item $SeedMjs -ErrorAction SilentlyContinue }
}
if (Test-Path $SeedMjs) {
  $env:WT_ACTOR = $WT_USERNAME; $env:WT_USER = $WT_USERNAME
  Remove-Item Env:WT_SB_KEY -ErrorAction SilentlyContinue; Remove-Item Env:WT_SB_URL -ErrorAction SilentlyContinue
  node $SeedMjs
  if ($LASTEXITCODE -eq 0) { Ok 'Golden bundle installed + applied — status=parity, re-checked every session start'; LogLocal 'stage7b' 'ok' 'parity' }
  else { Warn2 "Golden bundle not in parity yet — finish with: `$env:WT_ACTOR='$WT_USERNAME'; node `"$SeedMjs`""; LogLocal 'stage7b' 'fail' "exit $LASTEXITCODE" }
} else {
  Warn2 "Golden seed unavailable from $WtBase — finish with: irm $WtBase/install-golden-bootstrap.mjs -OutFile seed.mjs; `$env:WT_ACTOR='$WT_USERNAME'; node seed.mjs"
  LogLocal 'stage7b' 'fail' 'seed_missing'
}

# ── STAGE 8 — Device registration ────────────────────────────────────────────
# S1314: the exchange (Stage 7a) is the one registration path, as on Linux. The client-side wt_device_register RPC that
# used to run here is refused for every /setup token (401), so on a brand-new account it only printed a WARN.
Banner 'STAGE 8 — Device registration' 'this machine → Settings → Devices'
Why 'Registers this machine in your wikiTaTa workspace. Lets you see and manage'
Why 'all your connected devices from Settings → Devices.'
if ($DeviceId) { Ok "Device registered: $DeviceId"; LogLocal 'stage8' 'device_registered' 'via-exchange' }
else { Write-Host '  This machine registers with wikiTaTa in your first Claude session (a new account has no workspace entry yet).' -ForegroundColor DarkGray; LogLocal 'stage8' 'device_pending' 'first_session' }

# ── STAGE 9 — Self-heal handshake (card ce413352) ────────────────────────────
Banner 'STAGE 9 — Self-heal handshake' 'token (DPAPI) + config + Scheduled Task poller + first boot-audit'
Why 'When something breaks — MCP loses connection, a token expires, a service'
Why 'restarts — self-heal detects it and fixes it. No manual script required.'
$SelfHealOk = $true
if (-not $DeviceId -or -not (Test-Path (Join-Path $SelfHealDir 'poller.js'))) {
  # Not an issue on a new seat (S1314): it needs the optional repo (Stage 5) and a registered device (first Claude
  # session). Linux says the same in plain words; counting it made every clean run end "DONE with 1 issue(s)".
  Write-Host '  Skipped — self-heal starts once this machine has the wikiTaTa repo and is registered (both optional today).' -ForegroundColor DarkGray
  LogLocal 'stage9' 'skipped' 'prereq'
  $SelfHealOk = $false
}
if ($SelfHealOk) {
  if (-not $SelfHealHash) { Warn2 'Self-heal device token could not be made'; $SelfHealOk = $false }
  else { Ok "Device token ready (DPAPI LocalMachine, $SelfHealTokenFile)" }

  @{ device_id = $DeviceId; supabase_url = $WT_SB_URL; anon_key = $WT_SB_ANON_KEY; poll_seconds = 30; burst_seconds = 5; units = @{}; repos = @($RepoDir); expected_keychain_keys = @() } |
    ConvertTo-Json | Set-Content -Path (Join-Path $DataDir 'selfheal.json')
  Ok "Self-heal config written ($DataDir\selfheal.json)"

  if ($SelfHealRegistered) { Ok 'Token hash registered with wikiTaTa (activation exchange)'; LogLocal 'stage9' 'token_registered' $DeviceId }
  else { Warn2 'Token hash was not registered by the activation exchange — re-run setup from https://my.wikitata.com/setup'; LogLocal 'stage9' 'token_fail' 'exchange'; $SelfHealOk = $false }
}
if ($SelfHealOk) {
  $nodeExe = (Get-Command node).Source
  $pollerPath = Join-Path $SelfHealDir 'poller.js'
  schtasks /Create /F /TN 'wikitata-selfheal' /SC ONLOGON /TR "`"$nodeExe`" `"$pollerPath`"" /RL LIMITED | Out-Null
  schtasks /Run /TN 'wikitata-selfheal' | Out-Null
  Ok 'Self-heal poller Scheduled Task installed + started (at logon)'
  LogLocal 'stage9' 'poller_ok' 'schtasks'
  WtSvcUpsert 'selfheal:poller' $null $pollerPath 'active' 'scheduled-task'
  try {
    Invoke-Native { & $nodeExe (Join-Path $SelfHealDir 'boot-audit.js') --trigger install } | Out-Null
    Ok 'First boot config-audit submitted'
    LogLocal 'stage9' 'audit_ok' 'install'
  } catch { Warn2 'Boot audit failed (poller retries at startup)'; LogLocal 'stage9' 'audit_fail' '' }
}

# ── STAGE 10 — Live validation + MCP verify ──────────────────────────────────
Banner 'STAGE 10 — Live validation' 'node, claude, MCP registration'
Why 'Runs the full stack end-to-end: Node runtime, Claude CLI and the wikiTaTa MCP'
Why 'registration. Catches problems before you open Claude for the first time.'
$v = 0
if ((node -e "console.log('ok')") -eq 'ok') { Ok 'Node runtime: ok' } else { Warn2 'Node runtime check failed'; $v++ }
if (Get-Command claude -ErrorAction SilentlyContinue) { Ok 'Claude CLI: ok' } else { Warn2 'Claude CLI missing'; $v++ }
$mcpList = Invoke-Native { claude mcp list } | Out-String
if ((Invoke-Native { claude mcp get wikitata } | Out-String) -match [regex]::Escape($WtMcpUrl)) { Ok 'wikiTaTa MCP: registered (user scope, HTTPS)' }
elseif ($mcpList -match $ConnectorRe) { Ok 'wikiTaTa MCP: from your claude.ai connector' }
else { Warn2 'wikiTaTa MCP not registered'; $v++ }
LogLocal 'stage10' ($(if ($v -eq 0) { 'validation_pass' } else { 'validation_fail' })) "errors:$v"

# ── STAGE 11 — MCP-Verified Handshake (ONBOARD-M6, task f8c367c2, north-star 8c047748 §5) ──
# Final gate: ask the LIVE MCP server (mcp.wikitata.com) to confirm this exact
# (user, device) pair resolves to a real wikiTaTa account with a usable config,
# and report platform health. The verdict prints HERE, before the terminal is
# done — a hard failure (server unreachable / device unknown / account missing)
# throws so nothing pretends the install worked (stops the irm|iex run without
# killing the window).
Banner 'STAGE 11 — MCP-Verified Handshake' 'Confirming Claude can see your wikiTaTa account — live, end-to-end'
Why 'This is the proof step: the live wikiTaTa MCP server confirms your account,'
Why 'this device, and platform health — end-to-end, before the terminal closes.'

$WT_MCP_BASE = if ($env:WT_MCP_BASE) { $env:WT_MCP_BASE } else { 'https://mcp.wikitata.com' }

$script:VERIFIED_LINE = ''
if (-not $DeviceId) {
  # Not a failure (S1314, same rule as onboard-linux.sh since S1253): a brand-new account has no entity yet, so the
  # exchange cannot register the device; the first Claude session does. Claude, the MCP and the golden bundle were
  # checked above, and the system check below audits the whole seat.
  LogLocal 'stage11' 'verify_pending' 'device_registers_first_session'
  $script:VERIFIED_LINE = '⏳ Device check pending — this machine registers with wikiTaTa in your first Claude session.'
  Write-Host "  $($script:VERIFIED_LINE)" -ForegroundColor Yellow
} else {

$verifyUrl = "$WT_MCP_BASE/health/first-connect?user=$WT_USERNAME&device=$DeviceId"
$verify = $null
Write-Host "  → Contacting $WT_MCP_BASE ..." -ForegroundColor Cyan
for ($vh = 1; $vh -le 3; $vh++) {
  try { $verify = Invoke-RestMethod -Uri $verifyUrl -TimeoutSec 15; break }
  catch {
    # A 4xx verdict (device not recognized) carries its remedy in the JSON
    # body — read it instead of retrying blindly.
    $respBody = $null
    try { $respBody = $_.ErrorDetails.Message | ConvertFrom-Json } catch {}
    if ($respBody -and ($respBody.PSObject.Properties.Name -contains 'ok')) { $verify = $respBody; break }
    if ($vh -lt 3) { Write-Host "  Handshake attempt $vh/3 failed — retrying in 3s..." -ForegroundColor Yellow; Start-Sleep -Seconds 3 }
  }
}

if (-not $verify) {
  LogLocal 'stage11' 'verify_unreachable' $WT_MCP_BASE
  Write-Host '  FAIL: NOT VERIFIED — could not reach the wikiTaTa MCP server after 3 attempts.' -ForegroundColor Red
  Write-Host '  Remedy: check your internet connection, then re-run just the check:' -ForegroundColor Yellow
  Write-Host "    irm `"$verifyUrl`"" -ForegroundColor DarkGray
  Write-Host '  Help: re-run the one-liner from start.wikitata.com/onboard, or contact support' -ForegroundColor Yellow
  throw 'VERIFY failed: MCP server unreachable'
}

if ($verify.ok -eq $true) {
  $pg = if ($verify.PSObject.Properties['probes_green']) { $verify.probes_green } else { $null }
  $pt = if ($verify.PSObject.Properties['probes_total']) { $verify.probes_total } else { $null }
  $probesMsg = if ($null -ne $pg -and $null -ne $pt) { "$pg/$pt health probes green" } else { 'health probes not reported' }
  $script:VERIFIED_LINE = "✅ VERIFIED — Claude can see your wikiTaTa account ($WT_USERNAME): config OK, $probesMsg. Open Claude and say hello."
  Write-Host "  $($script:VERIFIED_LINE)" -ForegroundColor Green
  LogLocal 'stage11' 'verify_pass' "probes:$pg/$pt"
  WtSvcUpsert 'onboard:verified' $null $WT_MCP_BASE 'active' 'first-connect-handshake'
} else {
  $gate   = if ($verify.PSObject.Properties['error'])  { $verify.error }  else { 'unknown_error' }
  $remedy = if ($verify.PSObject.Properties['remedy']) { $verify.remedy } else { 'Re-run the personalized one-liner from start.wikitata.com/onboard' }
  LogLocal 'stage11' 'verify_fail' $gate
  Write-Host "  FAIL: NOT VERIFIED — failed gate: $gate" -ForegroundColor Red
  Write-Host "  Remedy: $remedy" -ForegroundColor Yellow
  Write-Host '  Help: request a new activation link at start.wikitata.com/request-token, or contact support' -ForegroundColor Yellow
  throw "VERIFY failed: $gate"
}
} # end: device-scoped handshake

# ── STAGE 12 — Final report ──────────────────────────────────────────────────
Banner 'COMPLETE' 'wikiTaTa is set up on this Windows machine'
if (($script:Errors + $v) -eq 0) { Write-Host "  PASS — everything installed and verified." -ForegroundColor Green }
else { Write-Host "  DONE with $($script:Errors + $v) issue(s) — see warnings above." -ForegroundColor Yellow }
# Re-print the handshake verdict — this is the line that must survive until the
# user reads it (ONBOARD-M6).
if ($script:VERIFIED_LINE) { Write-Host "  $($script:VERIFIED_LINE)" -ForegroundColor Green }
# THE SYSTEM CHECK (S1253, task 1919887b) — the same one audit as macOS and Linux (wt-seat-verify.mjs): Claude Code,
# Claude Desktop, the wikiTaTa connection, the starter kit, sign-in and every safety check, sent to your wikiTaTa
# account (the Welcome card's "System check" step) and printed as ONE plain page with the closing steps.
$WtVerify = Join-Path $CfgDir 'wt-seat-verify.mjs'
$SystemCheckRan = $false
try {
  Invoke-Retry 3 3 { Invoke-WebRequest -UseBasicParsing -Uri "$WtBase/wt-seat-verify.mjs" -OutFile $WtVerify -TimeoutSec 30 } | Out-Null
  & node $WtVerify --user $WT_USERNAME --submit --wizard --out (Join-Path $CfgDir 'seat-audit-last.json')
  $SystemCheckRan = $true
  LogLocal 'stage12' ($(if ($LASTEXITCODE -eq 0) { 'system_check_pass' } else { 'system_check_fail' })) "exit:$LASTEXITCODE"
} catch {
  Warn2 "Could not run the system check: $($_.Exception.Message)"
  LogLocal 'stage12' 'system_check_fetch_fail' $_.Exception.Message
}
if (-not $SystemCheckRan) {
  Write-Host "`n  Last step:" -ForegroundColor White
  Write-Host '    1. Quit the Claude app completely (right-click its icon by the clock → Quit) and open it again.' -ForegroundColor Yellow
  Write-Host '       (Not using the Claude app? Open a NEW terminal and type: claude)'
  Write-Host '    2. Then say:  Hello. Start session.' -ForegroundColor Cyan
}
Write-Host "  Your workspace: https://my.wikitata.com`n"
WtSvcUpsert 'onboard:status' $null $CfgDir 'active' 'windows_complete'
LogLocal 'final' 'done' "errors:$($script:Errors + $v)"
