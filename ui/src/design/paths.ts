// Preserve the original bridge value for shell actions. Paths from native
// pickers are already decoded and a literal %20 in a filename must survive.
export function displayPath(value: string) {
  let path = value
  if (/^file:/i.test(path)) {
    try {
      const url = new URL(path)
      path = (url.host ? '//' + url.host : '') + decodeURIComponent(url.pathname)
    } catch {
      return value
    }
  }
  if (/^\/[a-z]:\//i.test(path)) path = path.slice(1)
  return /^(?:[a-z]:|\/\/)/i.test(path) ? path.replaceAll('/', '\\') : path
}
