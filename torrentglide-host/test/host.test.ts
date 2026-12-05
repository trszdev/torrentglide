import { afterEach, describe, expect, test } from 'bun:test'
import { spawn } from 'node:child_process'
import { chmodSync, copyFileSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, realpathSync, rmSync } from 'node:fs'
import { createSocket } from 'node:dgram'
import { connect, createServer } from 'node:net'
import { networkInterfaces, tmpdir } from 'node:os'
import { dirname, join } from 'node:path'

// install.sh --host-only in a throwaway HOME, then its host spoken to as a
// browser does: 4 bytes of length, JSON, on a stdin that stays open. rqbit
// is fake-rqbit.ts, on a free port.
const script = join(import.meta.dir, '../install.sh')
const fake = join(import.meta.dir, 'fake-rqbit.ts')
const CHROME_ORIGIN = 'chrome-extension://ankgbfpkdlajgojmgijifehjbkfekhpb/'
const HOST = 'io.github.torrentglide'
const read = (path: string) => readFileSync(join(import.meta.dir, path), 'utf8')
/** The Firefox add-on's id, which the host's Firefox manifest lets in. */
const GECKO_ID = /gecko: \{ id: '([^']+)'/.exec(read('../../range-torrent-extension/wxt.config.ts'))?.[1]

const mac = process.platform === 'darwin'
/** Where install.sh puts things in `home`, and the folders that say a browser is installed. */
function paths(home: string) {
  const support = join(home, 'Library/Application Support')
  return mac
    ? {
        app: join(support, 'TorrentGlide'),
        chrome: join(support, 'Google/Chrome'),
        chromeManifest: join(support, 'Google/Chrome/NativeMessagingHosts', `${HOST}.json`),
        edge: join(support, 'Microsoft Edge'),
        firefox: join(support, 'Firefox'),
        firefoxManifest: join(support, 'Mozilla/NativeMessagingHosts', `${HOST}.json`),
      }
    : {
        app: join(home, '.local/share/torrentglide'),
        chrome: join(home, '.config/google-chrome'),
        chromeManifest: join(home, '.config/google-chrome/NativeMessagingHosts', `${HOST}.json`),
        edge: join(home, '.config/microsoft-edge'),
        firefox: join(home, '.mozilla'),
        firefoxManifest: join(home, '.mozilla/native-messaging-hosts', `${HOST}.json`),
      }
}

const env = (home: string) => ({
  // fake-rqbit.ts runs with bun, wherever this one is.
  PATH: `${dirname(process.execPath)}:/usr/bin:/bin:/usr/sbin:/sbin`,
  HOME: home,
})

function install(home: string, ...args: string[]) {
  const result = Bun.spawnSync(['sh', script, ...args], { env: env(home) })
  return { code: result.exitCode, out: result.stdout.toString() + result.stderr.toString() }
}

type Reply = Record<string, unknown>

/**
 * Sends one message to the host and reads its answer. The host gets a
 * process group of its own, as browsers start it, and the group is killed
 * once it has answered, as a browser may.
 */
function ask(home: string, message: object): Promise<Reply> {
  const host = join(paths(home).app, 'torrentglide-host')
  const child = spawn(host, [CHROME_ORIGIN], { env: env(home), detached: true, stdio: ['pipe', 'pipe', 'inherit'] })
  const body = Buffer.from(JSON.stringify(message))
  const length = Buffer.alloc(4)
  length.writeUInt32LE(body.length)
  child.stdin.write(Buffer.concat([length, body]))
  return new Promise((resolve, reject) => {
    let out = Buffer.alloc(0)
    child.stdout.on('data', (chunk: Buffer) => {
      out = Buffer.concat([out, chunk])
      if (out.length < 4 || out.length < 4 + out.readUInt32LE(0)) return
      child.stdin.end()
      try {
        process.kill(-child.pid!, 'SIGKILL')
      } catch {}
      resolve(JSON.parse(out.subarray(4, 4 + out.readUInt32LE(0)).toString()))
    })
    child.on('error', reject)
    child.on('exit', () => setTimeout(() => reject(new Error(`the host exited without an answer: ${out}`)), 100))
  })
}

async function freePort(): Promise<number> {
  const server = createServer()
  await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve))
  const { port } = server.address() as { port: number }
  await new Promise((resolve) => server.close(resolve))
  return port
}

