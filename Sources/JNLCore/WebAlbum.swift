import Foundation

public enum WebAlbumStyle: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case dark, light
    /// Follows the device of the visitor.
    case system

    public var id: String { rawValue }
}

public enum WebAlbumPackaging: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    /// A page with its pictures beside it, for a web server or a memory stick.
    case folder
    /// One file that holds everything, to be sent to somebody.
    case file

    public var id: String { rawValue }
}

public enum WebAlbumCaption: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case number, exposure, lens, place, date, note, filename

    public var id: String { rawValue }
}

public struct WebAlbumRecipe: Codable, Hashable, Sendable {
    public var style: WebAlbumStyle
    public var packaging: WebAlbumPackaging
    /// Pixels along the long edge of a picture.
    public var longEdge: Int
    public var captions: [WebAlbumCaption]

    public static let longEdges = [1600, 2048, 3072]
    /// Pictures in the overview of a folder.
    public static let overviewEdge = 900
    public static let titleLimit = 120
    public static let noteLimit = 2_000

    public init(style: WebAlbumStyle = .dark, packaging: WebAlbumPackaging = .folder, longEdge: Int = 2048,
                captions: [WebAlbumCaption] = [.number, .exposure, .lens, .place, .date]) {
        self.style = style
        self.packaging = packaging
        self.longEdge = longEdge
        self.captions = captions
    }

    public var normalized: WebAlbumRecipe {
        var value = self
        if !Self.longEdges.contains(longEdge) { value.longEdge = 2048 }
        value.captions = WebAlbumCaption.allCases.filter(captions.contains)
        return value
    }
}

/// One picture of the album. The page is written piece by piece, because the
/// pictures of a long roll do not have to fit into memory together.
public struct WebAlbumPhoto: Hashable, Sendable {
    /// A path relative to the page, or a data URL.
    public var source: String
    /// The smaller picture of the overview, if there is one.
    public var overview: String?
    public var width: Int
    public var height: Int
    public var facts: [String]
    public var note: String

    public init(source: String, overview: String? = nil, width: Int, height: Int, facts: [String], note: String = "") {
        self.source = source
        self.overview = overview
        self.width = width
        self.height = height
        self.facts = facts
        self.note = note
    }
}

/// An album for any browser. It loads nothing from the network, and without
/// scripts its pictures are still links.
public enum WebAlbum {
    public static func head(title: String, details: String, note: String, style: WebAlbumStyle) -> String {
        let name = escaped(title)
        let paragraphs = note.split(whereSeparator: \.isNewline).map { "<p>\(escaped(String($0)))</p>" }.joined()
        return """
        <!doctype html>
        <html data-style="\(style.rawValue)">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
        <meta name="generator" content="JiGuang Negative Lab">
        <meta name="color-scheme" content="\(style == .system ? "dark light" : style.rawValue)">
        <title>\(name)</title>
        <style>\(css)</style>
        </head>
        <body>
        <header>
        <h1>\(name)</h1>
        \(details.isEmpty ? "" : "<p class=\"details\">\(escaped(details))</p>")
        \(paragraphs.isEmpty ? "" : "<div class=\"note\">\(paragraphs)</div>")
        </header>
        <main>

        """
    }

    public static func photo(_ photo: WebAlbumPhoto, number: Int) -> String {
        let facts = photo.facts.joined(separator: " · ")
        // Shapes beyond a panorama would leave no room for their neighbours.
        let ratio = min(3, max(0.4, Double(photo.width) / Double(max(1, photo.height))))
        let shape = String((ratio * 1000).rounded() / 1000)
        // A single file shows the picture it already holds.
        let link = photo.overview == nil ? "#\(number)" : escaped(photo.source)
        let caption = facts.isEmpty ? "" : "<span class=\"facts\">\(escaped(facts))</span>"
        let note = photo.note.isEmpty ? "" : "<span class=\"text\" hidden>\(escaped(photo.note))</span>"
        return """
        <a href="\(link)" style="--shape:\(shape)"><img src="\(escaped(photo.overview ?? photo.source))" \
        width="\(photo.width)" height="\(photo.height)" alt="\(escaped(facts.isEmpty ? String(number) : facts))" \
        loading="lazy" decoding="async">\(caption)\(note)</a>

        """
    }

    public static let tail = """
    </main>
    <dialog aria-modal="true" tabindex="-1">
    <img alt="">
    <button type="button" class="previous" aria-label="Previous">\(icon("M15 5l-7 7 7 7"))</button>
    <button type="button" class="next" aria-label="Next">\(icon("M9 5l7 7-7 7"))</button>
    <div class="bar">
    <div class="caption"><span class="count"></span><span class="facts"></span><p class="text"></p></div>
    <button type="button" class="play" aria-label="Slideshow" aria-pressed="false">\(icon("M8 5.5v13l10.5-6.5z"))</button>
    <button type="button" class="full" aria-label="Full screen">\(icon("M4 9V4h5M20 9V4h-5M4 15v5h5M20 15v5h-5"))</button>
    <button type="button" class="close" aria-label="Close">\(icon("M6 6l12 12M18 6L6 18"))</button>
    </div>
    </dialog>
    <script>\(script)</script>
    </body>
    </html>

    """

