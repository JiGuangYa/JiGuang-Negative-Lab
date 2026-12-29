import { expect, test } from '@playwright/test'
import { click, feature, load, shot, submenu } from './helpers'

test('a web album is described, previewed and written', async ({ page }) => {
  await load(page, '', 'paused')
  await feature(page, 'shell.menu').getByRole('button').first().click()
  await click(page, 'webalbum.show')
  const preview = feature(page, 'webalbum.preview')
  await page.clock.runFor(80) // Release the thumbnail requests.
  await expect(preview.locator('canvas[data-ready]').first()).toBeVisible()
  await feature(page, 'webalbum.title').fill('Autumn walks')
  await feature(page, 'webalbum.note').fill('Kamakura, two rolls and one lens.')
  await expect(preview.locator('h1')).toHaveText('Autumn walks')
  await expect(preview).toContainText('two rolls and one lens')
  await shot(page, 'webalbum')
  await feature(page, 'webalbum.style').selectOption('light')
  await expect(preview).toHaveCSS('background-color', 'rgb(251, 250, 248)')
  await shot(page, 'webalbum-light')

  await feature(page, 'webalbum.captions').getByRole('checkbox').last().check()
  await feature(page, 'webalbum.packaging').selectOption('file')
  await feature(page, 'webalbum.size').selectOption('1600')
  await click(page, 'webalbum.save')
  await expect(feature(page, 'webalbum.progress')).toBeVisible()
  await page.clock.runFor(18 * 40)
  await expect(feature(page, 'webalbum.reveal')).toBeVisible()
  await expect(page.getByRole('dialog')).toContainText('Autumn walks.html')
  await page.keyboard.press('Escape')
  await expect(preview).toHaveCount(0)

  // What was chosen is offered again, for one roll this time.
  await feature(page, 'library.roll').click({ button: 'right' })
  await submenu(page, 'rollOutput').click()
  await click(page, 'library.web-album')
  await expect(feature(page, 'webalbum.packaging')).toHaveValue('file')
  await expect(feature(page, 'webalbum.size')).toHaveValue('1600')
  await click(page, 'webalbum.save')
  await click(page, 'webalbum.cancel')
  await page.clock.resume()
  await expect(feature(page, 'webalbum.save')).toBeVisible()
  await expect(feature(page, 'webalbum.reveal')).toHaveCount(0)
})
