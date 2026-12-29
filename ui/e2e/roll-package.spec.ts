import { expect, test, type Page } from '@playwright/test'
import { click, feature, load, shot, submenu } from './helpers'

const dialog = (page: Page) => page.getByRole('alertdialog').or(page.getByRole('dialog')).last()
const answer = (page: Page, name: string) => dialog(page).getByRole('button', { name, exact: true }).click()
const status = (page: Page) => page.getByRole('status')

async function pack(page: Page) {
  await page.locator('[data-feature="library.roll"]').first().click({ button: 'right' })
  await submenu(page, 'rollOutput').click()
  await click(page, 'library.package')
}

test('a roll is packed with its originals, with progress and cancel', async ({ page }) => {
  await load(page, 'slow=300', 'paused')
  await pack(page)
  await expect(dialog(page)).toContainText('LUT')
  await answer(page, '连同原片…')
  const bar = feature(page, 'shell.import-progress')
  await expect(bar).toContainText('正在打包胶卷')
  await expect(feature(page, 'shell.import.words-guide')).toHaveCount(0)
  await click(page, 'shell.cancel-import')
  await page.clock.resume()
  await expect(bar).toHaveCount(0)
  await expect(status(page).filter({ hasText: '已取消打包' })).toBeVisible()
  await pack(page)
  await answer(page, '只打包调整…')
  await expect(status(page).filter({ hasText: '胶卷包已保存' })).toBeVisible()
})

test('a package with originals becomes a roll of its own', async ({ page }) => {
  await load(page, 'slow=20&package=' + encodeURIComponent('京都+'))
  const rolls = page.locator('[data-feature="library.roll"]')
  const count = await rolls.count()
  await click(page, 'shell.import')
  await expect(dialog(page)).toContainText('“京都”的原片存到哪里？')
  await answer(page, '存在胶卷包旁边')
  await expect(rolls).toHaveCount(count + 1)
  await expect(rolls.filter({ hasText: '京都' })).toBeVisible()
  await page.keyboard.press('Control+z')
  await expect(rolls).toHaveCount(count)
})

test('missing originals are asked for', async ({ page }) => {
  await load(page, 'slow=20&package=' + encodeURIComponent('大阪'))
  const rolls = page.locator('[data-feature="library.roll"]')
  const count = await rolls.count()
  await click(page, 'shell.import')
  await expect(dialog(page)).toContainText('还差 2 张原片：“大阪”')
  await answer(page, '取消')
  await expect(rolls).toHaveCount(count)
  await click(page, 'shell.import')
  await answer(page, '先导入，以后再找')
  await expect(rolls).toHaveCount(count + 1)
  await expect(status(page).filter({ hasText: '其中 2 张没有原片' })).toBeVisible()
  await page.keyboard.press('Control+z')
  await click(page, 'shell.import')
  await answer(page, '选择文件夹…')
  await expect(rolls).toHaveCount(count + 1)
})

test('offers a unique nearby renamed folder and relinks it', async ({ page }) => {
  await page.goto('/?mock=1&renamedFolder')
  await expect(feature(page, 'workspace.search')).toBeVisible()
  await expect(feature(page, 'preview.offline')).toBeVisible()
  await expect(feature(page, 'library.renamed-folder-relink')).toBeVisible()
  await shot(page, 'renamed-folder-offer')
  await feature(page, 'library.renamed-folder-relink').getByRole('button', { name: '重新关联', exact: true }).click()
  await expect(feature(page, 'preview.offline')).toHaveCount(0)
})

test('names the whole folder although another holds only a part', async ({ page }) => {
  const offer = feature(page, 'library.renamed-folder-relink')
  await page.goto('/?mock=1&renamedFolder=mixed')
  await expect(offer.first()).toContainText('胶卷 100_20250605-柯达GC400')
  await expect(offer.first()).not.toContainText('选片')
  await expect(offer.getByRole('button', { name: '重新关联', exact: true })).toHaveCount(1)
  await page.goto('/?mock=1&renamedFolder=part')
  await expect(offer.first()).toContainText('还不完整')
  await expect(offer.getByRole('button')).toHaveCount(0)
})
