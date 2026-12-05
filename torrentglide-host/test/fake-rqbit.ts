#!/usr/bin/env bun
/**
 * Stands in for rqbit in host.test.ts, copied to where install.sh puts
 * rqbit. `--version` says 9.1.0; `--http-api-listen-addr <addr> server start
 * <folder>` answers `GET /` on that address as rqbit does, and writes what it
 * was started with to $HOME/fake-rqbit.json.
 */

import { writeFileSync } from 'node:fs'
import { join } from 'node:path'

const args = process.argv.slice(2)
if (args[0] === '--version') {
  console.log('rqbit 9.1.0')
  process.exit(0)
}
const addr = args[args.indexOf('--http-api-listen-addr') + 1] ?? '127.0.0.1:3030'
const port = Number(addr.slice(addr.lastIndexOf(':') + 1))
Bun.serve({
  hostname: addr.slice(0, addr.lastIndexOf(':')).replace(/^\[|\]$/g, ''),
  port,
  fetch: () => Response.json({ apis: {}, server: 'rqbit', version: '9.1.0' }),
})
writeFileSync(
  join(process.env.HOME!, 'fake-rqbit.json'),
  JSON.stringify({ args, pid: process.pid, env: { RUST_LOG: process.env.RUST_LOG, NO_COLOR: process.env.NO_COLOR } }),
)
