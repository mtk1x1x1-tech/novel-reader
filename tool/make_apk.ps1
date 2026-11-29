<#
.SYNOPSIS
  Build the release APK and copy it into the versioned release folder.

.DESCRIPTION
  Builds directly from the canonical ASCII project path, without a source copy.
  Output: release\<version>\app-release.apk  (same folder the IPA script uses)

.EXAMPLE
  .\tool\make_apk.ps1
#>

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

function Say([string]$msg, [string]$color = 'Gray') {
  Write-Host $msg -ForegroundColor $color
}

$projectRoot = 'D:\LAB\novel_reader'
$flutter = 'C:\dev\flutter\bin\flutter.bat'
$pubspec = Join-Path $projectRoot 'pubspec.yaml'

# ---------- 1. pre-checks ----------
if (-not (Test-Path $flutter)) { throw "flutter.bat not found: $flutter" }
$keys = Join-Path $env:USERPROFILE 'keys\novel-reader'
if (-not (Test-Path $keys)) { throw "Signing keys not found: $keys (see HANDOVER 5.1)" }

$cFree = [math]::Round((Get-PSDrive C).Free / 1GB, 1)
$dFree = [math]::Round((Get-PSDrive D).Free / 1GB, 1)
if ($cFree -lt 2 -or $dFree -lt 5) { throw "Not enough free space (C: ${cFree} GB; D: ${dFree} GB)." }
Say "Disk check OK (C: ${cFree} GB; D: ${dFree} GB)" 'Cyan'

# ---------- 2. version from pubspec ----------
$pv = Select-String -Path $pubspec -Pattern '^\s*version:\s*([0-9]+\.[0-9]+\.[0-9]+)\+([0-9]+)' |
  Select-Object -First 1
if (-not $pv) { throw "Cannot read version from pubspec.yaml" }
$verName = $pv.Matches[0].Groups[1].Value
$verCode = $pv.Matches[0].Groups[2].Value
$releaseDir = Join-Path $projectRoot (Join-Path 'release' $verName)
Say "Version: $verName ($verCode)  ->  release\$verName\" 'Cyan'

# ---------- 3. build ----------
$env:FLUTTER_ALREADY_LOCKED = 'true'
$env:GRADLE_USER_HOME = 'C:\dev\gradle_home'
Push-Location $projectRoot
try {
  Say "Building release APK in $projectRoot ..."
  & $flutter build apk --release
  if ($LASTEXITCODE -ne 0) { throw "flutter build apk failed (exit $LASTEXITCODE)" }
} finally {
  Pop-Location
}

$src = Join-Path $projectRoot 'build\app\outputs\flutter-apk\app-release.apk'
if (-not (Test-Path $src)) { throw "APK not produced: $src" }

# ---------- 4. verify with aapt when available ----------
$aapt = Get-ChildItem "$env:LOCALAPPDATA\Android\Sdk\build-tools\*\aapt.exe" -ErrorAction SilentlyContinue |
  Sort-Object FullName -Descending | Select-Object -First 1
if (-not $aapt -and $env:ANDROID_HOME) {
  $aapt = Get-ChildItem (Join-Path $env:ANDROID_HOME 'build-tools\*\aapt.exe') -ErrorAction SilentlyContinue |
    Sort-Object FullName -Descending | Select-Object -First 1
}
if ($aapt) {
  $badging = & $aapt.FullName dump badging $src 2>$null | Select-String "^package:" | Select-Object -First 1
  if ($LASTEXITCODE -ne 0 -or -not $badging) { throw 'aapt could not read APK metadata.' }
  Say "aapt: $($badging.Line.Trim())" 'Cyan'
  if ($badging.Line -notlike "*versionName='$verName'*" -or $badging.Line -notlike "*versionCode='$verCode'*") {
    throw "APK version mismatch (expected $verName / $verCode)."
  }
} else {
  Say "aapt not found; skipped version check" 'Yellow'
}

# ---------- 5. copy into release\<version>\ ----------
New-Item -ItemType Directory -Path $releaseDir -Force | Out-Null
$dst = Join-Path $releaseDir 'app-release.apk'
Copy-Item $src $dst -Force
$apk = Get-Item $dst
Say "OK" 'Green'
Say ("   {0}" -f $apk.FullName) 'Green'
Say ("   {0:N0} bytes" -f $apk.Length)
