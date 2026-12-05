#!/usr/bin/env bun
/**
 * Builds TorrentGlide's double-click installers into torrentglide-host/dist/:
 *
 *   TorrentGlide-Setup.pkg  macOS Installer package for the current user. Its
 *                           postinstall runs install.sh --rqbit with the rqbit
 *                           it carries. rqbit is signed with the Developer ID
 *                           (hardened runtime), the package with the Developer
 *                           ID Installer certificate, then notarized and stapled.
 *   TorrentGlide-Setup.exe  Windows (x64; Arm runs it emulated): runs
 *                           install.ps1 -RqbitExe hidden and says how it went in
 *                           a message box (packages/windows/main.go). Not signed.
 *
 * Both carry rqbit at install.sh's default version, downloaded from GitHub and
 * checked against the sha256 the GitHub API publishes for it (cached in
 * packages/.cache/). TorrentGlide bundles them (its Start window saves and
 * opens the one for the system), so build them before the extension.
 *
 * Needs macOS (pkgbuild, productbuild, codesign, notarytool) and Go; --exe-only
 * needs only Go, on any system.
 *
 *   bun torrentglide-host/packages/build.ts             signed and notarized .pkg
 *   bun torrentglide-host/packages/build.ts --unsigned  nothing signed, nothing sent to Apple
 *   bun torrentglide-host/packages/build.ts --exe-only  the .exe alone (.github/workflows/windows-installer.yml,
 *                                                       which has SignPath sign it)
 *
 * Environment:
 *   TORRENTGLIDE_SIGN_APP        "Developer ID Application: ..." (default: the only one in the keychain)
 *   TORRENTGLIDE_SIGN_INSTALLER  "Developer ID Installer: ..."   (default: the only one in the keychain)
 *   TORRENTGLIDE_NOTARY_PROFILE  notarytool's keychain profile    (default: torrentglide)
 */

