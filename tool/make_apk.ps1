<#
.SYNOPSIS
  Build the release APK and copy it into the versioned release folder.

.DESCRIPTION
  Follows HANDOVER.md section 5.1: source must be built from an ASCII path
  (C:\dev\nr_build), never from the Chinese junction path.
  Output: release\<version>\app-release.apk  (same folder the IPA script uses)

.EXAMPLE
  .\tool\make_apk.ps1
#>

param(
  # Skip the robocopy sync (use the existing C:\dev\nr_build as-is)
  [switch]$NoSync
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

function Say([string]$msg, [string]$color = 'Gray') {
  Write-Host $msg -ForegroundColor $color
}

$projectRoot = Split-Path -Parent $PSScriptRoot
$buildRoot = 'C:\dev\nr_build'
$flutter = 'C:\dev\flutter\bin\flutter.bat'
$pubspec = Join-Path $projectRoot 'pubspec.yaml'

# ---------- 1. pre-checks ----------
if (-not (Test-Path $flutter)) { throw "flutter.bat not found: $flutter" }
$keys = Join-Path $env:USERPROFILE 'keys\novel-reader'
if (-not (Test-Path $keys)) { throw "Signing keys not found: $keys (see HANDOVER 5.1)" }

$cFree = [math]::Round((Get-PSDrive C).Free / 1GB, 1)
if ($cFree -lt 5) { throw "C: has only ${cFree} GB free; need ~5 GB for the build." }
Say "Disk check OK (C: ${cFree} GB free)" 'Cyan'

# ---------- 2. version from pubspec ----------
$pv = Select-String -Path $pubspec -Pattern '^\s*version:\s*([0-9]+\.[0-9]+\.[0-9]+)\+([0-9]+)' |
  Select-Object -First 1
if (-not $pv) { throw "Cannot read version from pubspec.yaml" }
$verName = $pv.Matches[0].Groups[1].Value
$verCode = $pv.Matches[0].Groups[2].Value
$releaseDir = Join-Path $projectRoot (Join-Path 'release' $verName)
Say "Version: $verName ($verCode)  ->  release\$verName\" 'Cyan'

# ---------- 3. sync source to ASCII build dir ----------
if (-not $NoSync) {
  Say "Syncing source to $buildRoot ..."
  robocopy $projectRoot $buildRoot /E /XD build ios ios_off .dart_tool /R:1 /W:1 /NFL /NDL /NJH /NP | Out-Null
  if ($LASTEXITCODE -gt 7) { throw "robocopy failed (exit $LASTEXITCODE)" }
  $gradleDir = Join-Path $buildRoot 'android\.gradle'
  if (Test-Path $gradleDir) { Remove-Item $gradleDir -Recurse -Force }
  Say "Sync done"
} else {
  Say "Skipping sync (-NoSync)" 'Yellow'
}

# ---------- 4. build ----------
$env:FLUTTER_ALREADY_LOCKED = 'true'
$env:GRADLE_USER_HOME = 'C:\dev\gradle_home'
Push-Location $buildRoot
try {
  Say "Building release APK (5-10 min) ..."
  & $flutter build apk --release
  if ($LASTEXITCODE -ne 0) { throw "flutter build apk failed (exit $LASTEXITCODE)" }
} finally {
  Pop-Location
}

$src = Join-Path $buildRoot 'build\app\outputs\flutter-apk\app-release.apk'
if (-not (Test-Path $src)) { throw "APK not produced: $src" }

# ---------- 5. copy into release\<version>\ ----------
New-Item -ItemType Directory -Path $releaseDir -Force | Out-Null
$dst = Join-Path $releaseDir 'app-release.apk'
Copy-Item $src $dst -Force
$apk = Get-Item $dst

# ---------- 6. verify with aapt when available ----------
$aapt = Get-ChildItem "$env:LOCALAPPDATA\Android\Sdk\build-tools\*\aapt.exe" -ErrorAction SilentlyContinue |
  Sort-Object FullName -Descending | Select-Object -First 1
if (-not $aapt -and $env:ANDROID_HOME) {
  $aapt = Get-ChildItem (Join-Path $env:ANDROID_HOME 'build-tools\*\aapt.exe') -ErrorAction SilentlyContinue |
    Sort-Object FullName -Descending | Select-Object -First 1
}
$ok = $true
if ($aapt) {
  $badging = & $aapt.FullName dump badging $dst 2>$null | Select-String "package:" | Select-Object -First 1
  Say "aapt: $($badging.Line.Trim())" 'Cyan'
  if ($badging.Line -notmatch "versionName='$verName'") {
    Say "WARNING: versionName mismatch (expected $verName)" 'Red'
    $ok = $false
  }
} else {
  Say "aapt not found; skipped version check" 'Yellow'
}

# ---------- 7. result ----------
Say ""
if ($ok) {
  Say "OK" 'Green'
  Say ("   {0}" -f $apk.FullName) 'Green'
  Say ("   {0:N0} bytes" -f $apk.Length)
} else {
  Say "APK copied but verification failed - see above." 'Red'
  exit 1
}
