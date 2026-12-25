<#
.SYNOPSIS
  把 GitHub Actions（artifact：iOS-unsigned-app）下載的 Runner-unsigned.zip
  轉成可安裝的 .ipa，並驗證內容。

.DESCRIPTION
  CI 的 iOS 建置產出的是「Runner.app 的 zip」，不是 .ipa。
  安裝工具（Sideloadly / iLoader）要求 .ipa 內必須是 Payload/<App>.app 結構，
  且要用標準 zip（tar --format zip 產生）。用 Compress-Archive 會被拒收。

.EXAMPLE
  .\tool\make_ipa.ps1
  自動找 build\Runner-unsigned.zip，輸出 release\<版號>\novel-reader.ipa

.EXAMPLE
  .\tool\make_ipa.ps1 -Expect "這是最後一章"
  額外確認這個字串有被編進 App（驗證拿到的是最新版，不是舊包）
#>
param(
  # 來源 zip；不給就自動找 build\Runner-unsigned.zip，找不到再找 Downloads 最新的
  [string]$ZipPath = "",
  # 輸出 .ipa 路徑；預設 release\<版號>\novel-reader.ipa
  [string]$OutPath = "",
  # 想確認有被編進 App 的字串（會用 UTF-16LE 搜 AOT 二進位）
  [string]$Expect = "",
  # 轉完保留暫存目錄
  [switch]$KeepTemp
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

function Say([string]$msg, [string]$color = 'Gray') {
  Write-Host $msg -ForegroundColor $color
}

$projectRoot = Split-Path -Parent $PSScriptRoot
$buildDir = Join-Path $projectRoot 'build'
$pubspec = Join-Path $projectRoot 'pubspec.yaml'

# 統一輸出目錄：release\<版號>\（APK 與 IPA 都放這裡，資料夾名 = pubspec 版號）
$verName = $null
if (Test-Path $pubspec) {
  $pv = Select-String -Path $pubspec -Pattern '^\s*version:\s*([0-9]+\.[0-9]+\.[0-9]+)\+([0-9]+)' |
    Select-Object -First 1
  if ($pv) { $verName = $pv.Matches[0].Groups[1].Value }
}
$releaseDir = Join-Path $projectRoot (Join-Path 'release' $(if ($verName) { $verName } else { 'unknown' }))

# ---------- 1. 找來源 zip ----------
if ([string]::IsNullOrWhiteSpace($ZipPath)) {
  $candidate = Join-Path $buildDir 'Runner-unsigned.zip'
  if (Test-Path $candidate) {
    $ZipPath = $candidate
  } else {
    $dl = Join-Path $env:USERPROFILE 'Downloads'
    $newest = Get-ChildItem $dl -Filter '*Runner-unsigned*.zip' -ErrorAction SilentlyContinue |
      Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if ($newest) {
      $ZipPath = $newest.FullName
    } else {
      throw "找不到 Runner-unsigned.zip。請放到 build\ 或 Downloads，或用 -ZipPath 指定。"
    }
  }
}
if (-not (Test-Path $ZipPath)) { throw "找不到檔案：$ZipPath" }
$zip = Get-Item $ZipPath
Say "來源：$($zip.FullName)" 'Cyan'
Say ("      {0:N0} bytes    {1}" -f $zip.Length, $zip.LastWriteTime)

# 太小 = 下載不完整（正常約 9 MB）
if ($zip.Length -lt 3MB) {
  throw "檔案只有 $([math]::Round($zip.Length/1MB,2)) MB，看起來是下載不完整。請重新下載。"
}

# ---------- 2. 檢查工具 ----------
$tar = Get-Command tar.exe -ErrorAction SilentlyContinue
if (-not $tar) { throw "找不到 tar.exe（Windows 10 1803+ 內建）。" }

# ---------- 3. 解開 ----------
$tmp = Join-Path $buildDir '_ipa_tmp'
if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force }
New-Item -ItemType Directory -Path $tmp -Force | Out-Null