function isFree(port: number): Promise<boolean> {
  const server = createServer()
  return new Promise((resolve) => {
    server.once('error', () => resolve(false))
    server.listen(port, '127.0.0.1', () => server.close(() => resolve(true)))
  })
}

/**
 * A TV on every network this computer is on: SSDP on 239.255.255.250:1900,
 * answering a search where it came from with a LOCATION on that address.
 * Null where the group can't be joined.
 */
async function fakeTv(): Promise<{ addresses: string[]; searches: string[]; close(): void } | null> {
  const addresses = Object.values(networkInterfaces())
    .flatMap((list) => list ?? [])
    .filter((i) => i.family === 'IPv4' && !i.internal)
    .map((i) => i.address)
    .sort()
  if (!addresses.length) return null
  const socket = createSocket({ type: 'udp4', reuseAddr: true })
  const searches: string[] = []
  socket.on('message', (message, from) => {
    const text = message.toString()
    if (!text.startsWith('M-SEARCH * HTTP/1.1\r\n')) return
    searches.push(text)
    const reply = [
      'HTTP/1.1 200 OK',
      'CACHE-CONTROL: max-age=1800',
      'EXT:',
      `LOCATION: http://${from.address}:49152/description.xml`,
      'SERVER: Linux/5 UPnP/1.0 FakeTV/1',
      'ST: urn:schemas-upnp-org:device:MediaRenderer:1',
      'USN: uuid:fake-tv::urn:schemas-upnp-org:device:MediaRenderer:1',
      '',
      '',
    ].join('\r\n')
    socket.send(reply, from.port, from.address)
  })
  try {
    await new Promise<void>((resolve, reject) => {
      socket.once('error', reject)
      socket.bind(1900, resolve)
    })
    for (const address of addresses) socket.addMembership('239.255.255.250', address)
  } catch {
    socket.close()
    return null
  }
  return { addresses, searches, close: () => socket.close() }
}

const HASH = '7d4a070ac2bb74f7f4e3c574128b8eec4f747081'

/**
 * rqbit as the TV relay meets it, on 127.0.0.1 at a port whose relay port
 * (10 above) is free. It answers as rqbit's hyper does, header names in
 * lowercase: stream 0 with 5 bytes, stream 1 with bytes that never end. It
 * keeps each request's head, and counts the connections that closed.
 */
async function rawRqbit() {
  const requests: string[] = []
  let closed = 0
  const server = createServer((socket) => {
    let head = ''
    socket.on('error', () => {})
    socket.on('close', () => closed++)
    socket.on('data', (chunk: Buffer) => {
      if (head.includes('\r\n\r\n')) return
      head += chunk.toString('latin1')
      if (!head.includes('\r\n\r\n')) return
      requests.push(head)
      if (head.includes('/stream/1')) {
        socket.write('HTTP/1.1 200 OK\r\ncontent-type: video/mp4\r\ncontent-length: 1000000000\r\n\r\n')
        const timer = setInterval(() => socket.write(Buffer.alloc(1024)), 20)
        socket.on('close', () => clearInterval(timer))
      } else {
        const head = 'HTTP/1.1 206 Partial Content\r\naccept-ranges: bytes\r\ncontent-type: video/mp4\r\ncontent-length: 5\r\ncontent-range: bytes 0-4/5\r\n'
        socket.end(requests.at(-1)!.startsWith('HEAD ') ? `${head}\r\n` : `${head}\r\nhello`)
      }
    })
  })
  let port = 0
  for (;;) {
    await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve))
    port = (server.address() as { port: number }).port
    if (port + 10 <= 65535 && (await isFree(port + 10))) break
    await new Promise((resolve) => server.close(resolve))
  }
  return { port, requests, closed: () => closed, close: () => server.close() }
}

/** All of the answer to `request`, sent as it is, once the connection closes. */
function rawRequest(host: string, port: number, request: string): Promise<string> {
  return new Promise((resolve, reject) => {
    let answer = ''
    const socket = connect(port, host, () => socket.write(request))
    socket.on('data', (chunk: Buffer) => (answer += chunk.toString('latin1')))
    socket.on('close', () => resolve(answer))
    socket.on('error', reject)
  })
}

/** This computer's address on a network, as a TV reaches it; loopback without one. */
function lanAddress(): string {
  const found = Object.values(networkInterfaces())
    .flatMap((list) => list ?? [])
    .find((i) => i.family === 'IPv4' && !i.internal)
  return found?.address ?? '127.0.0.1'
}

