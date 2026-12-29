import { expect, test } from '@playwright/test'
import { feature, load } from './helpers'

for (const language of ['en', 'zh-Hans', 'zh-Hant', 'ja']) {
  test('backup progress leaves room for the message and Cancel in ' + language, async ({ page }) => {
    await load(page, 'lang=' + language + '&text=larger&settings')
    const archive = feature(page, 'settings.archive')
    await expect(archive).toBeVisible()
    // Hold the transient state without touching a real backup location.
    await page.evaluate(async (path) => {
      const { get, ui } = await import(path)
      const state = get().state
      ui({ state: { ...state, archive: { ...state.archive, busy: true } } })
    }, '/src/store.ts')
    await archive.scrollIntoViewIfNeeded()
    const bar = archive.getByRole('progressbar'), caption = archive.getByRole('status').last()
    const cancel = archive.getByRole('button').last()
    const gap = await caption.evaluate((el) => {
      const rect = el.getBoundingClientRect()
      return el.nextElementSibling!.getBoundingClientRect().left - rect.right
    })
    const status = (await caption.boundingBox())!, progress = (await bar.boundingBox())!
    expect.soft(gap).toBeGreaterThanOrEqual(4)
    expect.soft(status.height).toBeLessThanOrEqual(2 * parseFloat(await caption.evaluate((el) => getComputedStyle(el).lineHeight)) + 1)
    expect.soft(progress.y + progress.height).toBeLessThan(status.y)
    expect.soft(await cancel.evaluate((el) => el.scrollWidth - el.clientWidth)).toBeLessThanOrEqual(1)
    await cancel.focus()
    await expect(cancel).toBeFocused()
    await cancel.press('Space')
    await expect(bar).toHaveCount(0)
  })
}
