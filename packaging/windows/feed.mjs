// Offline only. Production signing stays on the release Mac. No private key
// leaves Keychain and no key is created implicitly. Tests use ephemeral keys.
import { createHash, createPublicKey, generateKeyPairSync, sign, verify } from 'node:crypto'
import { execFileSync } from 'node:child_process'
import { readFileSync, mkdirSync, writeFileSync, renameSync } from 'node:fs'
import { basename, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const root = fileURLToPath(new URL('../../', import.meta.url))
const source = file => readFileSync(join(root, file), 'utf8')
const macSign = (...args) => execFileSync('xcrun', ['swift', join(root, 'scripts/update-signing.swift'), ...args],
  { encoding: 'utf8' }).trim()

/** Reads the installer's checksum sidecar and version resource without signing anything. */
export function inspectInstaller(path) {
  const data = readFileSync(path)
  const sha256 = createHash('sha256').update(data).digest('hex')
  if (readFileSync(path + '.sha256', 'utf8').trim() !== sha256 + ' *' + basename(path))
    throw Error('Installer does not match its SHA-256 sidecar')
  const version = source('VERSION').trim()
  const prefix = Buffer.from('VS_VERSION_INFO\0', 'utf16le')
  const offset = data.indexOf(prefix)
  const fixed = (offset + prefix.length + 3) & ~3
  if (data.readUInt16LE(0) !== 0x5a4d || offset < 0 || data.readUInt32LE(fixed) !== 0xfeef04bd ||
      !data.includes(Buffer.from('JiGuang Negative Lab Setup', 'utf16le')))
    throw Error('Expected a JNL Windows installer with a version resource')
  const [minor, major, build, patch] = [8, 10, 12, 14].map(n => data.readUInt16LE(fixed + n))
  if ([major, minor, patch].join('.') !== version || !build || !data.length || data.length > 536870912)
    throw Error('Invalid installer version, build or size')
  const archive = 'JiGuang-Negative-Lab-' + version + '-' + build + '-Windows-x64.exe'
  return { data, sha256, version, build, archive }
}

/** The Windows app, the Mac app and the release Keychain must share one update key. */
export function releaseKey() {
  const embedded = source('Sources/JNLWindowsUpdate/Signature.swift').match(/static let publicKey = "([^"]+)"/)?.[1]
  const expected = source('Sources/JNLApp/Services/UpdateInstaller.swift').match(/static let publicKey = "([^"]+)"/)?.[1]
  if (!embedded || embedded !== expected || macSign('public-key') !== embedded)
    throw Error('The platform and Keychain public keys must agree')
  return embedded
}

export function makeFeed(path, directory, { test = false, notes } = {}) {
  const { data, sha256, version, build, archive } = inspectInstaller(path)
  let key, signature
  if (test) {
    const pair = generateKeyPairSync('ed25519')
    key = pair.publicKey
    signature = sign(null, data, pair.privateKey)
  } else {
    const embedded = releaseKey()
    key = createPublicKey({ format: 'jwk', key: { kty: 'OKP', crv: 'Ed25519', x: Buffer.from(embedded, 'base64').toString('base64url') } })
    signature = Buffer.from(macSign('sign', resolve(path)), 'base64')
  }
  if (!verify(null, data, key, signature)) throw Error('Signature verification failed')
  const manifest = { version, build, minimumSystemVersion: '10.0.17763', archive, length: data.length, sha256,
    signature: signature.toString('base64'), notes }
  mkdirSync(directory, { recursive: true })
  writeFileSync(join(directory, archive), data, { flag: 'wx' })
  writeFileSync(join(directory, 'update.json.tmp'), JSON.stringify(manifest, null, 2) + '\n', { flag: 'wx' })
  renameSync(join(directory, 'update.json.tmp'), join(directory, 'update.json'))
  return { manifest, key: Buffer.from(key.export({ format: 'jwk' }).x, 'base64url').toString('base64') }
}

if (resolve(process.argv[1]) === fileURLToPath(import.meta.url)) try {
  const [command, ...rest] = process.argv.slice(2)
  if (command === 'inspect' && rest.length === 1) {
    const { sha256, version, build, archive } = inspectInstaller(rest[0])
    console.log(JSON.stringify({ version, build, sha256, archive }))
  } else if (command === 'key' && rest.length === 0) {
    console.log(releaseKey())
  } else {
    const [file, directory, notes] = [command, ...rest]
    if (!file || !directory)
      throw Error('Usage: node packaging/windows/feed.mjs (inspect installer.exe | key | installer.exe output-dir [notes.txt])')
    const { manifest } = makeFeed(file, directory, { notes: notes && readFileSync(notes, 'utf8') })
    console.log('Created negative-lab-windows/update.json locally for', manifest.archive)
  }
} catch (error) {
  console.error('feed.mjs: ' + error.message)
  process.exitCode = 1
}