async function until(done: () => boolean): Promise<void> {
  for (let i = 0; i < 100 && !done(); i++) await Bun.sleep(50)
  expect(done()).toBe(true)
}

const homes: string[] = []
const pids: number[] = []
afterEach(() => {
  for (const pid of pids.splice(0)) {
    try {
      process.kill(pid)
    } catch {}
  }
  for (const home of homes.splice(0)) {
    // The TV relays its host started.
    Bun.spawnSync(['pkill', '-f', join(paths(home).app, 'torrentglide-relay')])
    rmSync(home, { recursive: true, force: true })
  }
})

/** A HOME with Chrome and Firefox (their folders), and the host installed in it. */
function setup({ rqbit = true } = {}) {
  const home = realpathSync(mkdtempSync(join(tmpdir(), 'tg-host-')))
  homes.push(home)
  const p = paths(home)
  mkdirSync(p.chrome, { recursive: true })
  mkdirSync(p.firefox, { recursive: true })
  const installed = install(home, '--host-only')
  if (rqbit) {
    copyFileSync(fake, join(p.app, 'rqbit'))
    chmodSync(join(p.app, 'rqbit'), 0o755)
  }
  return { home, p, installed }
}

/** What fake-rqbit.ts was started with, once it has started. */
async function started(home: string): Promise<{ args: string[]; pid: number; env: Record<string, string> }> {
  const file = join(home, 'fake-rqbit.json')
  for (let i = 0; i < 50 && !existsSync(file); i++) await Bun.sleep(100)
  const record = JSON.parse(readFileSync(file, 'utf8'))
  pids.push(record.pid)
  return record
}

describe('install.sh --host-only', () => {
  test('writes the host and its manifests for the browsers there are, and nothing else', () => {
    const { p, installed } = setup({ rqbit: false })
    expect(installed.code).toBe(0)
    expect(installed.out).toContain(`installed the native messaging host ${HOST} for Chrome, Firefox`)
    const host = join(p.app, 'torrentglide-host')
    expect(JSON.parse(readFileSync(p.chromeManifest, 'utf8'))).toEqual({
      name: HOST,
      description: 'TorrentGlide: starts the torrent service (rqbit)',
      path: host,
      type: 'stdio',
      allowed_origins: [CHROME_ORIGIN],
    })
    expect(JSON.parse(readFileSync(p.firefoxManifest, 'utf8'))).toMatchObject({ name: HOST, path: host, allowed_extensions: [GECKO_ID] })
    // No browser folder, no manifest; no rqbit downloaded.
    expect(existsSync(p.edge)).toBe(false)
    expect(existsSync(join(p.app, 'rqbit'))).toBe(false)
  })
})

// Binding 127.0.0.1 can succeed beside a server on 0.0.0.0 (macOS): nothing may answer either.
const free3030 =
  (await isFree(3030)) &&
  !(await fetch('http://127.0.0.1:3030/', { signal: AbortSignal.timeout(1_000) }).then(
    () => true,
    () => false,
  ))