Say "解壓縮…"
Expand-Archive -Path $zip.FullName -DestinationPath $tmp -Force

# ---------- 4. 找出 .app（可能已在 Payload/ 內，也可能在根目錄）----------
$appDir = Get-ChildItem $tmp -Directory -Recurse -ErrorAction SilentlyContinue |
  Where-Object { $_.Extension -eq '.app' } |
  Sort-Object { $_.FullName.Length } |
  Select-Object -First 1
if (-not $appDir) { throw "zip 裡找不到 .app 套件（內容可能不是 iOS build）。" }
Say "App：$($appDir.Name)" 'Cyan'

$exeName = $appDir.BaseName  # 一般與 .app 同名，下面會再依 Info.plist 修正
$infoPlist = Join-Path $appDir.FullName 'Info.plist'
if (-not (Test-Path $infoPlist)) { throw "$($appDir.Name) 內沒有 Info.plist，這個包不完整。" }

# ---------- 5. 重組成 Payload/<App>.app ----------
$stage = Join-Path $tmp '_stage'
if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
$payload = Join-Path $stage 'Payload'
New-Item -ItemType Directory -Path $payload -Force | Out-Null
Copy-Item $appDir.FullName (Join-Path $payload $appDir.Name) -Recurse -Force

# ---------- 6. 打包成標準 zip 並改名 .ipa ----------
if ([string]::IsNullOrWhiteSpace($OutPath)) {
  $OutPath = Join-Path $releaseDir 'novel-reader.ipa'
} elseif (-not [System.IO.Path]::IsPathRooted($OutPath)) {
  $OutPath = Join-Path $projectRoot $OutPath
}
New-Item -ItemType Directory -Path (Split-Path -Parent $OutPath) -Force | Out-Null
if (Test-Path $OutPath) { Remove-Item $OutPath -Force }

Say "打包…"
Push-Location $stage
try {
  # 關鍵：必須用 tar --format zip。Compress-Archive 產生的不是標準 zip，會被拒收。
  & tar.exe --format zip -cf $OutPath 'Payload'
  if ($LASTEXITCODE -ne 0) { throw "tar 打包失敗（exit $LASTEXITCODE）。" }
} finally {
  Pop-Location
}

# ---------- 7. 驗證 ----------
Say ""
Say "=== 驗證 ===" 'Cyan'
$errors = @()

# 7-1 zip 魔術數字（PK\x03\x04）
$fs = [System.IO.File]::OpenRead($OutPath)
try {
  $hdr = New-Object byte[] 4
  $null = $fs.Read($hdr, 0, 4)
} finally { $fs.Close() }
$magic = ($hdr | ForEach-Object { $_.ToString('X2') }) -join ' '
if ($magic -ne '50 4B 03 04') { $errors += "zip 格式異常（magic=$magic）" }
else { Say "  ✅ zip 格式正確（$magic）" 'Green' }

# 7-2 條目
$entries = & tar.exe -tf $OutPath
$appPath = "Payload/$($appDir.Name)"
$plistEntry = "$appPath/Info.plist"
# 可執行檔名：.app 內「沒有副檔名且最大」的檔案就是 Mach-O 主程式
$exeName = $appDir.Name -replace '\.app$', ''
$topFiles = Get-ChildItem $appDir.FullName -File -ErrorAction SilentlyContinue |
  Where-Object { $_.Name -notmatch '\.' } |
  Sort-Object Length -Descending
if ($topFiles) { $exeName = $topFiles[0].Name }

$exeEntry = "$appPath/$exeName"
if ($entries -contains $exeEntry) { Say "  ✅ $exeEntry" 'Green' }
else { $errors += "缺少 $exeEntry" }

if ($entries -contains $plistEntry) { Say "  ✅ $plistEntry" 'Green' }
else { $errors += "缺少 $plistEntry" }

# 7-3 pax 標頭（Sideloadly 會拒收）
$pax = $entries | Where-Object { $_ -match 'pax_global|PaxHeaders' }
if ($pax) { $errors += "含 pax 標頭（$($pax -join ', ')），安裝工具可能拒收" }
else { Say "  ✅ 無 pax 標頭" 'Green' }

