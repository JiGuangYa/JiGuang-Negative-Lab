import { test, expect, type Page } from '@playwright/test'
import { load, tab, feature, submenu } from './helpers'

async function capture(page: Page, name: string) {
  if (process.env.STAND_SHOTS)
    await page.screenshot({ path: process.env.STAND_SHOTS + '/stand-' + name + '.png', animations: 'disabled' })
}

test('film gate crops keep the old print ratio separate and reach both pickers and the palette', async ({ page }) => {
  for (const theme of ['light', 'dark']) {
    await load(page, 'lang=en&theme=' + theme)
    await tab(page, 'frame')
    const ratio = feature(page, 'inspector.frame.ratio')
    await expect(ratio.locator('option[value=ratio6x7]')).toHaveText('7:6')
    await expect(ratio.locator('option[value=film67]')).toHaveAttribute('title', /69.5 × 56 mm/)
    await ratio.selectOption('film67')
    await expect(ratio).toHaveValue('film67')
    await ratio.click()
    await capture(page, 'formats-' + theme)
    await page.keyboard.press('Escape')
    await page.keyboard.press('Enter')
    await page.keyboard.press('Control+k')
    await page.getByRole('dialog').getByRole('searchbox').fill('XPan')
    await page.getByRole('dialog').getByRole('option', { name: /XPan/ }).click()
    await expect(ratio).toHaveValue('xpan')
  }
})

test('a saved copy stand can be chosen for new rolls, applied, undone and deleted', async ({ page }) => {
  for (const theme of ['light', 'dark']) {
    await load(page, 'lang=en&theme=' + theme)
    const open = async () => {
      await page.locator('nav button').nth(3).click()
      await submenu(page, 'copyStand').click()
      await page.getByRole('menuitem', { name: /Copy stand settings/ }).click()
    }
    await open()
    const panel = feature(page, 'rig.setup')
    await panel.getByRole('textbox').fill('35 mm')
    await panel.getByRole('combobox', { name: 'Starting preset' }).selectOption({ index: 1 })
    await panel.getByRole('button', { name: 'Save current settings' }).click()
    const next = panel.getByRole('combobox', { name: 'Use for new rolls' })
    await expect(next).toHaveValue('')
    await next.selectOption({ label: '35 mm' })
    await expect(next).not.toHaveValue('')
    await expect(panel).toContainText('Starting preset · JNL Natural Warmth')
    await capture(page, 'rig-' + theme)
    await panel.getByRole('button', { name: 'Apply to roll' }).click()
    await expect(panel).toHaveCount(0)
    await page.keyboard.press('Control+z')
    await open()
    await expect(next).not.toHaveValue('')
    await panel.getByRole('button', { name: 'Delete setup' }).click()
    await panel.getByRole('button', { name: 'Delete setup' }).click()
    await expect(next).toHaveCount(0)
    await page.keyboard.press('Escape')
  }
})

test('blank light checks show the map, compare without replacing and export', async ({ page }) => {
  for (const theme of ['light', 'dark']) {
    await load(page, 'lang=en&theme=' + theme)
    await tab(page, 'frame')
    await feature(page, 'inspector.frame.flat').click()
    const sheet = feature(page, 'rig.light')
    await expect(sheet.locator('canvas')).toBeVisible()
    await expect(sheet).toContainText('Possible flicker')
    await sheet.getByRole('button', { name: 'Compare another blank…' }).click()
    await expect(sheet).toContainText('Blank.tif')
    await sheet.getByRole('button', { name: 'Export text…' }).click()
    await expect(sheet).toContainText('Saved JNL-Light.txt')
    await capture(page, 'light-' + theme)
    await page.keyboard.press('Escape')
    await page.getByRole('button', { name: 'View light check' }).click()
    await expect(sheet).not.toContainText('Blank.tif')
    await expect(sheet).toContainText('Lightbox.tif')
    await page.keyboard.press('Escape')
  }
})

test('retakes require an explicit choice, support survey and undo, and can be skipped', async ({ page }) => {
  for (const theme of ['light', 'dark']) {
    await load(page, 'lang=en&theme=' + theme)
    const open = async () => {
      await page.locator('nav button').nth(3).click()
      await submenu(page, 'copyStand').click()
      await page.getByRole('menuitem', { name: /Find retakes/ }).click()
    }
    const sheet = feature(page, 'rig.retakes')
    const trash = sheet.getByRole('button', { name: 'Move others to Trash' })
    const cards = feature(page, 'contact.select')
    const before = await cards.count()
    await open()
    await expect(trash).toBeDisabled()
    await sheet.getByRole('button', { name: 'Compare side by side' }).click()
    await expect(feature(page, 'lightbox.survey')).toBeVisible()
    await page.keyboard.press('Escape')
    await expect(trash).toBeDisabled()
    await sheet.getByRole('button', { name: /Suggested/ }).click()
    await sheet.getByRole('combobox', { name: 'Use adjustments from' }).selectOption({ index: 1 })
    await expect(sheet).toContainText('Files on disk stay in place')
    await expect(sheet.locator('canvas[data-ready=true]')).toHaveCount(2)
    await capture(page, 'retakes-' + theme)
    await trash.click()
    await expect(sheet).toContainText('All groups reviewed')
    await page.keyboard.press('Escape')
    await page.keyboard.press('Control+z')
    await expect(cards).toHaveCount(before)
    await open()
    await sheet.getByRole('button', { name: 'Keep all' }).click()
    await expect(sheet).toContainText('All groups reviewed')
    await page.keyboard.press('Escape')
  }
})
