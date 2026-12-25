/** Orders matches as `PaletteSearch` does in Swift. Lower is better. */
export const rankOf = { start: 0, word: 1, inside: 2, details: 3, letters: 4 }
const folded = (text: string) => [...text.normalize('NFKD').replace(/\p{M}/gu, '').normalize('NFC').toLowerCase()]
const ideograph = (c: string) => c.codePointAt(0)! >= 0x2e80
const startsWord = (name: string[], i: number) =>
  !i || !/[\p{L}\p{N}]/u.test(name[i - 1]) || ideograph(name[i - 1]) !== ideograph(name[i])

/** Undefined when the name has nothing to do with the text. */
export function rank(text: string, title: string, details: string[] = []): number | undefined {
  const typed = folded(text.trim()),
    name = folded(title)
  if (!typed.length) return rankOf.start
  let found: number | undefined
  for (let i = 0; i <= name.length - typed.length; i++) {
    if (!typed.every((c, k) => name[i + k] === c)) continue
    if (!i) return rankOf.start
    if (startsWord(name, i)) {
      found = rankOf.word
      break
    }
    found ??= rankOf.inside
  }
  if (found !== undefined) return found
  const fields = [name.join(''), ...details.map((d) => folded(d).join(''))]
  if (typed.join('').split(' ').every((word) => fields.some((f) => f.includes(word)))) return rankOf.details
  const letters = typed.filter((c) => c !== ' ')
  if (letters.length < 2) return
  const inOrder = name.some((c, first) => {
    if (c !== letters[0] || !(startsWord(name, first) || ideograph(c))) return false
    let next = 1
    for (let i = first + 1; i < name.length && next < letters.length; i++) if (name[i] === letters[next]) next++
    return next === letters.length
  })
  return inOrder ? rankOf.letters : undefined
}
