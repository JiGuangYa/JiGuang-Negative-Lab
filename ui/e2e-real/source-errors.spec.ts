import { test, expect } from '@playwright/test'
import { chmodSync, copyFileSync, readFileSync, truncateSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { confirm, negative, project, run, sandbox, windows } from './host'

test.skip(!windows, 'WIC, LibRaw and Windows paths')

// A valid 108 MP uncompressed RGB TIFF. Extending the file supplies the
// black strip without a 648 MB allocation in the test driver.
function largeTIFF(file: string) {
  const w = 12000,
    h = 9000
  const header = Buffer.alloc(140)
  header.write('II')
  header.writeUInt16LE(42, 2)
  header.writeUInt32LE(8, 4)
  header.writeUInt16LE(10, 8)
  const tags = [
    [256, 4, w],
    [257, 4, h],
    [258, 3, 134, 3],
    [259, 3, 1],
    [262, 3, 2],
    [273, 4, 140],
    [277, 3, 3],
    [278, 4, h],
    [279, 4, w * h * 6],
    [284, 3, 1],
  ]
  tags.forEach(([id, type, value, count = 1], i) => {
    const p = 10 + i * 12
    header.writeUInt16LE(id, p)
    header.writeUInt16LE(type, p + 2)
    header.writeUInt32LE(count, p + 4)
    header.writeUInt32LE(value, p + 8)
  })
  for (let i = 134; i < 140; i += 2) header.writeUInt16LE(16, i)
  writeFileSync(file, header)
  truncateSync(file, 140 + w * h * 6)
}

for (const name of ['zero.tif', 'corrupt.CR3', 'truncated.tif', '108mp.tif']) {
  test('explain ' + name + ' and recover on a valid import', async () => {
    const root = sandbox()
    const file = join(root, name)
    if (name === '108mp.tif') largeTIFF(file)
    else if (name === 'truncated.tif') {
      const full = readFileSync(join(project, 'Tests/WindowsServices/Fixtures/rgb16.tif'))
      writeFileSync(file, full.subarray(0, Math.floor(full.length / 2)))
    } else writeFileSync(file, name === 'zero.tif' ? '' : 'damaged camera file')
    await run(root, [[file], [negative(root)]], async (page) => {
      await page.keyboard.press('Control+i')
      const alert = page.getByRole('alert')
      await expect(alert).toContainText(name)
      await expect(alert).toContainText(
        name === '108mp.tif' ? /内存上限|memory limit/ : /无法读取|Cannot read/,
      )
      await confirm(page)
      await page.keyboard.press('Control+i')
      await expect(page.locator('main canvas').first()).toHaveJSProperty('width', 1200)
    })
  })
}

for (const network of [false, true]) {
  test('read-only non-BMP scan over ' + (network ? 'SMB' : 'NTFS'), async () => {
    test.skip(network && !process.env.JNL_TEST_UNC, 'Needs the isolated test root shared over SMB')
    const root = sandbox()
    const file = join(root, '底片-🎞-𠮷.tif')
    copyFileSync(join(project, 'Tests/WindowsServices/Fixtures/rgb16.tif'), file)
    chmodSync(file, 0o444)
    try {
      const path = network ? file.replace(/^C:/i, '\\\\localhost\\C$') : file
      if (network) expect(path.startsWith('\\\\localhost\\C$')).toBe(true)
      await run(root, [[path]], async (page) => {
        await page.keyboard.press('Control+i')
        await expect(page.locator('main canvas').first()).toHaveJSProperty('width', 96)
        await expect(page.locator('body')).toContainText('底片-🎞-𠮷')
      })
    } finally {
      chmodSync(file, 0o644)
    }
  })
}
