<#
.SYNOPSIS
  Publish a GitHub Release from release\<version>\ artifacts (APK + IPA).

.DESCRIPTION
  Thin wrapper around tool\gha_release.mjs (Node). Reads the version from
  pubspec.yaml, requires release\<version>\app-release.apk and novel-reader.ipa,
  creates tag v<version> and uploads both assets via the GitHub API.
  The token is taken from git credential manager and never printed.

  Node (>= 18) must be in PATH. You must have pushed to github.com with git
  at least once (so a credential exists).

.EXAMPLE
  .\tool\make_release.ps1                      # auto notes from git log
  .\tool\make_release.ps1 -NotesFile notes.md  # handcrafted release notes
  .\tool\make_release.ps1 --dry-run            # preview only
#>
$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

if (-not (Get-Command node -ErrorAction SilentlyContinue)) {
  throw 'node not found in PATH (>= 18 required by tool\gha_release.mjs)'
}

$mjs = Join-Path $PSScriptRoot 'gha_release.mjs'
& node $mjs @args
exit $LASTEXITCODE