import { chmodSync, copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { INSTALLER_TEXT, lproj, type InstallerLanguage, type InstallerText } from './messages.ts'

/** The installers' own version: bump it when what they do changes. */
export const VERSION = '1.0.0'
export const PKG = 'TorrentGlide-Setup.pkg'
export const EXE = 'TorrentGlide-Setup.exe'
const HERE = import.meta.dir
const HOST = join(HERE, '..')
export const DIST = join(HOST, 'dist')
const CACHE = join(HERE, '.cache')
const ICON = join(HOST, '../range-torrent-extension/public/icon/128.png')
const PKG_ID = 'io.github.torrentglide.setup'
const GO_WINRES = 'github.com/tc-hib/go-winres@v0.3.3'

/** The rqbit release install.sh installs by default, so every way installs the same one. */
export function rqbitTag(): string {
  const match = /^default_version=(v[\d.]+)$/m.exec(readFileSync(join(HOST, 'install.sh'), 'utf8'))
  if (!match) throw new Error("build: install.sh has no default_version")
  const ps1 = readFileSync(join(HOST, 'install.ps1'), 'utf8')
  if (!ps1.includes(`$DefaultVersion = '${match[1]}'`)) throw new Error(`build: install.ps1's default version isn't ${match[1]}`)
  return match[1]!
}

/** A page of the .pkg (welcome.html, conclusion.html) in one language. */
export function pkgPage(text: InstallerText, page: 'welcome' | 'conclusion'): string {
  const paragraphs = [page === 'welcome' ? text.welcome : text.done]
  const escape = (s: string) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
  return `<!doctype html>
<html>
  <head>
    <meta charset="utf-8" />
    <style>
      body { font: 13px/1.5 -apple-system, sans-serif; }
      p { margin: 0 0 10px; }
    </style>
  </head>
  <body>
${paragraphs.map((p) => `    <p>${escape(p)}</p>`).join('\n')}
  </body>
</html>
`
}

function say(message: string) {
  console.log(`build: ${message}`)
}

/** Runs a command with its output on the console; throws when it fails. */
function run(cmd: string[], options: { cwd?: string; env?: Record<string, string> } = {}) {
  const result = Bun.spawnSync(cmd, {
    cwd: options.cwd,
    env: { ...process.env, ...options.env },
    stdout: 'inherit',
    stderr: 'inherit',
  })
  if (result.exitCode !== 0) throw new Error(`build: ${cmd.join(' ')} failed (exit ${result.exitCode})`)
}

/** Runs a command and returns what it printed; throws when it fails. */
function output(cmd: string[]): string {
  const result = Bun.spawnSync(cmd)
  if (result.exitCode !== 0) throw new Error(`build: ${cmd.join(' ')} failed: ${result.stderr.toString()}`)
  return result.stdout.toString()
}

/** The keychain's one "Developer ID <kind>" identity, or the one the environment names. */
function identity(kind: 'Application' | 'Installer', variable: string): string {
  const given = process.env[variable]
  if (given) return given
  const found = [
    ...new Set([...output(['security', 'find-identity', '-v']).matchAll(/"(Developer ID [^"]+)"/g)].map((m) => m[1]!)),
  ].filter((name) => name.startsWith(`Developer ID ${kind}:`))
  if (found.length === 1) return found[0]!
  if (found.length === 0) {
    throw new Error(
      `build: no "Developer ID ${kind}" certificate in the keychain. Create one at ` +
        'https://developer.apple.com/account/resources/certificates (the Account Holder can), ' +
        `or set ${variable}; or build with --unsigned`,
    )
  }
  throw new Error(`build: several "Developer ID ${kind}" certificates (${found.join('; ')}): set ${variable}`)
}

/** rqbit's `asset` of release `tag`, from the cache or GitHub, checked against GitHub's sha256. */
async function rqbit(tag: string, asset: string): Promise<string> {
  // GITHUB_TOKEN (set in GitHub Actions) lifts the API's 60 requests an hour per address.
  const token = process.env.GITHUB_TOKEN
  const response = await fetch(`https://api.github.com/repos/ikatson/rqbit/releases/tags/${tag}`, {
    headers: token ? { Authorization: `Bearer ${token}` } : {},
  })
  if (!response.ok) throw new Error(`build: the GitHub API answered ${response.status} for rqbit ${tag}`)
  const release = (await response.json()) as { assets: { name: string; digest?: string | null; browser_download_url: string }[] }
  const found = release.assets.find((a) => a.name === asset)
  if (!found) throw new Error(`build: rqbit ${tag} has no ${asset}`)
  if (!found.digest?.startsWith('sha256:')) throw new Error(`build: GitHub has no sha256 for rqbit ${tag}'s ${asset}`)
  const want = found.digest.slice('sha256:'.length)
  const path = join(CACHE, tag, asset)
  if (!existsSync(path)) {
    say(`downloading ${found.browser_download_url}`)
    const file = await fetch(found.browser_download_url)
    if (!file.ok) throw new Error(`build: downloading ${asset} answered ${file.status}`)
    mkdirSync(dirname(path), { recursive: true })
    writeFileSync(path, new Uint8Array(await file.arrayBuffer()))
  }
  const actual = new Bun.CryptoHasher('sha256').update(readFileSync(path)).digest('hex')
  if (actual !== want) {
    rmSync(path)
    throw new Error(`build: ${asset} doesn't match its published sha256 (expected ${want}, got ${actual})`)
  }
  return path
}

function buildPkg(rqbitPath: string, signed: boolean) {
  const work = mkdtempSync(join(tmpdir(), 'torrentglide-pkg-'))
  try {
    const scripts = join(work, 'scripts')
    mkdirSync(scripts)
    copyFileSync(join(HERE, 'macos/postinstall'), join(scripts, 'postinstall'))
    copyFileSync(join(HOST, 'install.sh'), join(scripts, 'install.sh'))
    copyFileSync(rqbitPath, join(scripts, 'rqbit'))
    for (const name of ['postinstall', 'install.sh', 'rqbit']) chmodSync(join(scripts, name), 0o755)
    // Extended attributes (provenance, quarantine) would ship as ._ files.
    run(['xattr', '-cr', scripts])
    if (signed) {
      // The hardened runtime and a secure timestamp are what notarization asks of every binary.
      run(['codesign', '--force', '--options', 'runtime', '--timestamp', '--identifier', 'io.github.torrentglide.rqbit',
        '--sign', identity('Application', 'TORRENTGLIDE_SIGN_APP'), join(scripts, 'rqbit')])
      run(['codesign', '--verify', '--strict', '--verbose=2', join(scripts, 'rqbit')])
    }
    say(`rqbit in the package: ${output([join(scripts, 'rqbit'), '--version']).trim()}`)
    // Scripts only: nothing is copied anywhere but what install.sh sets up.
    run(['pkgbuild', '--quiet', '--nopayload', '--scripts', scripts, '--identifier', PKG_ID, '--version', VERSION,
      join(work, 'component.pkg')])

    const resources = join(work, 'resources')
    for (const [language, text] of Object.entries(INSTALLER_TEXT)) {
      const dir = join(resources, lproj(language as InstallerLanguage))
      mkdirSync(dir, { recursive: true })
      writeFileSync(join(dir, 'welcome.html'), pkgPage(text, 'welcome'))
      writeFileSync(join(dir, 'conclusion.html'), pkgPage(text, 'conclusion'))
    }
    const distribution = join(work, 'distribution.xml')
    writeFileSync(distribution, readFileSync(join(HERE, 'macos/distribution.xml'), 'utf8').replaceAll('@VERSION@', VERSION))

    const pkg = join(DIST, PKG)
    const sign = signed ? ['--sign', identity('Installer', 'TORRENTGLIDE_SIGN_INSTALLER'), '--timestamp'] : []
    // plugins/InstallerSections.plist: only the welcome and install panes, no "Change Install Location...".
    run(['productbuild', '--quiet', '--distribution', distribution, '--resources', resources,
      '--plugins', join(HERE, 'macos/plugins'), '--package-path', work, ...sign, pkg])
    if (!signed) return

    const profile = process.env.TORRENTGLIDE_NOTARY_PROFILE || 'torrentglide'
    say(`notarizing ${PKG} (notarytool profile ${profile}); this takes a few minutes`)
    const submitted = Bun.spawnSync(['xcrun', 'notarytool', 'submit', pkg, '--keychain-profile', profile, '--wait',
      '--output-format', 'json'])
    const result = JSON.parse(submitted.stdout.toString() || '{}') as { id?: string; status?: string }
    if (result.status !== 'Accepted') {
      if (result.id) run(['xcrun', 'notarytool', 'log', result.id, '--keychain-profile', profile])
      throw new Error(
        `build: notarization ended with ${result.status ?? 'an error'}: ${submitted.stderr.toString().trim()}\n` +
          `  (no profile yet? xcrun notarytool store-credentials ${profile} --apple-id <id> --team-id <team>)`,
      )
    }
    run(['xcrun', 'stapler', 'staple', pkg])
    run(['spctl', '--assess', '--type', 'install', '-vv', pkg])
  } finally {
    rmSync(work, { recursive: true, force: true })
  }
}

function buildExe(rqbitExe: string) {
  const work = mkdtempSync(join(tmpdir(), 'torrentglide-exe-'))
  try {
    for (const name of ['main.go', 'go.mod']) copyFileSync(join(HERE, 'windows', name), join(work, name))
    copyFileSync(join(HOST, 'install.ps1'), join(work, 'install.ps1'))
    copyFileSync(rqbitExe, join(work, 'rqbit.exe'))
    writeFileSync(join(work, 'messages.json'), JSON.stringify(INSTALLER_TEXT))
    // The icon, version info and a manifest (asInvoker: no UAC prompt; modern
    // message boxes) as a .syso, which go build links in.
    run(['go', 'run', GO_WINRES, 'simply', '--arch', 'amd64', '--out', 'rsrc', '--icon', ICON, '--manifest', 'gui',
      '--product-name', 'TorrentGlide', '--file-description', 'TorrentGlide setup', '--original-filename', EXE,
      '--product-version', VERSION, '--file-version', VERSION], { cwd: work })
    run(['go', 'build', '-trimpath', '-ldflags', '-H windowsgui -s -w -buildid=', '-o', join(DIST, EXE), '.'], {
      cwd: work,
      env: { GOOS: 'windows', GOARCH: 'amd64', CGO_ENABLED: '0' },
    })
  } finally {
    rmSync(work, { recursive: true, force: true })
  }
}

async function main() {
  // --exe-only: the .exe alone, on any system with Go (the GitHub workflow
  // that has SignPath sign it runs this on Linux).
  const exeOnly = process.argv.includes('--exe-only')
  const signed = !exeOnly && !process.argv.includes('--unsigned')
  if (!exeOnly && process.platform !== 'darwin') {
    throw new Error('build: the .pkg needs pkgbuild and productbuild, so this runs on macOS (or build --exe-only)')
  }
  if (Bun.spawnSync(['go', 'version']).exitCode !== 0) throw new Error('build: Go is needed (https://go.dev/dl/)')
  if (signed) {
    // Fail before downloading anything.
    identity('Application', 'TORRENTGLIDE_SIGN_APP')
    identity('Installer', 'TORRENTGLIDE_SIGN_INSTALLER')
  }
  const tag = rqbitTag()
  mkdirSync(DIST, { recursive: true })

  if (!exeOnly) {
    say(`macOS: ${PKG} with rqbit ${tag}${signed ? '' : ' (unsigned)'}`)
    buildPkg(await rqbit(tag, 'rqbit-osx-universal'), signed)
  }
  say(`Windows: ${EXE} with rqbit ${tag} (unsigned)`)
  buildExe(await rqbit(tag, 'rqbit.exe'))

  for (const name of exeOnly ? [EXE] : [PKG, EXE]) {
    const bytes = readFileSync(join(DIST, name))
    const sha = new Bun.CryptoHasher('sha256').update(bytes).digest('hex')
    console.log(`  ${name.padEnd(24)} ${(bytes.length / 1048576).toFixed(1).padStart(5)} MB  ${sha}`)
  }
  console.log('TorrentGlide bundles them: build it now (npm run ext:build).')
}

if (import.meta.main) {
  try {
    await main()
  } catch (error) {
    console.error(error instanceof Error ? error.message : error)
    process.exit(1)
  }
}
