import { expect, test } from '@playwright/test'
import { click, feature, load } from './helpers'

for (const [language, label, detail] of [
  ['en', 'Retry save', 'Finished files are safe'],
  ['zh-Hans', '重试保存', '已完成的文件仍保留'],
  ['zh-Hant', '重試儲存', '已完成的檔案仍保留'],
  ['ja', '保存を再試行', '書き出し済みのファイルは残っています'],
]) {
  test(`retry only the queue save by keyboard in ${language}`, async ({ page }) => {
    await load(page, 'paused&lang=' + language)
    await click(page, 'queue.show')
    await expect(feature(page, 'queue.paused')).toContainText(detail)
    const retry = feature(page, 'queue.resume')
    await expect(retry).toHaveAccessibleName(label)
    await retry.press('Enter')
    await expect(feature(page, 'queue.paused')).toHaveCount(0)
    await expect(feature(page, 'queue.empty')).toBeVisible()
    await expect(feature(page, 'queue.reveal')).toHaveCount(0)
  })
}
