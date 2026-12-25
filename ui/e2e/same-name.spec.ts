import { expect, test } from '@playwright/test'
import { click, feature, load, shot } from './helpers'

test('existing files are kept, skipped or replaced as chosen', async ({ page }) => {
  await load(page, 'lang=en')
  const queue = page.locator('dialog[data-feature="queue.show"]'),
    policy = feature(page, 'export.same-name'),
    effect = feature(page, 'export.same-name.effect'),
    enqueue = feature(page, 'export.enqueue')
  const open = () => page.keyboard.press('Control+Shift+e')
  await open()
  await expect(policy).toHaveValue('rename')
  await expect(effect).toHaveText('No file with these names yet')
  await expect(feature(page, 'export.space')).toContainText('GB free')
  await click(page, 'export.enqueue')
  await click(page, 'queue.show')
  await expect(queue).toContainText('Complete')
  await page.keyboard.press('Escape')

  await open()
  await expect(effect).toHaveText('Numbered names: 1')
  await policy.selectOption('skip')
  await expect(effect).toContainText('nothing to export')
  await expect(enqueue).toBeDisabled()
  await policy.selectOption('replace')
  await expect(effect).toHaveText('Existing files replaced: 1')
  await expect(enqueue).toBeEnabled()
  await effect.scrollIntoViewIfNeeded()
  await shot(page, 'export-same-name')
  // Another name is free again.
  await feature(page, 'export.suffix').fill('-print')
  await expect(effect).toHaveText('No file with these names yet')
  await feature(page, 'export.suffix').fill('-JNL')
  await expect(effect).toHaveText('Existing files replaced: 1')
  await enqueue.click()
  await click(page, 'queue.show')
  await expect(queue.locator('strong')).toHaveCount(2)
  await expect(queue).not.toContainText('-JNL-2.jpg')
  await expect(queue).toContainText('2/2')
  await page.keyboard.press('Escape')
  // The choice is remembered.
  await open()
  await expect(policy).toHaveValue('replace')
})

test('a file that appears before its turn is skipped in the queue', async ({ page }) => {
  await load(page, 'lang=en&taken')
  await page.keyboard.press('Control+Shift+e')
  await feature(page, 'export.same-name').selectOption('skip')
  await click(page, 'export.enqueue')
  await click(page, 'queue.show')
  await expect(feature(page, 'queue.skipped')).toHaveText('Skipped, file exists')
  await shot(page, 'queue-skipped')
  await page.keyboard.press('Escape')
  // It is no export of this photo.
  await page.locator('[data-feature="inspector.info"]').click()
  await expect(feature(page, 'inspector.info.exported')).toContainText('Not exported')
})

test('a full disk is announced but does not stop the export', async ({ page }) => {
  await load(page, 'lang=en&full')
  await page.keyboard.press('Control+Shift+e')
  await expect(feature(page, 'export.space')).toContainText('The disk may be too full')
  await feature(page, 'export.space').scrollIntoViewIfNeeded()
  await shot(page, 'export-full')
  await expect(feature(page, 'export.enqueue')).toBeEnabled()
})