describe('the host', () => {
  test('ping: its version, and the installed rqbit’s', async () => {
    const { home, p } = setup({ rqbit: false })
    expect(await ask(home, { type: 'ping' })).toEqual({ ok: true, host: '1.2.0', rqbit: null })
    copyFileSync(fake, join(p.app, 'rqbit'))
    chmodSync(join(p.app, 'rqbit'), 0o755)
    expect(await ask(home, { type: 'ping' })).toEqual({ ok: true, host: '1.2.0', rqbit: '9.1.0' })
  })

  test('start: rqbit server start <Downloads> on the page’s port, outliving the host; then it is already running', async () => {
    const { home, p } = setup()
    const port = await freePort()
    const url = `http://localhost:${port}`
    expect(await ask(home, { type: 'start', url })).toEqual({ ok: true, started: true, version: '9.1.0' })
    const rqbit = await started(home)
    // Not 3030: a peer port, a session and DHT of its own, so it runs beside the rqbit on 3030.
    expect(rqbit.args).toEqual([
      '--http-api-listen-addr',
      `127.0.0.1:${port}`,
      '--listen-port',
      String(port + 1210 <= 65535 ? port + 1210 : port - 1210),
      '--disable-dht-persistence',
      'server',
      'start',
      '--persistence-location',
      join(p.app, 'sessions', String(port)),
      join(home, 'Downloads'),
    ])
    expect(rqbit.env).toEqual({ RUST_LOG: 'info,rqbit=warn', NO_COLOR: '1' })
    expect(existsSync(join(home, 'Downloads'))).toBe(true)
    // The host's process group is gone (ask() kills it); rqbit isn't in it.
    expect(await (await fetch(`http://127.0.0.1:${port}/`)).json()).toMatchObject({ server: 'rqbit', version: '9.1.0' })
    expect(await ask(home, { type: 'start', url })).toEqual({ ok: true, started: false, version: '9.1.0' })
  })

  // Needs 3030 free: whatever answers there (your own rqbit) is left alone, and nothing starts.
  test.skipIf(!free3030)('start on 3030: rqbit’s own peer port, session and DHT, as before', async () => {
    const { home } = setup()
    expect(await ask(home, { type: 'start', url: 'http://localhost:3030' })).toMatchObject({ ok: true, started: true })
    const rqbit = await started(home)
    expect(rqbit.args).toEqual(['--http-api-listen-addr', '127.0.0.1:3030', 'server', 'start', join(home, 'Downloads')])
  })

  test('start leaves alone what else answers there: another rqbit is running, anything else is port-taken', async () => {
    const { home } = setup()
    const other = Bun.serve({ hostname: '127.0.0.1', port: 0, fetch: () => new Response('hello') })
    const rqbit = Bun.serve({ hostname: '127.0.0.1', port: 0, fetch: () => Response.json({ server: 'rqbit', version: '9.0.1' }) })
    try {
      expect(await ask(home, { type: 'start', url: `http://127.0.0.1:${other.port}` })).toMatchObject({ ok: false, error: 'port-taken' })
      // A start with the lan of host 1.1.0 is the same start.
      expect(await ask(home, { type: 'start', url: `http://127.0.0.1:${rqbit.port}`, lan: true })).toEqual({ ok: true, started: false, version: '9.0.1' })
    } finally {
      other.stop(true)
      rqbit.stop(true)
    }
    expect(existsSync(join(home, 'fake-rqbit.json'))).toBe(false)
  })

  test('start refuses an address on another computer, and says when rqbit is missing', async () => {
    const { home, p } = setup()
    expect(await ask(home, { type: 'start', url: 'http://192.168.1.5:3030' })).toMatchObject({ ok: false, error: 'bad-url' })
    rmSync(join(p.app, 'rqbit'))
    expect(await ask(home, { type: 'start', url: `http://127.0.0.1:${await freePort()}` })).toMatchObject({ ok: false, error: 'no-rqbit' })
  })


  test('discover: the MediaRenderers that answer the M-SEARCH, with the address it went out from', async () => {
    const { home } = setup()
    const tv = await fakeTv()
    if (!tv) return console.warn('skipped: nothing can join 239.255.255.250:1900 here')
    try {
      const reply = (await ask(home, { type: 'discover' })) as { ok: boolean; devices: { location: string; usn: string; address: string }[] }
      expect(reply.ok).toBe(true)
      // Real TVs on the network answer too.
      const ours = reply.devices.filter((device) => device.usn.startsWith('uuid:fake-tv:'))
      // One search per address this computer has, each answered.
      expect(ours.map((device) => device.address).sort()).toEqual(tv.addresses)
      for (const device of ours) {
        expect(device).toEqual({
          location: `http://${device.address}:49152/description.xml`,
          usn: 'uuid:fake-tv::urn:schemas-upnp-org:device:MediaRenderer:1',
          server: 'Linux/5 UPnP/1.0 FakeTV/1',
          address: device.address,
        })
      }
      // Other programs search the network too: ours is among them.
      expect(tv.searches.some((search) => search.includes('ST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n'))).toBe(true)
    } finally {
      tv.close()
    }
  })

  test('an unknown message gets an error, not silence', async () => {
    const { home } = setup()
    expect(await ask(home, { type: 'nope' })).toMatchObject({ ok: false, error: 'unknown-type' })
  })
})

