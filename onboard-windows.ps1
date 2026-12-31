<#
 onboard-windows.ps1 — wikiTaTa Windows onboarding (card ce413352 / ONBOARD-M5).
 Runs on the PowerShell every Windows 10/11 has (Windows PowerShell 5.1) and on PowerShell 7.
 Invoked per onboard.html:
   $env:WT_USERNAME="you"; $env:WT_JWT="<session jwt>"; irm https://start.wikitata.com/onboard-windows.ps1 | iex
 Mirrors scripts/onboard-linux.sh stages. Logging contract: JSONL to
 $env:APPDATA\wikitata\install.jsonl AND best-effort upsert to user_service_configs.
 Secrets: WT_JWT + the self-heal device token are stored DPAPI-protected; they are
 never echoed and never logged (names/lengths only).
 The wikiTaTa app runs the same steps without a window of its own:
   powershell -NoProfile -ExecutionPolicy Bypass -File onboard-windows.ps1 -Step look|tools|claude|login|connect|hello|remove
 It asks nothing and needs no administrator. Answers are `wt:key=value` lines, the same ones setup.sh gives on a Mac.
#>
param([string]$Step)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # PowerShell 5.1 downloads many times slower while it draws its bar
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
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
# The sign-in is taken out of the environment at once, so no program started here gets it. It stays in this window only: after Ctrl-C
# the same window can go on without a new line.
if ($env:WT_USERNAME) { $WT_USERNAME = $env:WT_USERNAME }
if ($env:WT_JWT) { $WT_JWT = $env:WT_JWT; Remove-Item Env:WT_JWT }
$WtBase = if ($env:WT_BASE) { $env:WT_BASE } else { 'https://start.wikitata.com' }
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

# ══════════════════════════════════════════════════════════════════════════════
# THE STEPS. One copy for the app (-Step) and for this window. Each one looks first and leaves alone what is there. A step that does not
# work calls Stop-Step with one of the app's step-help reasons; nothing after it runs. Everything goes into the person's own folders, so
# Windows asks for no administrator. What was added is noted in %LOCALAPPDATA%\wikitata\added, and `remove` takes out only that.
# ══════════════════════════════════════════════════════════════════════════════
$WtHome  = Join-Path $env:LOCALAPPDATA 'wikitata'
$ToolDir = Join-Path $WtHome 'tools'
$AddedDir = Join-Path $WtHome 'added'
$ClaudeBin = Join-Path $env:USERPROFILE '.local\bin'
$ClaudeDir = Join-Path $env:USERPROFILE '.claude'
$WtMcpUrl = 'https://mcp.wikitata.com/mcp'
$ConnectorRe = '(?m)^claude\.ai [^:]+: https://mcp\.wikitata\.com/mcp'
$SelfHealTokenFile = Join-Path $DataDir 'selfheal-token.dpapi'
$DeviceId = ''; $SelfHealRegistered = $false; $SelfHealHash = ''
$NodeZip = @('https://nodejs.org/dist/v24.24.0/node-v24.24.0-win-x64.zip', '97cde0e6f2bfc44422cdb37ea507ca06f257b8bd70852ee532d44684e46561fc')
$GitExe  = @('https://github.com/git-for-windows/git/releases/download/v2.56.1.windows.2/PortableGit-2.56.1.2-64-bit.7z.exe', '61c3b2828a05e801c8b0f70abfd6df3d8af8c25dfd117d96aadb28f6f326f391')
$JqExe   = @('https://github.com/jqlang/jq/releases/download/jq-1.8.1/jq-windows-amd64.exe', '23cb60a1354eed6bcc8d9b9735e8c7b388cd1fdcb75726b93bc299ef22dd9334')
$PyZip   = @('https://www.python.org/ftp/python/3.13.17/python-3.13.17-embed-amd64.zip', '9e35319bffedab8b36ad44d8f377cb4f1733bcec257a0b6d04d94f01486ddb38')