    public static func escaped(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.utf8.count)
        for character in text.unicodeScalars {
            switch character {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            case "'": result += "&#39;"
            default: result.unicodeScalars.append(character)
            }
        }
        return result
    }

    private static func icon(_ path: String) -> String {
        "<svg viewBox=\"0 0 24 24\" width=\"24\" height=\"24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.6\" "
            + "stroke-linecap=\"round\" stroke-linejoin=\"round\" aria-hidden=\"true\"><path d=\"\(path)\"/></svg>"
    }

    /// Rows of equal height that fill the page, whatever the format of the film.
    private static let css = """
    :root{--paper:#111112;--ink:#ececee;--quiet:#9a9a9f;--row:300px;--gap:10px;color-scheme:dark}
    [data-style=light]{--paper:#fbfaf8;--ink:#1c1b1a;--quiet:#6d6a66;color-scheme:light}
    @media(prefers-color-scheme:light){[data-style=system]{--paper:#fbfaf8;--ink:#1c1b1a;--quiet:#6d6a66;color-scheme:light}}
    *{box-sizing:border-box}
    body{margin:0;background:var(--paper);color:var(--ink);font:16px/1.6 -apple-system,"Segoe UI Variable Text","Segoe UI","PingFang SC","Microsoft YaHei UI","Noto Sans CJK SC",system-ui,sans-serif;-webkit-font-smoothing:antialiased}
    header{max-width:760px;margin:0 auto;padding:max(72px,10vh) 24px 48px;text-align:center}
    h1{margin:0;font-size:clamp(28px,5vw,44px);line-height:1.2;font-weight:600;letter-spacing:.01em;text-wrap:balance;overflow-wrap:anywhere}
    .details{margin:14px 0 0;color:var(--quiet);font-size:14px}
    .note{margin:28px auto 0;max-width:62ch;text-align:start}
    .note p{margin:0 0 .8em;overflow-wrap:anywhere}
    main{display:flex;flex-wrap:wrap;gap:var(--gap);padding:0 max(var(--gap),env(safe-area-inset-left)) 72px}
    main::after{content:"";flex-grow:1000000}
    main a{position:relative;display:block;flex:calc(var(--shape)*100) 1 calc(var(--shape)*var(--row));aspect-ratio:var(--shape);max-height:calc(var(--row)*1.7);overflow:hidden;background:color-mix(in srgb,var(--ink) 7%,var(--paper));color:#fff;text-decoration:none}
    main img{display:block;width:100%;height:100%;object-fit:cover;transition:opacity .3s}
    main .facts{position:absolute;inset:auto 0 0;padding:28px 12px 9px;font-size:12.5px;line-height:1.4;background:linear-gradient(transparent,#000a);opacity:0;transition:opacity .2s}
    main a:is(:hover,:focus-visible) .facts{opacity:1}
    main a:focus-visible{outline:3px solid var(--ink);outline-offset:2px}
    @media(hover:none){main .facts{display:none}}
    @media(max-width:700px){:root{--row:150px;--gap:4px}header{padding:56px 20px 32px}}
    dialog{position:fixed;inset:0;width:100vw;height:100vh;height:100dvh;max-width:none;max-height:none;margin:0;padding:0;border:0;background:var(--paper);color:var(--ink);overflow:hidden;touch-action:pan-y pinch-zoom}
    dialog:focus{outline:0}
    dialog[open]{display:grid;grid-template:minmax(0,1fr) auto/minmax(0,1fr)}
    dialog>img{width:100%;height:100%;min-height:0;object-fit:contain;padding:max(24px,env(safe-area-inset-top)) 24px 8px;user-select:none;-webkit-user-drag:none}
    dialog button{display:grid;place-items:center;width:44px;height:44px;padding:0;border:0;border-radius:50%;background:none;color:inherit;cursor:pointer;opacity:.72;transition:opacity .15s,background .15s}
    dialog button:hover{opacity:1;background:color-mix(in srgb,var(--ink) 10%,transparent)}
    dialog button:focus-visible{outline:2px solid var(--ink);opacity:1}
    dialog button[aria-pressed=true]{opacity:1;background:color-mix(in srgb,var(--ink) 16%,transparent)}
    .previous,.next{position:absolute;top:calc(50% - 44px)}
    .previous{left:12px}.next{right:12px}
    .bar{display:flex;align-items:center;gap:4px;padding:4px 12px max(12px,env(safe-area-inset-bottom)) 24px}
    .caption{flex:1;min-width:0;font-size:14px;line-height:1.5}
    .count{margin-inline-end:14px;color:var(--quiet);font-variant-numeric:tabular-nums}
    .caption p{margin:2px 0 0;max-height:6em;overflow:auto;color:var(--quiet)}
    .caption p:empty{display:none}
    body.idle dialog{cursor:none}
    body.idle dialog button{opacity:0}
    @media(max-width:700px){.previous,.next{display:none}dialog>img{padding:max(8px,env(safe-area-inset-top)) 0 4px}.bar{padding-inline:16px 6px}}
    @media(prefers-reduced-motion:reduce){*{transition:none!important}}
    @media print{dialog{display:none}main .facts{position:static;opacity:1;color:var(--ink);background:none;padding:4px 0}main a{overflow:visible;break-inside:avoid;margin-bottom:24px}}
    """

    private static let script = """
    (() => {
      const zh = /^zh/i.test(navigator.language), $ = (q, el = document) => el.querySelector(q)
      document.documentElement.lang = navigator.language
      const photos = [...document.querySelectorAll('main a')], box = $('dialog'), view = $('img', box)
      const name = (q, en, cn) => { const b = $(q, box); b.ariaLabel = b.title = zh ? cn : en; return b }
      const previous = name('.previous', 'Previous (←)', '上一张 (←)'), next = name('.next', 'Next (→)', '下一张 (→)')
      const play = name('.play', 'Slideshow (Space)', '幻灯片 (空格)'), full = name('.full', 'Full screen (F)', '全屏 (F)')
      const close = name('.close', 'Close (Esc)', '关闭 (Esc)')
      full.hidden = !document.fullscreenEnabled
      let at = 0, timer = 0, idle, pushed = false, from
      const source = i => { const a = photos[i]; return a.getAttribute('href')[0] === '#' ? $('img', a).src : a.href }
      const show = (i, replace = true) => {
        at = (i + photos.length) % photos.length
        const a = photos[at]
        view.src = source(at)
        view.alt = $('img', a).alt
        $('.count', box).textContent = at + 1 + ' / ' + photos.length
        for (const part of ['.facts', '.text']) $(part, box).textContent = $(part, a)?.textContent ?? ''
        if (replace) history.replaceState(history.state, '', '#' + (at + 1))
        for (const n of [at + 1, at - 1]) if (photos[n]) new Image().src = source(n)
      }
      // The first button must not look chosen.
      const reveal = () => { box.showModal(); box.focus() }
      const open = i => {
        if (!box.open) {
          history.pushState({ album: 1 }, '', '#' + (i + 1))
          pushed = true
          reveal()
        }
        show(i)
      }
      const stop = () => { clearInterval(timer); timer = 0; play.ariaPressed = 'false' }
      const start = () => { timer = setInterval(() => show(at + 1), 4000); play.ariaPressed = 'true' }
      const hide = () => {
        stop()
        if (document.fullscreenElement) document.exitFullscreen()
        box.close()
        photos[at]?.scrollIntoView({ block: 'nearest' })
        photos[at]?.focus({ preventScroll: true })
      }
      const leave = () => { if (pushed) { pushed = false; history.back() } else { hide(); history.replaceState(null, '', location.pathname + location.search) } }
      const step = by => { if (timer) { stop(); start() } show(at + by) }
      const toggle = () => timer ? stop() : start()
      const screen = () => document.fullscreenElement ? document.exitFullscreen() : box.requestFullscreen?.()
      photos.forEach((a, i) => a.addEventListener('click', e => {
        if (e.metaKey || e.ctrlKey || e.shiftKey || e.button) return
        e.preventDefault()
        open(i)
      }))
      previous.onclick = () => step(-1); next.onclick = () => step(1)
      play.onclick = toggle; full.onclick = screen; close.onclick = leave
      box.addEventListener('cancel', e => { e.preventDefault(); leave() })
      addEventListener('popstate', () => { pushed = false; if (box.open) hide() })
      addEventListener('keydown', e => {
        if (!box.open || e.metaKey || e.ctrlKey || e.altKey) return
        const act = { ArrowLeft: () => step(-1), ArrowRight: () => step(1), ' ': toggle, f: screen, Home: () => show(0), End: () => show(-1) }[e.key]
        if (act) { e.preventDefault(); act() }
      })
      view.addEventListener('click', e => { if (matchMedia('(hover:hover)').matches) step(e.clientX < innerWidth / 3 ? -1 : 1) })
      box.addEventListener('touchstart', e => { from = e.touches.length === 1 ? e.touches[0] : undefined }, { passive: true })
      box.addEventListener('touchend', e => {
        const to = e.changedTouches[0]
        if (!from || (visualViewport?.scale ?? 1) > 1.05) return
        const x = to.clientX - from.clientX, y = to.clientY - from.clientY
        if (Math.abs(x) > 48 && Math.abs(x) > 1.5 * Math.abs(y)) step(x < 0 ? 1 : -1)
        else if (y > 90 && y > 2 * Math.abs(x)) leave()
      })
      box.addEventListener('pointermove', () => {
        document.body.classList.remove('idle')
        clearTimeout(idle)
        idle = setTimeout(() => box.open && document.body.classList.add('idle'), 2500)
      })
      const first = +location.hash.slice(1)
      if (photos[first - 1]) { reveal(); show(first - 1, false) }
    })()
    """
}
