<#
 browser-helper.ps1 — install or update the wikiTaTa Chrome extension ("wikiTaTa → App") on Windows.
 The Windows twin of browser-helper.sh (macOS + Linux): same release source, same one fixed folder, same walk-through,
 same result codes. onboard-windows.ps1 runs it (stage 1d); it also runs on its own:
   irm https://start.wikitata.com/browser-helper.ps1 | iex
 What it does:
   1. Finds Google Chrome. No Chrome → nothing to do.
   2. Downloads the latest public release of the helper (github.com/wikiTaTa/wikitata-browser-extension) into ONE fixed
      folder, %LOCALAPPDATA%\wikiTaTa\browser-helper, so the extension keeps the same id across updates.
   3. If no Chrome profile has that folder loaded, brings Chrome to the front and walks the person through
      chrome://extensions → Developer mode → Load unpacked, then checks the profile files until Chrome records it.
 Result ($WtHelperRc): 0 loaded (or nothing to do), 3 skipped by the person, 4 not loaded after the walk-through, 1 error.
 Settings ($env): WT_HELPER_PROFILE_ROOT=<Chrome User Data folder>; WT_HELPER_YES=1 (a parent installer already asked);
   WT_HELPER_NO_WALK=1 (files only, for test beds); WT_HELPER_TAG=vX.Y.Z (pin a release).
 It never calls exit: under `irm | iex` that would close the person's PowerShell window.