describe('the TV relay', () => {
  test('passes reads of rqbit’s files on, from every network, header names capitalized; nothing else of rqbit', async () => {
    const { home } = setup()
    const rqbit = await rawRqbit()
    try {
      const url = `http://localhost:${rqbit.port}`
      const relay = rqbit.port + 10
      expect(await ask(home, { type: 'relay', url })).toEqual({ ok: true, port: relay, started: true })
      // It outlived the host (ask kills its group), and says what it is.
      expect(await (await fetch(`http://127.0.0.1:${relay}/`)).json()).toEqual({ server: 'torrentglide-relay', rqbit: `127.0.0.1:${rqbit.port}` })

      const path = `/torrents/${HASH}/stream/0/Show.S01E01.mkv`
      const request = [
        `GET ${path} HTTP/1.1`,
        'Host: tv',
        'Range: bytes=0-',
        'User-Agent: TV',
        'Cookie: a=b',
        'getcontentFeatures.dlna.org: 1',
        'transferMode.dlna.org: Streaming',
        'Connection: keep-alive',
      ]
      expect(await rawRequest(lanAddress(), relay, request.join('\r\n') + '\r\n\r\n')).toBe(
        [
          'HTTP/1.1 206 Partial Content',
          'Accept-Ranges: bytes',
          'Content-Type: video/mp4',
          'Content-Length: 5',
          'Content-Range: bytes 0-4/5',
          'transferMode.dlna.org: Streaming',
          'contentFeatures.dlna.org: DLNA.ORG_OP=01;DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000',
          'Connection: close',
          '',
          'hello',
        ].join('\r\n'),
      )
      // rqbit gets the read alone, one per connection.
      expect(rqbit.requests).toEqual([`GET ${path} HTTP/1.1\r\nHost: 127.0.0.1:${rqbit.port}\r\nRange: bytes=0-\r\nUser-Agent: TV\r\nConnection: close\r\n\r\n`])

      // HEAD too; the rest of rqbit's API isn't there.
      expect((await fetch(`http://127.0.0.1:${relay}${path}`, { method: 'HEAD' })).status).toBe(206)
      expect((await fetch(`http://127.0.0.1:${relay}/torrents`)).status).toBe(404)
      expect((await fetch(`http://127.0.0.1:${relay}/torrents/${HASH}/stats/v1`)).status).toBe(404)
      expect((await fetch(`http://127.0.0.1:${relay}${path}`, { method: 'POST' })).status).toBe(405)
      expect(rqbit.requests).toHaveLength(2)

      // Already running: left as it is.
      expect(await ask(home, { type: 'relay', url })).toEqual({ ok: true, port: relay, started: false })
    } finally {
      rqbit.close()
    }
  })

  test('a TV that hangs up ends rqbit’s read; stop ends the relay and the reads it passes on', async () => {
    const { home } = setup()
    const rqbit = await rawRqbit()
    try {
      const url = `http://127.0.0.1:${rqbit.port}`
      const relay = rqbit.port + 10
      await ask(home, { type: 'relay', url })
      /** A read that never ends, once rqbit's first bytes came. */
      const endless = async () => {
        const socket = connect(relay, '127.0.0.1')
        socket.on('error', () => {})
        socket.write(`GET /torrents/${HASH}/stream/1 HTTP/1.1\r\n\r\n`)
        await new Promise((resolve) => socket.once('data', resolve))
        return socket
      }
      ;(await endless()).destroy()
      await until(() => rqbit.closed() === 1)

      const read = await endless()
      const ended = new Promise((resolve) => read.on('close', resolve))
      expect(await ask(home, { type: 'relay', url, stop: true })).toEqual({ ok: true, stopped: true })
      await ended
      await until(() => rqbit.closed() === 2)
      await expect(fetch(`http://127.0.0.1:${relay}/`)).rejects.toThrow()
      expect(await ask(home, { type: 'relay', url, stop: true })).toEqual({ ok: true, stopped: false })
    } finally {
      rqbit.close()
    }
  })

  test('port-taken when something else is on its port; bad-url off this computer', async () => {
    const { home } = setup()
    const other = Bun.serve({ hostname: '127.0.0.1', port: 0, fetch: () => new Response('hello') })
    try {
      expect(await ask(home, { type: 'relay', url: `http://127.0.0.1:${other.port - 10}` })).toMatchObject({ ok: false, error: 'port-taken' })
    } finally {
      other.stop(true)
    }
    expect(await ask(home, { type: 'relay', url: 'http://192.168.1.5:3030' })).toMatchObject({ ok: false, error: 'bad-url' })
  })
})