function Stop-Step([string]$why, [string]$detail = '') { $e = New-Object System.Exception "$detail"; $e.Data['why'] = $why; throw $e }
function Say-App([string]$k, [string]$v) {
  if ($Step) { [Console]::Out.WriteLine("wt:$k=$v"); return }
  if ($k -eq 'ask') {
    $who = if ($v -eq 'claude') { 'Claude' } else { 'wikiTaTa' }
    Write-Host "  → $who waits for you in your browser. Say yes on its page. It may be behind this window." -ForegroundColor Cyan
  }
}
function Add-Mark([string]$name, [string]$text = '') {
  New-Item -ItemType Directory -Force -Path $AddedDir | Out-Null
  $f = Join-Path $AddedDir $name
  if ($text) { if (-not ((Test-Path $f) -and (@(Get-Content $f) -contains $text))) { Add-Content -Path $f -Value $text } }
  elseif (-not (Test-Path $f)) { Set-Content -Path $f -Value (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ') }
}
function Update-Path { $env:Path = $ClaudeBin + ';' + [Environment]::GetEnvironmentVariable('Path','User') + ';' + [Environment]::GetEnvironmentVariable('Path','Machine') }
function Add-UserPath([string]$dir) {
  $p = [Environment]::GetEnvironmentVariable('Path','User')
  if (-not (($p -split ';') -contains $dir)) { [Environment]::SetEnvironmentVariable('Path', $(if ($p) { "$dir;$p" } else { $dir }), 'User'); Add-Mark 'path' $dir }
}
function Get-Checked([string]$url, [string]$file, [string]$sha) {
  for ($i = 1; ; $i++) {
    try { Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $file -TimeoutSec 900; break }
    catch {
      $code = 0; try { $code = [int]$_.Exception.Response.StatusCode } catch { }
      if ($_.Exception.Message -match 'space on the disk') { Stop-Step 'space' $url }
      if ($i -ge 3) { Stop-Step $(if ($code) { 'server' } else { 'offline' }) "$url $code" }
      Start-Sleep -Seconds (2 * $i)
    }
  }
  if ($sha -and (Get-FileHash -Algorithm SHA256 -Path $file).Hash -ne $sha) { Remove-Item $file -Force; Stop-Step 'changed' "checksum $url" }
}
function Use-Temp([scriptblock]$body) {
  $t = Join-Path ([IO.Path]::GetTempPath()) ('wt-' + [guid]::NewGuid().ToString('N'))
  New-Item -ItemType Directory -Path $t | Out-Null
  try { & $body $t } finally { Remove-Item $t -Recurse -Force -ErrorAction SilentlyContinue }
}
# Unpacked beside its place first, so a stop half way never leaves half a tool there.
function Set-Tool([string]$name, [scriptblock]$unpack) {
  $to = Join-Path $ToolDir $name; $new = "$to.new"
  Remove-Item $new -Recurse -Force -ErrorAction SilentlyContinue
  New-Item -ItemType Directory -Force -Path $new | Out-Null
  & $unpack $new
  Remove-Item $to -Recurse -Force -ErrorAction SilentlyContinue
  Move-Item $new $to
  Add-Mark $name
}
$Tar = Join-Path $env:SystemRoot 'System32\tar.exe'
function Test-App([string]$name) { $c = Get-Command $name -ErrorAction SilentlyContinue | Select-Object -First 1; [bool]($c -and $c.CommandType -eq 'Application') }
function Test-NodeOk { (Test-App 'node') -and ("$(Invoke-Native { node -p 'process.versions.node' })" -match '^(\d+)' -and [int]$Matches[1] -ge 20) }
function Test-PyOk { ("$(Invoke-Native { python --version })" -match '^Python 3') -or (Test-Path (Join-Path $ToolDir 'python\python.exe')) }
function Test-ClaudeOk { (Test-App 'claude') -and ("$(Invoke-Native { claude --version })" -match '^\d') }
function Test-SignedIn { "$(Invoke-Native { claude auth status } | Out-String)" -match '"loggedIn":\s*true' }
function Test-Seat { Test-Path (Join-Path $CfgDir 'wt-cacp.dpapi') }

function Step-look {
  Say-App 'git' $(if (Test-App 'git') { 'yes' } else { 'no' })
  Say-App 'node' $(if (Test-NodeOk) { 'yes' } else { 'no' })
  $c = Test-ClaudeOk
  Say-App 'claude' $(if ($c) { "$(Invoke-Native { claude --version })".Split(' ')[0] } else { 'no' })
  Say-App 'login' $(if ($c -and (Test-SignedIn)) { 'yes' } else { 'no' })
  $user = Join-Path $ClaudeDir 'hooks\.cacp-user'; $set = Join-Path $ClaudeDir 'settings.json'
  Say-App 'rules' $(if ((Test-Path (Join-Path $ClaudeDir 'CLAUDE.md')) -and (Test-Path $user) -and (Test-Path $set) -and (Select-String -Quiet -SimpleMatch 'wt-golden-bootstrap' $set)) { 'yes' } else { 'no' })
  Say-App 'user' $(if (Test-Path $user) { "$(Get-Content $user -TotalCount 1)" } else { '' })
  Get-ChildItem $AddedDir -File -ErrorAction SilentlyContinue | ForEach-Object { Say-App "added.$($_.Name)" (@(Get-Content $_.FullName) -join '|') }
}
function Step-tools {
  New-Item -ItemType Directory -Force -Path $ToolDir, $ClaudeBin | Out-Null
  Add-UserPath $ClaudeBin
  Use-Temp { param($t)
    if (-not (Test-App 'git')) {
      Get-Checked $GitExe[0] "$t\git.exe" $GitExe[1]
      Set-Tool 'git' { param($d) $x = Start-Process -FilePath "$t\git.exe" -ArgumentList '-y', "-o`"$d`"" -WindowStyle Hidden -Wait -PassThru; if ($x.ExitCode -ne 0 -or -not (Test-Path "$d\cmd\git.exe")) { Stop-Step 'space' "git $($x.ExitCode)" } }
      Add-UserPath (Join-Path $ToolDir 'git\cmd')
    }
    if (-not (Test-NodeOk)) {
      Get-Checked $NodeZip[0] "$t\node.zip" $NodeZip[1]
      Set-Tool 'node' { param($d) & $Tar -xf "$t\node.zip" -C $d --strip-components 1; if ($LASTEXITCODE -ne 0) { Stop-Step 'space' 'node' } }
      Add-UserPath (Join-Path $ToolDir 'node')
    }
    if (-not (Test-App 'jq')) {
      Get-Checked $JqExe[0] "$t\jq.exe" $JqExe[1]; Copy-Item "$t\jq.exe" (Join-Path $ClaudeBin 'jq.exe') -Force; Add-Mark 'jq'
    }
    if (-not (Test-PyOk)) {
      Get-Checked $PyZip[0] "$t\py.zip" $PyZip[1]
      Set-Tool 'python' { param($d) & $Tar -xf "$t\py.zip" -C $d; if ($LASTEXITCODE -ne 0) { Stop-Step 'space' 'python' } }
    }
  }
  # The safety checks are shell scripts that call `python3` (Claude Code runs them in Git Bash); Windows has it under no such name.
  $shim = Join-Path $ClaudeBin 'python3'; $own = Join-Path $ToolDir 'python\python.exe'
  if (-not (Test-Path $shim)) {
    $run = if (Test-Path $own) { '"' + $own.Replace('\', '/') + '"' } else { 'python' }
    [IO.File]::WriteAllText($shim, "#!/bin/sh`nexec $run `"`$@`"`n"); Add-Mark 'python3'
  }
  Update-Path
  if (-not (Test-App 'git')) { Stop-Step 'unknown' 'git does not start' }
  if (-not (Test-NodeOk)) { Stop-Step 'unknown' 'node does not start' }
}
function Step-claude {
  if (-not (Test-ClaudeOk)) {
    Use-Temp { param($t)
      Get-Checked 'https://claude.ai/install.ps1' "$t\install.ps1" ''
      # In its own PowerShell: their script ends with `exit`, which would end this one too.
      & powershell -NoProfile -ExecutionPolicy Bypass -File "$t\install.ps1" | Out-Host
      if ($LASTEXITCODE -ne 0) { Get-Checked 'https://downloads.claude.ai/claude-code-releases/latest' "$t\latest" ''; Stop-Step 'unknown' "Anthropic's installer $LASTEXITCODE" }
    }
    Add-Mark 'claude'; Add-UserPath $ClaudeBin; Update-Path
    # Anthropic's own signature, or it is not used.
    $sig = Get-AuthenticodeSignature (Join-Path $ClaudeBin 'claude.exe')
    if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'O="?Anthropic') { Stop-Step 'refused' "signature $($sig.Status)" }
    if (-not (Test-ClaudeOk)) { Stop-Step 'unknown' 'claude does not start' }
  }
  Say-App 'claude' "$(Invoke-Native { claude --version })".Split(' ')[0]
}
# Claude Code on Windows says "Opening browser" and starts nothing (2.1.358, Dec 30 2026), so it is told which program that is: the person's own
# default browser. Not explorer.exe: it cuts an address after 259 characters, and this one has 500.
function Set-Browser {
  if ($env:BROWSER) { return }
  $id = (Get-ItemProperty 'HKCU:\SOFTWARE\Microsoft\Windows\Shell\Associations\UrlAssociations\https\UserChoice' -ErrorAction SilentlyContinue).ProgId
  $run = "$((Get-ItemProperty "Registry::HKEY_CLASSES_ROOT\$id\shell\open\command" -ErrorAction SilentlyContinue).'(default)')"
  $exe = if ($id -and $run -match '^\s*"([^"]+\.exe)"|^\s*(\S+\.exe)') { "$($Matches[1])$($Matches[2])" }
  if (-not $exe -or -not (Test-Path $exe)) { $exe = "$((Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\msedge.exe' -ErrorAction SilentlyContinue).'(default)')" }
  if ($exe -and (Test-Path $exe)) { $env:BROWSER = $exe }
}
function Step-login {
  if (-not (Test-ClaudeOk)) { Stop-Step 'unknown' 'no claude' }
  if (Test-SignedIn) { return }
  Say-App 'ask' 'claude'
  Set-Browser
  if ($Step) { $null | & claude auth login --claudeai | Out-Host }
  else {
    # After Decline, Claude tells the waiting computer nothing. So the person can always open the page again from here.
    do {
      Write-Host "  Pressed Decline, or closed the page? Press Enter here: the page opens again."
      $i = New-Object System.Diagnostics.ProcessStartInfo (Get-Command claude).Source, 'auth login --claudeai'
      $i.UseShellExecute = $false; $i.RedirectStandardInput = $true; $i.RedirectStandardOutput = $true
      $again = $false; $c = [System.Diagnostics.Process]::Start($i); $c.StandardInput.Close(); $null = $c.StandardOutput.ReadToEndAsync()
      try {
        while (-not $c.HasExited -and -not $again) {
          Start-Sleep -Milliseconds 200
          while ([Console]::KeyAvailable) { if ([Console]::ReadKey($true).Key -eq 'Enter') { $again = $true } }
        }
      } finally { if (-not $c.HasExited) { $c.Kill(); $c.WaitForExit() } }   # Ctrl-C too: no sign-in is left waiting
    } while ($again)
  }
  if (-not (Test-SignedIn)) { Stop-Step 'cancelled' 'not signed in to Claude' }
}
# The one exchange that signs this computer in to wikiTaTa: the seat token (DPAPI, this Windows user only) and the device.
function Enter-Seat {
  try {
    New-Item -ItemType Directory -Force -Path $DataDir, $CfgDir | Out-Null
    if (-not (Test-Path $SelfHealTokenFile)) {
      $rng = [byte[]]::new(32); [System.Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($rng)
      $plain = -join ($rng | ForEach-Object { $_.ToString('x2') })
      ProtectToFile $plain $SelfHealTokenFile ([System.Security.Cryptography.DataProtectionScope]::LocalMachine)
    } else { $plain = [Text.Encoding]::UTF8.GetString([System.Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes($SelfHealTokenFile), $null, 'LocalMachine')) }
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $script:SelfHealHash = -join ($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($plain)) | ForEach-Object { $_.ToString('x2') })
    $plain = $null
  } catch { LogLocal 'connect' 'selfheal_token' $_.Exception.Message }
  $body = @{ mode = 'setup'; jwt = $WT_JWT; username = $WT_USERNAME; selfheal_token_hash = $script:SelfHealHash; hostname = $env:COMPUTERNAME; platform = 'windows'; device_label = "Windows — $env:COMPUTERNAME" } | ConvertTo-Json
  $at = if ($env:WT_ACTIVATE_URL) { $env:WT_ACTIVATE_URL } else { 'https://onoujmfhlrhvcqzjniei.supabase.co/functions/v1/activate' }
  try { $act = Invoke-RestMethod -Method Post -Uri $at -TimeoutSec 25 -ContentType 'application/json; charset=utf-8' -Body ([Text.Encoding]::UTF8.GetBytes($body)) }
  catch {
    $code = 0; try { $code = [int]$_.Exception.Response.StatusCode } catch { }
    Stop-Step $(if ($code -in 401, 403) { 'signed-out' } elseif ($code) { 'server' } else { 'offline' }) "sign-in $code"
  }
  if (-not ($act.ok -and "$($act.cacp_token)" -match '^[0-9a-f]{32,128}$')) { Stop-Step 'server' 'seat sign-in' }
  ProtectToFile "$($act.cacp_token)" (Join-Path $CfgDir 'wt-cacp.dpapi') ([System.Security.Cryptography.DataProtectionScope]::CurrentUser)
  if ($act.selfheal_registered) { $script:SelfHealRegistered = $true; Say-App 'selfheal' 'yes' }
  if ($act.device_registered) { $script:DeviceId = "$($act.device_id)"; Say-App 'device' $script:DeviceId }
  LogLocal 'connect' 'seat' "device:$($script:DeviceId)"
}
function Step-connect {
  if ("$WT_USERNAME" -notmatch '^[a-z0-9.@_+-]+$' -or "$WT_JWT" -notmatch '^[A-Za-z0-9._-]*$') { Stop-Step 'signed-out' 'no sign-in' }
  if (-not (Test-SignedIn)) { Stop-Step 'signed-out' 'claude' }   # first: the connection below is looked for in that Claude account
  # What is here now, written down once before the first change, so that `remove` can bring it back.
  $out = Join-Path $WtHome 'take-out.mjs'
  Get-Checked "$WtBase/wt-take-out.mjs" $out ''
  & node $out before | Out-Host
  if ($LASTEXITCODE -ne 0) { Stop-Step 'space' 'the list of what was here' }
  if ($WT_JWT) { Enter-Seat } elseif (-not (Test-Seat)) { Stop-Step 'signed-out' 'no sign-in' }
  Add-Mark 'rules'
  # One wikiTaTa per computer (S1253): the account's own connector, else our entry. Same rule as wt-connect.sh.
  $list = Invoke-Native { claude mcp list } | Out-String; $cur = Invoke-Native { claude mcp get wikitata } | Out-String
  if ($list -match $ConnectorRe) {
    if ($cur -match [regex]::Escape($WtMcpUrl) -and $list -match ($ConnectorRe + '.*Connected')) { Invoke-Native { claude mcp remove wikitata -s user } | Out-Null }
  } elseif ($cur -notmatch [regex]::Escape($WtMcpUrl)) {
    if ($cur.Trim()) { Invoke-Native { claude mcp remove wikitata -s user } | Out-Null }
    Invoke-Native { claude mcp add --scope user --transport http wikitata $WtMcpUrl } | Out-Null
    if ($LASTEXITCODE -ne 0) { Stop-Step 'unknown' 'claude mcp add' }
  }
  # The one seed every installer runs (S1216, task 03860769): rules, checks and settings, signed; it ends with 0 only when all is in place.
  Use-Temp { param($t)
    Get-Checked "$WtBase/install-golden-bootstrap.mjs" "$t\seed.mjs" ''
    $env:WT_ACTOR = $WT_USERNAME; $env:WT_USER = $WT_USERNAME
    Remove-Item Env:WT_SB_KEY, Env:WT_SB_URL -ErrorAction SilentlyContinue
    & node "$t\seed.mjs" | Out-Host
    if ($LASTEXITCODE -ne 0) { Stop-Step 'unknown' "seed $LASTEXITCODE" }
  }
  if ((Invoke-Native { claude mcp list } | Out-String) -notmatch 'https://mcp\.wikitata\.com/mcp.*Connected') {
    Say-App 'ask' 'wikitata'
    Set-Browser
    $null | & claude mcp login wikitata | Out-Host
    if ($LASTEXITCODE -ne 0) { Stop-Step 'cancelled' 'wikiTaTa sign-in for Claude Code' }
  }
}
function Step-hello {
  $con = if ((Invoke-Native { claude mcp list } | Out-String) -match '(?m)^claude\.ai ([^:]+): https://mcp\.wikitata\.com/mcp') { 'claude_ai_' + ($Matches[1] -replace '[^A-Za-z0-9_-]', '_') } else { 'wikitata' }
  Push-Location $env:USERPROFILE
  try { $lines = @($null | & claude -p 'Hello. Please start wikiTaTa, and wait for it if it is still connecting. Then greet me in two or three short, friendly sentences: that Claude and wikiTaTa work together on this computer now, and one thing I could ask you first. I just set this up and cannot answer here, so ask me nothing, run no further checks, and leave out everything technical.' --output-format stream-json --verbose --allowedTools "mcp__${con}__wt_session_start"); $rc = $LASTEXITCODE } finally { Pop-Location }
  if ($rc -ne 0) { Stop-Step 'unknown' "claude -p $rc" }
  $ids = @(); $back = $false; $text = ''
  foreach ($l in $lines) {
    try { $m = $l | ConvertFrom-Json } catch { continue }
    foreach ($c in @($m.message.content)) {
      if ($c.type -eq 'tool_use' -and $c.name -match 'wt_session_start$') { $ids += $c.id }
      if ($c.type -eq 'tool_result' -and $ids -contains $c.tool_use_id -and -not $c.is_error) { $back = $true }
    }
    if ($m.type -eq 'result' -and -not $m.is_error) { $text = "$($m.result)" }
  }
  if (-not $back -or -not $text) { Stop-Step 'unknown' 'no answer through wikiTaTa' }
  Say-App 'hello' ([Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($text)))
}
function Step-remove {
  if (-not (Test-Path $AddedDir)) { return }
  $has = { param($n) Test-Path (Join-Path $AddedDir $n) }
  if ((& $has 'rules') -or (Test-Path (Join-Path $WtHome 'before'))) {
    $out = Join-Path $WtHome 'take-out.mjs'
    # the newest one; without a connection the one from the set-up
    $new = Join-Path $WtHome 'take-out-new.mjs'   # node --check wants the ending
    try { Invoke-WebRequest "$WtBase/wt-take-out.mjs" -OutFile $new -UseBasicParsing -TimeoutSec 20; & node --check $new; if ($LASTEXITCODE -eq 0) { Move-Item $new $out -Force } } catch { }
    Remove-Item $new -Force -ErrorAction SilentlyContinue
    if (-not (Test-Path $out)) { Stop-Step 'offline' 'wt-take-out.mjs' }
    $said = @(& node $out out); $rc = $LASTEXITCODE
    $val = { param($k) "$(@($said | Where-Object { $_ -like "wt:$k=*" } | Select-Object -Last 1) -replace "^wt:$k=", '')" }
    if ($rc -ne 0) { $why = & $val 'why'; Stop-Step $(if ($why) { $why } else { 'unknown' }) (& $val 'detail') }
    foreach ($l in $said) { if ($l -match '^wt:(kept|copies|unsent)=(.*)$') { Say-App $Matches[1] $Matches[2] } }
    Remove-Item $out -Force -ErrorAction SilentlyContinue
  }
  foreach ($n in 'git', 'node', 'python') { if (& $has $n) { Remove-Item (Join-Path $ToolDir $n) -Recurse -Force; Remove-Item (Join-Path $AddedDir $n) } }
  if (& $has 'jq') { Remove-Item (Join-Path $ClaudeBin 'jq.exe') -Force -ErrorAction SilentlyContinue; Remove-Item (Join-Path $AddedDir 'jq') }
  if (& $has 'python3') { Remove-Item (Join-Path $ClaudeBin 'python3') -Force -ErrorAction SilentlyContinue; Remove-Item (Join-Path $AddedDir 'python3') }
  if (& $has 'claude') { Remove-Item (Join-Path $ClaudeBin 'claude.exe'), (Join-Path $env:USERPROFILE '.local\share\claude') -Recurse -Force -ErrorAction SilentlyContinue; Remove-Item (Join-Path $AddedDir 'claude') }
  if (& $has 'path') {
    $ours = @(Get-Content (Join-Path $AddedDir 'path'))
    [Environment]::SetEnvironmentVariable('Path', ((([Environment]::GetEnvironmentVariable('Path','User')) -split ';' | Where-Object { $ours -notcontains $_ }) -join ';'), 'User')
    Remove-Item (Join-Path $AddedDir 'path')
  }
  Remove-Item $ToolDir, $AddedDir -Recurse -Force -ErrorAction SilentlyContinue
}
# Runs one step to its end: @{ ok; why; detail }.
function Invoke-Step([string]$name) {
  Update-Path
  LogLocal $name 'start'
  try { & "Step-$name" | Out-Host; LogLocal $name 'ok'; return @{ ok = $true } }
  catch {
    $x = $_.Exception; $why = $x.Data['why']
    if (-not $why) { $why = if ($x -is [UnauthorizedAccessException]) { 'permission' } elseif ($x.Message -match 'space on the disk') { 'space' } else { 'unknown' } }
    LogLocal $name $why $x.Message
    return @{ ok = $false; why = $why; detail = $x.Message }
  }
}

if ($Step) {
  if ($Step -notin 'look', 'tools', 'claude', 'login', 'connect', 'hello', 'remove') { Say-App 'why' 'unknown'; Say-App 'detail' "no step $Step"; Say-App 'state' 'failed'; exit 1 }
  if ($Step -eq 'connect') { $WT_JWT = "$([Console]::In.ReadLine())"; $WT_USERNAME = "$([Console]::In.ReadLine())" }   # standard input: never argv, never the environment
  $done = Invoke-Step $Step
  if ($done.ok) { Say-App 'state' 'ok'; exit 0 }
  Say-App 'why' $done.why; Say-App 'detail' ("$($done.detail)" -replace '\s+', ' ')
  if ($done.why -eq 'cancelled') { Say-App 'state' 'cancelled'; exit 3 }
  Say-App 'state' 'failed'; exit 1
}

# ══════════════════════════════════════════════════════════════════════════════
# THIS WINDOW: the quiet second way. The same steps, one after the other. A step that did not work stops the set-up, says why, and is
# tried again in the SAME run, because a setup code works once (task 6ba010b2). The words are those of wt-again.sh.
# ══════════════════════════════════════════════════════════════════════════════
$Why = @{
  cancelled = 'It was cancelled.'; offline = 'The internet could not be reached. Check the connection.'
  server = 'The server did not answer as it should. Wait a minute.'; changed = 'The download did not arrive complete, so it was not used.'
  refused = 'The download did not pass the safety checks, so it was not used.'; space = 'There is not enough free space on this computer. Free some space first.'
  permission = 'This computer did not let the installer make the change.'; unknown = 'The reason is not known yet.'
}
$script:Ticket = $null
function Send-Help([string]$title, $r, [int]$tries) {
  $sys = "Windows $([Environment]::OSVersion.Version)"
  Write-Host "`n  This is all that is sent. No password or key is in it.`n    Step: $title`n    Reason: $($Why[$r.why])`n    Error: $($r.detail)`n    Tries: $tries`n    System: $sys"
  $mail = "$(Read-Host '  Your mail address for the answer (leave empty to send nothing)')" -replace '[^A-Za-z0-9._%+@-]', ''
  if (-not $mail) { Write-Host '  Nothing was sent.'; return }
  $f = Join-Path $CfgDir 'help-device'; if (-not (Test-Path $f)) { Set-Content -Path $f -Value ([guid]::NewGuid().ToString('N')) }
  $body = @{ flow = 'add-computer'; step = $title; outcome = $(if ($r.why -eq 'cancelled') { 'cancelled' } else { 'failed' }); code = $r.why; detail = "$($r.detail)"; tries = $tries; system = $sys; email = $mail; device = "$(Get-Content $f -TotalCount 1)" } | ConvertTo-Json
  $origin = if ($env:WT_ORIGIN) { $env:WT_ORIGIN } else { 'https://my.wikitata.com' }
  try {
    $a = Invoke-RestMethod -Method Post -Uri "$origin/i/help" -TimeoutSec 20 -ContentType 'application/json; charset=utf-8' -Body ([Text.Encoding]::UTF8.GetBytes($body))
    if (-not $a.ticket) { throw 'no ticket' }
    $script:Ticket = $a.ticket; Write-Host "  Support has it. Your ticket number is $($a.ticket). The answer comes by mail to $mail."
  } catch { Write-Host '  It could not be sent. Please write to support@wikitata.com.' }
}
function Run-Step([string]$name, [string]$title, [string]$no) {
  Write-Host "`n  $no  $title" -ForegroundColor White
  for ($tries = 1; ; $tries++) {
    $r = Invoke-Step $name
    if ($r.ok) { Ok 'Done'; return }
    Write-Host "  Not done: $title" -ForegroundColor Red
    if ($r.why -eq 'signed-out') {
      Write-Host "  The sign-in of this run is no longer valid. What is done stays done.`n  Open https://my.wikitata.com/setup and run the new line there. It goes on from this step."; throw 'wikiTaTa set-up stopped: signed out'
    }
    Write-Host "  $($Why[$r.why])"
    while ($true) {
      if ($tries -ge 3 -and -not $script:Ticket) { Write-Host "`n  Contact wikiTaTa support?" }
      $k = "$(Read-Host '  Press Enter to try again, s to contact support, q to stop')"
      if ($k -eq 's') { Send-Help $title $r $tries; continue }
      if ($k -eq 'q') { Write-Host "`n  Stopped at: $title. What is done stays done.`n  To go on later: open https://my.wikitata.com/setup and run the line there. It goes on from this step."; throw 'wikiTaTa set-up stopped' }
      break
    }
  }
}
if (-not $WT_USERNAME) { Start-Process 'https://my.wikitata.com/setup'; Write-Host '  Opening the wikiTaTa setup page in your browser. Sign in there; it gives you the line to run here.'; return }
Write-Host @"

  Set up this computer for Claude Code

  wikiTaTa does these things, in this order:
    1. Git, and three small helpers (Node, Python, jq)
    2. Claude Code, from Anthropic
    3. Sign in to Claude, in your browser
    4. wikiTaTa's rules and checks, and the connection to your wikiTaTa

  What is already on this computer is left as it is. Windows asks for no administrator.
  What was added is noted in $AddedDir

"@
if ("$(Read-Host '  Press Enter to begin, q to stop')" -eq 'q') { Write-Host '  Nothing was changed.'; return }
Run-Step 'tools'   'Git, Node, Python and jq' '1 of 4'
Run-Step 'claude'  'Claude Code' '2 of 4'
Run-Step 'login'   'Sign in to Claude' '3 of 4'
Run-Step 'connect' 'wikiTaTa in Claude Code' '4 of 4'

# ── FOR DEVELOPERS OF WIKITATA ITSELF: nothing later depends on it ────────────
if ("$(Read-Host '  Do you work on wikiTaTa itself? Then add the developer tools (our repo, Chrome, the app, the browser helper, self-heal) [y/N]')" -match '^(y|yes)$') {
$HasWinget = Test-App 'winget'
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

} # developers

# ── The last check, with the live server ──────────────────────────────────────
$script:VERIFIED_LINE = ''
function Step-verify {
$WT_MCP_BASE = if ($env:WT_MCP_BASE) { $env:WT_MCP_BASE } else { 'https://mcp.wikitata.com' }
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
  Stop-Step 'offline' $WT_MCP_BASE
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
  Write-Host "  $remedy" -ForegroundColor Yellow
  Stop-Step 'server' $gate
}
} # end: device-scoped handshake
}
Run-Step 'verify' 'The last check with wikiTaTa' 'And'

# ── STAGE 12 — Final report ──────────────────────────────────────────────────
Banner 'COMPLETE' 'wikiTaTa is set up on this Windows machine'
if ($script:Errors -eq 0) { Write-Host "  PASS — everything installed and verified." -ForegroundColor Green }
else { Write-Host "  DONE with $$script:Errors issue(s) — see warnings above." -ForegroundColor Yellow }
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
LogLocal 'final' 'done' "errors:$$script:Errors"