#>
function Invoke-WtBrowserHelper {
  $ErrorActionPreference = 'Stop'
  $Repo = 'wikiTaTa/wikitata-browser-extension'
  $ExtName = 'wikiTaTa → App'
  function HOk([string]$m)   { Write-Host "  OK: $m" -ForegroundColor Green }
  function HWarn([string]$m) { Write-Host "  WARN: $m" -ForegroundColor Yellow }
  function HInfo([string]$m) { Write-Host "  -> $m" -ForegroundColor Cyan }
  function HDim([string]$m)  { Write-Host "  $m" -ForegroundColor DarkGray }

  # ── 1. Chrome + profile folder ──────────────────────────────────────────────
  $chromePaths = @("$env:ProgramFiles\Google\Chrome\Application\chrome.exe", "${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe", "$env:LOCALAPPDATA\Google\Chrome\Application\chrome.exe")
  $chrome = $chromePaths | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
  if (-not $chrome) { HInfo 'No Chrome found — the browser helper is a Chrome extension, so there is nothing to install here.'; return 0 }
  $profileRoot = if ($env:WT_HELPER_PROFILE_ROOT) { $env:WT_HELPER_PROFILE_ROOT } else { Join-Path $env:LOCALAPPDATA 'Google\Chrome\User Data' }
  $helperDir = Join-Path $env:LOCALAPPDATA 'wikiTaTa\browser-helper'

  # Chrome records an unpacked extension's folder in the profile's (Secure) Preferences JSON, backslashes escaped.
  # Windows folder names ignore case, so the match does too.
  $needle = '"' + ($helperDir -replace '\\', '\\') + '"'
  function HelperLoaded {
    if (-not (Test-Path $profileRoot)) { return $false }
    foreach ($p in Get-ChildItem -Path $profileRoot -Directory -ErrorAction SilentlyContinue) {
      foreach ($n in 'Secure Preferences', 'Preferences') {
        $f = Join-Path $p.FullName $n
        if ((Test-Path $f) -and ((Get-Content -Raw -LiteralPath $f -ErrorAction SilentlyContinue) -like "*$needle*")) { return $true }
      }
    }
    return $false
  }
  function InstalledVersion {
    $m = Join-Path $helperDir 'manifest.json'
    if (Test-Path $m) { try { return (Get-Content -Raw $m | ConvertFrom-Json).version } catch { } }
    return ''
  }

  # ── 2. Latest release → the fixed folder ────────────────────────────────────
  $tag = $env:WT_HELPER_TAG
  if (-not $tag) {
    # The /releases/latest redirect names the tag; no API call, so no API rate limit.
    try {
      $req = [System.Net.HttpWebRequest]::Create("https://github.com/$Repo/releases/latest")
      $req.AllowAutoRedirect = $false; $req.Timeout = 20000; $req.UserAgent = 'wikitata-browser-helper'
      $res = $req.GetResponse(); $loc = $res.Headers['Location']; $res.Close()
      if ($loc -match '/releases/tag/(v[0-9][0-9A-Za-z.-]*)$') { $tag = $Matches[1] }
    } catch { }
  }
  $have = InstalledVersion
  $want = if ($tag) { $tag.TrimStart('v') } else { '' }
  $loaded = HelperLoaded
  if ($loaded -and ((-not $want) -or ($have -eq $want))) { HOk "wikiTaTa browser helper is installed in Chrome — $(if ($have) { $have } else { 'version unknown' })"; return 0 }

  if ((-not $loaded) -and ($env:WT_HELPER_YES -ne '1')) {
    HDim 'The helper opens wikiTaTa links in the wikiTaTa app (or in one wikiTaTa tab instead of many),'
    HDim 'and keeps a tab alive while a long job runs on it. About 1 MB, from wikiTaTa''s public GitHub.'
    $yn = Read-Host '  Add the wikiTaTa browser helper to Chrome? [y/N]'
    if ($yn -notmatch '^(y|yes)$') { HInfo 'Skipped — run this any time: irm https://start.wikitata.com/browser-helper.ps1 | iex'; return 3 }
  }

  if (-not $tag) {
    if (Test-Path (Join-Path $helperDir 'manifest.json')) { HWarn "Couldn't reach GitHub for the latest helper — keeping the copy you have ($have)." }
    else { HWarn "Couldn't reach GitHub to download the helper — check the connection and run this again."; return 1 }
  } elseif ($have -ne $want) {
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("wt-helper-" + [guid]::NewGuid().ToString('N'))
    try {
      New-Item -ItemType Directory -Path $tmp | Out-Null
      HInfo "Downloading the browser helper $tag..."
      try { Invoke-WebRequest -UseBasicParsing -TimeoutSec 120 -Uri "https://codeload.github.com/$Repo/zip/refs/tags/$tag" -OutFile (Join-Path $tmp 'helper.zip') }
      catch { HWarn 'The helper download failed — run this again in a minute.'; return 1 }
      try { Expand-Archive -Path (Join-Path $tmp 'helper.zip') -DestinationPath (Join-Path $tmp 'x') -Force } catch { HWarn 'The helper download was damaged.'; return 1 }
      $man = Get-ChildItem -Path (Join-Path $tmp 'x') -Filter manifest.json -Recurse -Depth 1 -ErrorAction SilentlyContinue | Select-Object -First 1
      if (-not $man -or ((Get-Content -Raw $man.FullName) -notlike "*`"name`": `"$ExtName`"*")) { HWarn 'The download is not the wikiTaTa helper — nothing was changed.'; return 1 }
      # Replace the files in place, keeping the folder itself: Chrome ties the extension's id to this path.
      New-Item -ItemType Directory -Force -Path $helperDir | Out-Null
      Get-ChildItem -Path $helperDir -Force | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
      Copy-Item -Path (Join-Path $man.DirectoryName '*') -Destination $helperDir -Recurse -Force
      HOk "Browser helper $tag saved to $helperDir"
    } finally { Remove-Item -Recurse -Force -LiteralPath $tmp -ErrorAction SilentlyContinue }
  }

  if ($loaded) { HOk "Chrome already uses this folder — open the helper's menu in Chrome and click Reload to switch to $(InstalledVersion)."; return 0 }
  if ($env:WT_HELPER_NO_WALK -eq '1') { HInfo 'Files installed; Chrome step skipped (WT_HELPER_NO_WALK=1).'; return 0 }

  # ── 3. Walk the person through Load unpacked ────────────────────────────────
  $copied = $false
  try { Set-Clipboard -Value $helperDir; $copied = $true } catch { }
  # Chrome does not open a chrome:// page handed to it from outside, so the person types the address (step 1).
  try { Start-Process -FilePath $chrome | Out-Null } catch { }
  Write-Host ''
  Write-Host '  Chrome is opening. Four steps there:'
  Write-Host ''
  Write-Host '   1. In the address bar, type chrome://extensions and press Enter.'
  Write-Host '   2. Turn on Developer mode (switch at the top right).'
  Write-Host '   3. Click Load unpacked (top left).'
  Write-Host "   4. Paste the folder below into the folder box$(if ($copied) { ' (it is on your clipboard: Ctrl V)' }), then click Select Folder."
  Write-Host ''
  HDim "Folder: $helperDir"
  Write-Host ''
  foreach ($attempt in 1, 2) {
    Read-Host "  Press Enter when `"$ExtName`" shows on the Extensions page" | Out-Null
    foreach ($i in 1..10) { if (HelperLoaded) { break }; Start-Sleep -Seconds 1 }
    if (HelperLoaded) { HOk "wikiTaTa browser helper is installed in Chrome — $(InstalledVersion)"; return 0 }
    if ($attempt -eq 1) { HWarn "Chrome hasn't recorded it yet. Check that the folder above is the one you picked, then try once more." }
  }
  HWarn "The helper isn't loaded in Chrome yet. wikiTaTa still works; add it later with:"
  HDim 'irm https://start.wikitata.com/browser-helper.ps1 | iex'
  return 4
}
$WtHelperRc = Invoke-WtBrowserHelper
