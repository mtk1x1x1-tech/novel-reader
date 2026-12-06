// Publish a GitHub Release from release/<version>/ artifacts.
// Usage:
//   node tool/gha_release.mjs                 # auto notes from git log
//   node tool/gha_release.mjs --notes F.md    # use notes from file (UTF-8)
//   node tool/gha_release.mjs --dry-run       # show what would be published
// Token comes from git credential manager (never printed).
import { execSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';

const args = process.argv.slice(2);
const dryRun = args.includes('--dry-run');
const notesIdx = args.indexOf('--notes');
const notesFile = notesIdx >= 0 ? args[notesIdx + 1] : null;

const REPO = 'mtk1x1x1-tech/novel-reader';
const root = path.resolve(import.meta.dirname, '..');

// ---- version from pubspec ----
const pubspec = fs.readFileSync(path.join(root, 'pubspec.yaml'), 'utf8');
const m = pubspec.match(/^\s*version:\s*([0-9]+\.[0-9]+\.[0-9]+)\+([0-9]+)/m);
if (!m) throw new Error('cannot read version from pubspec.yaml');
const ver = m[1];

// ---- assets ----
const relDir = path.join(root, 'release', ver);
const assets = ['app-release.apk', 'novel-reader.ipa'].map((n) => {
  const p = path.join(relDir, n);
  if (!fs.existsSync(p)) throw new Error(`missing artifact: ${p}\n(run make_apk.ps1 / make_ipa.ps1 first)`);
  return { name: n, path: p, size: fs.statSync(p).size };
});

// ---- notes ----
function autoNotes() {
  let tag = null;
  try {
    tag = execSync('git describe --tags --abbrev=0', {
      cwd: root,
      encoding: 'utf8',
      stdio: ['pipe', 'pipe', 'ignore'],
    }).trim();
  } catch {
    /* no tags yet */
  }
  const range = tag ? `${tag}..HEAD` : 'HEAD~15..HEAD';
  const log = execSync(`git log --pretty=format:"- %s" ${range}`, { cwd: root, encoding: 'utf8' }).trim();
  return [
    '## 更新內容',
    '',
    log,
    '',
    '---',
    '',
    '### 安裝',
    '',
    '- **Android**：下載 `app-release.apk` 直接覆蓋安裝（與前一版同簽章，資料保留）。',
    '- **iOS**：下載 `novel-reader.ipa`，用 Sideloadly / AltStore 側載（未簽名，安裝工具會用你的 Apple ID 重簽）。',
  ].join('\n');
}
const body = notesFile ? fs.readFileSync(notesFile, 'utf8') : autoNotes();

console.log(`version : ${ver}`);
console.log(`tag     : v${ver}`);
console.log(`assets  : ${assets.map((a) => `${a.name}(${(a.size / 1048576).toFixed(1)}MB)`).join(', ')}`);
console.log(`notes   : ${body.split('\n').length} lines${notesFile ? ` (from ${notesFile})` : ' (auto from git log)'}`);

// ---- token from git credential manager ----
function getToken() {
  const out = execSync('git credential fill', {
    input: 'protocol=https\nhost=github.com\n\n',
    encoding: 'utf8',
  });
  const pass = (out.split('\n').find((l) => l.startsWith('password=')) || '').slice(9).trim();
  if (!pass) throw new Error('no github.com credential found (push once with git first)');
  return pass;
}

if (dryRun) {
  console.log('\n--- release notes preview ---');
  console.log(body);
  console.log('\ndry-run: nothing published.');
  process.exit(0);
}

const auth = { Authorization: `token ${getToken()}`, 'User-Agent': 'novel-release' };

// ---- create release (tag v<ver> on current HEAD if absent) ----
let rel;
const res = await fetch(`https://api.github.com/repos/${REPO}/releases`, {
  method: 'POST',
  headers: { ...auth, 'Content-Type': 'application/json' },
  body: JSON.stringify({
    tag_name: `v${ver}`,
    target_commitish: 'main',
    name: `v${ver}`,
    body,
  }),
});
if (res.status === 422) {
  const existing = await (
    await fetch(`https://api.github.com/repos/${REPO}/releases/tags/v${ver}`, { headers: auth })
  ).json();
  console.log(`release v${ver} already exists: ${existing.html_url}`);
  console.log('(assets below will still be (re)uploaded to it)');
  rel = existing;
} else if (!res.ok) {
  throw new Error(`create release failed: ${res.status} ${(await res.text()).slice(0, 300)}`);
} else {
  rel = await res.json();
  console.log(`release created: ${rel.html_url}`);
}

// ---- upload assets (re-upload overwrites) ----
for (const a of assets) {
  const buf = fs.readFileSync(a.path);
  const up = await fetch(
    `https://uploads.github.com/repos/${REPO}/releases/${rel.id}/assets?name=${encodeURIComponent(a.name)}`,
    {
      method: 'POST',
      headers: { ...auth, 'Content-Type': 'application/octet-stream', 'Content-Length': buf.length },
      body: buf,
    }
  );
  if (!up.ok) throw new Error(`upload ${a.name} failed: ${up.status} ${(await up.text()).slice(0, 300)}`);
  const j = await up.json();
  console.log(`uploaded: ${j.name} (${j.size} bytes)`);
}

console.log(`\nDONE ${rel.html_url}`);
