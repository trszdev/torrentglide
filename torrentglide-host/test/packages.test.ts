import { describe, expect, test } from 'bun:test'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { pkgPage, rqbitTag } from '../packages/build.ts'
import { INSTALLER_TEXT, lproj } from '../packages/messages.ts'

// The installers' texts and what build.ts makes of them; building itself
// needs macOS, Go and GitHub (packages/build.ts).
const LANGUAGES = /export const LANGUAGES = \[([^\]]+)\]/
  .exec(readFileSync(join(import.meta.dir, '../../range-player/src/core/i18n.ts'), 'utf8'))![1]!
  .match(/code: '[^']+'/g)!
  .map((s) => s.slice("code: '".length, -1))

describe('installer texts', () => {
  test('in every language of the pages, with the same keys and placeholders', () => {
    expect(Object.keys(INSTALLER_TEXT).sort()).toEqual([...LANGUAGES].sort())
    for (const text of Object.values(INSTALLER_TEXT)) {
      expect(Object.keys(text)).toEqual(Object.keys(INSTALLER_TEXT.en))
      expect(text.log).toContain('{log}')
      for (const value of Object.values(text)) expect(value.trim()).not.toBe('')
    }
  })

  test('the .pkg pages: welcome and done, escaped', () => {
    const welcome = pkgPage(INSTALLER_TEXT.en, 'welcome')
    expect(welcome).toContain('<meta charset="utf-8" />')
    expect(welcome).toContain(`<p>${INSTALLER_TEXT.en.welcome}</p>`)
    const conclusion = pkgPage(INSTALLER_TEXT.ru, 'conclusion')
    expect(conclusion).toContain(`<p>${INSTALLER_TEXT.ru.done}</p>`)
    expect(pkgPage({ ...INSTALLER_TEXT.en, welcome: 'a < b & c' }, 'welcome')).toContain('<p>a &lt; b &amp; c</p>')
    expect([lproj('en'), lproj('pt-BR'), lproj('zh-CN')]).toEqual(['en.lproj', 'pt_BR.lproj', 'zh_CN.lproj'])
  })
})

test('the installers carry the rqbit both scripts install', () => {
  expect(rqbitTag()).toBe(/^default_version=(v[\d.]+)$/m.exec(readFileSync(join(import.meta.dir, '../install.sh'), 'utf8'))![1]!)
})