Say ("  項目數：{0}" -f $entries.Count)

# 7-4 版本號：pubspec 應與打包內容一致
$pubVer = $null
if (Test-Path $pubspec) {
  $pv = Select-String -Path $pubspec -Pattern '^\s*version:\s*([0-9]+\.[0-9]+\.[0-9]+)\+([0-9]+)' |
    Select-Object -First 1
  if ($pv) { $pubVer = "$($pv.Matches[0].Groups[1].Value) ($($pv.Matches[0].Groups[2].Value))" }
}
if ($pubVer) {
  $vNum = ($pubVer -split ' ')[0]
  $plistBytes = [System.IO.File]::ReadAllBytes($infoPlist)
  # binary plist 對短字串常用 ASCII 存，長字串用 UTF-16LE，兩種都找
  $found = $false
  foreach ($enc in @([System.Text.Encoding]::ASCII, [System.Text.Encoding]::Unicode)) {
    $needle = $enc.GetBytes($vNum)
    for ($i = 0; $i -le $plistBytes.Length - $needle.Length; $i++) {
      if ($plistBytes[$i] -ne $needle[0]) { continue }
      $same = $true
      for ($j = 1; $j -lt $needle.Length; $j++) {
        if ($plistBytes[$i + $j] -ne $needle[$j]) { $same = $false; break }
      }
      if ($same) { $found = $true; break }
    }
    if ($found) { break }
  }
  if ($found) { Say "  ✅ 版本 $vNum 與 pubspec 一致" 'Green' }
  else { $errors += "Info.plist 內找不到版本 $vNum（zip 可能是舊版建置）" }
}

# 7-5 指定字串（確認含最新修改）
if (-not [string]::IsNullOrWhiteSpace($Expect)) {
  Say "  搜尋字串：「$Expect」…"
  $needle = [System.Text.Encoding]::Unicode.GetBytes($Expect)
  $hit = $null
  $files = Get-ChildItem (Join-Path $payload $appDir.Name) -File -Recurse -ErrorAction SilentlyContinue |
    Where-Object { $_.Length -gt 10KB -and $_.Length -lt 400MB }
  foreach ($f in $files) {
    $d = [System.IO.File]::ReadAllBytes($f.FullName)
    if ($d.Length -lt $needle.Length) { continue }
    for ($i = 0; $i -le $d.Length - $needle.Length; $i++) {
      if ($d[$i] -ne $needle[0]) { continue }
      $same = $true
      for ($j = 1; $j -lt $needle.Length; $j++) {
        if ($d[$i + $j] -ne $needle[$j]) { $same = $false; break }
      }
      if ($same) { $hit = $f.Name; break }
    }
    if ($hit) { break }
  }
  if ($hit) { Say "  ✅ 字串存在於 $hit（這是含該修改的版本）" 'Green' }
  else { $errors += "找不到字串「$Expect」—— 這個包不含該修改" }
}

# ---------- 8. 結果 ----------
Say ""
if ($errors.Count -gt 0) {
  Say "❌ 驗證失敗：" 'Red'
  $errors | ForEach-Object { Say "   - $_" 'Red' }
  Say ""
  Say "ipa 仍在：$OutPath（請勿安裝，先處理上面問題）" 'Yellow'
  exit 1
}

$ipa = Get-Item $OutPath
Say "✅ 完成" 'Green'
Say ("   {0}" -f $ipa.FullName) 'Green'
Say ("   {0:N0} bytes" -f $ipa.Length)
Say ""
Say "下一步：用 Sideloadly 拖入這個 .ipa → Apple ID → Start" 'Cyan'

if (-not $KeepTemp) {
  Remove-Item $stage -Recurse -Force -ErrorAction SilentlyContinue
  # _ipa_tmp 保留解壓結果沒用，一併清掉（保留 zip 本身）
  Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
} else {
  Say "暫存保留於：$tmp"
}