test('both installers let in the extension’s own ids', () => {
  const chromeId = /CHROME_WEB_STORE_ID = '([a-p]{32})'/.exec(read('../../range-torrent-extension/src/services/review.ts'))?.[1]
  expect(`chrome-extension://${chromeId}/`).toBe(CHROME_ORIGIN)
  expect(GECKO_ID).toStartWith('@')
  const sh = read('../install.sh')
  const ps1 = read('../install.ps1')
  expect(sh).toContain(`chrome_origin=${CHROME_ORIGIN}\n`)
  expect(sh).toContain(`firefox_id=${GECKO_ID}\n`)
  expect(ps1).toContain(`$ChromeOrigin = '${CHROME_ORIGIN}'`)
  expect(ps1).toContain(`$FirefoxId = '${GECKO_ID}'`)
  expect(ps1).toContain(`$HostName = '${HOST}'`)
})

/** A full install with --rqbit (what the installers do) in a HOME with Chrome and Edge, rqbit on a free port. */
async function fullInstall() {
  const home = realpathSync(mkdtempSync(join(tmpdir(), 'tg-host-')))
  homes.push(home)
  const p = paths(home)
  mkdirSync(p.chrome, { recursive: true })
  mkdirSync(p.edge, { recursive: true })
  const port = await freePort()
  const run = (...args: string[]) => {
    const result = Bun.spawnSync(['sh', script, ...args], { env: { ...env(home), TORRENTGLIDE_URL: `http://127.0.0.1:${port}` } })
    return { code: result.exitCode, out: result.stdout.toString() + result.stderr.toString() }
  }
  return { home, p, port, run }
}

describe('install.sh --rqbit <file> (the installers)', () => {
  test('installs that rqbit and the host, starts rqbit, and adds nothing to the browsers', async () => {
    const { home, p, port, run } = await fullInstall()
    const result = run('--rqbit', fake)
    expect(result.code).toBe(0)
    expect(result.out).not.toContain('downloading')
    expect(readFileSync(join(p.app, 'rqbit'), 'utf8')).toBe(readFileSync(fake, 'utf8'))
    expect(existsSync(p.chromeManifest)).toBe(true)
    const rqbit = await started(home)
    expect(rqbit.args.slice(0, 2)).toEqual(['--http-api-listen-addr', `127.0.0.1:${port}`])
    // The browsers' folders get the host's manifest, and nothing that installs an extension.
    for (const folder of [p.chrome, p.edge]) {
      expect(readdirSync(folder).filter((name) => name !== 'NativeMessagingHosts')).toEqual([])
    }

    // Again: the same file is already there, and rqbit already runs.
    const again = run('--rqbit', fake)
    expect(again.code).toBe(0)
    expect(again.out).toContain('rqbit 9.1.0 is already installed')
    expect(again.out).toContain('is already running')
  })

  test('refuses a file that is not there', async () => {
    const { run } = await fullInstall()
    const result = run('--rqbit', '/nonexistent/rqbit')
    expect(result.code).not.toBe(0)
    expect(result.out).toContain("there's no rqbit at /nonexistent/rqbit")
    expect(run('--rqbit').code).not.toBe(0)
  })
})

describe('install.sh --uninstall', () => {
  test('stops its rqbit and TV relay, and removes the host, the manifests and rqbit; downloads stay', async () => {
    const { home, p } = setup()
    const port = await freePort()
    await ask(home, { type: 'start', url: `http://127.0.0.1:${port}` })
    const { pid } = await started(home)
    expect(await ask(home, { type: 'relay', url: `http://127.0.0.1:${port}` })).toMatchObject({ ok: true, started: true })
    const result = install(home, '--uninstall')
    expect(result.code).toBe(0)
    expect(result.out).toContain(`stopped rqbit (pid ${pid})`)
    expect(result.out).toContain('stopped the TV relay')
    await Bun.sleep(200)
    await expect(fetch(`http://127.0.0.1:${port + 10}/`)).rejects.toThrow()
    expect(existsSync(p.chromeManifest)).toBe(false)
    expect(existsSync(p.firefoxManifest)).toBe(false)
    expect(existsSync(p.app)).toBe(false)
    expect(existsSync(join(home, 'Downloads'))).toBe(true)
    await expect(fetch(`http://127.0.0.1:${port}/`)).rejects.toThrow()
  })

  test('--help, and an unknown option is refused', () => {
    const home = realpathSync(mkdtempSync(join(tmpdir(), 'tg-host-')))
    homes.push(home)
    expect(install(home, '--help')).toMatchObject({ code: 0 })
    expect(install(home, '--help').out).toContain('--host-only')
    expect(install(home, '--nope').code).not.toBe(0)
  })
})
