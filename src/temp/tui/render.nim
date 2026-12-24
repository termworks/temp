## geto-inspired borderless TUI renderer: 3-line zebra cards, drill-down chrome, preview, and dimmed overlays.

import std/[strutils, tables]

import boba
import boba/ansi/width
import boba/ansi/wrap
import boba/bubbles/spinner
import boba/bubbles/textinput

import ../core/config
import ./decor
import ./model
import ./overlay
import ./state

proc iconFor(key, fallback: string): string =
  var icons: Table[string, string]
  {.cast(gcsafe).}:
    icons = appConfig().tuiIcons
  if icons.hasKey(key) and icons[key].len > 0:
    return icons[key]
  fallback

proc buildDecorContext(m: TempApp): DecorContext =
  let sel = selectedItem(m)
  let items = filteredItems(m)
  DecorContext(
    tab: ($m.pillar).toLowerAscii(),
    title: if m.drill.len > 0: m.drill[^1].label else: $m.pillar,
    filter: m.filter,
    message: m.message,
    selectedName: if sel.found: sel.item.title else: "",
    selectedMeta: if sel.found: sel.item.meta else: "",
    selectedDesc: if sel.found: sel.item.subtitle else: "",
    rowCount: items.len,
    cursor: m.cursor,
  )

proc kindColor(kind: string; p: TuiPalette): Color =
  case kind
  of "ok": p.ok
  of "warn": p.warn
  of "bad": p.bad
  of "info": p.tag
  of "accent": p.primary
  else: p.muted

proc cell(text: string; cols: int; fg, bg: Color; isBold = false;
    isItalic = false; al = alLeft): string =
  let w = max(1, cols)
  var st = newStyle().background(bg).foreground(fg).width(w).align(al)
  if isBold: st = st.bold
  if isItalic: st = st.italic
  st.render(clipText(text, w))

# --- Header & Scope Bars ------------------------------------------------------

proc breadcrumbTitle(m: TempApp): string =
  if m.drill.len == 0:
    return "temp · " & $m.pillar
  var parts = @["temp", $m.pillar]
  for fr in m.drill:
    parts.add(fr.label)
  parts.join(" › ")

proc renderTitleBar(m: TempApp; width: int; p: TuiPalette): seq[string] =
  let inner = max(20, width - 2)
  var line = ""
  if m.mode == modeFilter:
    let lbl = newStyle().foreground(p.ok).bold.render("Filter: ")
    line = "  " & lbl & renderScrollingInput(m.filterInput, max(16, width - 12),
        true, p)
  else:
    if decorEnabled(m.decor) and m.decor.config.header.len > 0:
      let ext = m.decor.renderZone(m.decor.config.header, width,
          buildDecorContext(m))
      if ext.ok:
        return @[clipText(ext.text, width), ""]
    let chip = newStyle().background(p.primary).foreground(extendedColor(16))
      .bold.padding(0, 1).render(clipText(breadcrumbTitle(m), max(16,
          inner div 2)))
    var rightParts: seq[string]
    if m.message.len > 0:
      let msgFg = if m.messageIsErr: p.bad else: p.ok
      rightParts.add(newStyle().foreground(msgFg).render(m.message))
    elif m.drill.len == 0:
      var tabs: seq[string]
      for i, pk in [pkTemplates, pkAgents, pkSkills, pkRules]:
        let tag = $(i + 1) & " " & $pk
        if pk == m.pillar:
          tabs.add(newStyle().foreground(p.primary).bold.render(tag))
        else:
          tabs.add(newStyle().foreground(p.helpKey).render(tag))
      rightParts.add(tabs.join(newStyle().foreground(p.helpSep).render("  ")))
    else:
      rightParts.add(newStyle().foreground(p.muted).render("esc back"))

    let leftPart = "  " & chip
    let rightText = rightParts.join("  ")
    let spinPart =
      if m.busy > 0: "  " & newStyle().foreground(p.primary).render(m.spin.view())
      else: ""
    let availRight = max(0, width - stringWidth(leftPart) - stringWidth(
        spinPart) - 2)
    let clippedRight = if availRight > 0: clipText(rightText,
        availRight) else: ""
    let gap = max(0, width - stringWidth(leftPart) - stringWidth(clippedRight) -
        stringWidth(spinPart))
    line = leftPart & spaces(gap) & clippedRight & spinPart
  @[clipText(line, width), ""]

proc renderScopeStatusBar(m: TempApp; width: int; p: TuiPalette): seq[string] =
  var scopeLine = ""
  if m.drill.len == 0:
    var tabs: seq[string]
    for pk in PillarKind:
      let items = m.data.pillars[pk].scopes[0].items
      let countStr = $items.len
      if pk == m.pillar:
        let active = newStyle().foreground(p.text).bold.render($pk) &
          " " & newStyle().foreground(p.primary).bold.render(countStr)
        tabs.add(active)
      else:
        tabs.add(newStyle().foreground(p.helpKey).render($pk & " " & countStr))
    scopeLine = tabs.join(newStyle().foreground(p.helpSep).render("  ·  "))
  else:
    let scopes = activeScopes(m)
    let curIdx = activeScopeIdx(m)
    var tabs: seq[string]
    for i, sc in scopes:
      let countStr = $sc.items.len
      if i == curIdx:
        let active = newStyle().foreground(p.text).bold.render(sc.name) &
          " " & newStyle().foreground(p.primary).bold.render(countStr)
        tabs.add(active)
      else:
        tabs.add(newStyle().foreground(p.helpKey).render(sc.name & " " & countStr))
    scopeLine = tabs.join(newStyle().foreground(p.helpSep).render("  ·  "))

  let sc = currentScope(m)
  let shown = filteredItems(m)
  let total = sc.items.len
  var countSummary = ""
  if m.filter.len > 0:
    let hidden = max(0, total - shown.len)
    countSummary = newStyle().foreground(p.statusBar).render(
        "“" & m.filter & "” " & $shown.len & " shown")
    if hidden > 0:
      countSummary.add(newStyle().foreground(p.inactiveDot).render(
          " • " & $hidden & " filtered"))
  elif total == 0:
    countSummary = newStyle().foreground(p.statusEmpty).render("empty")
  else:
    countSummary = newStyle().foreground(p.statusBar).render(
        $total & (if total == 1: " item" else: " items"))

  let left = "  " & scopeLine
  let gap = max(2, width - stringWidth(left) - stringWidth(countSummary))
  let combined =
    if stringWidth(left) + 2 + stringWidth(countSummary) <= width:
      left & spaces(gap) & countSummary
    else:
      clipText(left, width)
  @[combined, ""]

# --- 3-Line Zebra-Striped Card Renderer ---------------------------------------

proc renderCard(item: TuiItem; width: int; selected, alt: bool;
    p: TuiPalette): array[3, string] =
  let bg =
    if selected: p.rowBgSelected
    elif alt: p.rowBgAlt
    else: p.rowBg
  let barFg = if selected: p.primary else: bg
  let barText = if selected: iconFor("bar", "┃ ") else: "  "
  let bar = cell(barText, 2, barFg, bg, isBold = selected)
  let inner = max(12, width - 2)

  let dot = cell(iconFor("dot", "●"), 2, kindColor(item.dotKind, p), bg)
  let badgeW = if item.badge.len > 0: min(max(12, item.badge.len + 2), max(10,
      inner div 3)) else: 0
  let titleW = max(6, inner - 2 - badgeW)
  let drillGlyph = if item.drillable: " " & iconFor("drill", "›") else: ""
  let titleFg = if selected: p.primary else: p.text
  let titleCell = cell(item.title & drillGlyph, titleW, titleFg, bg, isBold = true)
  let badgeCell =
    if badgeW > 0:
      cell(item.badge, badgeW, kindColor(item.badgeKind, p), bg, al = alRight)
    else: ""
  result[0] = bar & dot & titleCell & badgeCell

  let rightW = if item.metaRight.len > 0: min(22, max(10, inner div 3)) else: 0
  let leftW = max(6, inner - rightW)
  let metaLeft = if item.meta.len > 0: item.meta else: "—"
  let metaCell = cell(metaLeft, leftW, p.tag, bg)
  let rightCell =
    if rightW > 0:
      cell(item.metaRight, rightW, p.muted, bg, al = alRight)
    else: ""
  result[1] = bar & metaCell & rightCell

  let sub = if item.subtitle.len > 0: item.subtitle else: "—"
  result[2] = bar & cell(sub, inner, p.muted, bg, isItalic = true)

proc renderCardList(m: TempApp; width, rows: int; p: TuiPalette): seq[string] =
  let items = filteredItems(m)
  let sc = currentScope(m)
  let pp = max(1, m.perPage)
  let startIdx = m.page * pp
  let endIdx = min(items.len, startIdx + pp)

  if items.len == 0:
    if m.filter.len == 0 and decorEnabled(m.decor) and
        m.decor.config.empty.len > 0:
      let ext = m.decor.renderZone(m.decor.config.empty, max(10, width - 2),
          buildDecorContext(m))
      if ext.ok:
        result.add("  " & clipText(ext.text, max(10, width - 2)))
    if result.len == 0:
      let emptyMsg =
        if m.filter.len > 0: "Nothing matched “" & m.filter & "” (press Esc to clear)"
        else: sc.empty
      result.add("  " & newStyle().foreground(p.statusEmpty).italic.render(
          clipText(emptyMsg, max(10, width - 2))))
  else:
    for i in startIdx ..< endIdx:
      let card = renderCard(items[i], width, i == m.cursor,
          ((i - startIdx) mod 2) == 1, p)
      result.add(card[0])
      result.add(card[1])
      result.add(card[2])

  while result.len < rows:
    result.add(spaces(width))
  if result.len > rows:
    result.setLen(rows)

# --- Wrapped Right Preview Pane -----------------------------------------------

proc wrappedDetailLines*(item: TuiItem; width: int): seq[string] =
  let w = max(16, width)
  for raw in item.detail:
    if raw.len == 0:
      result.add("")
    else:
      for wl in wrap(raw, w).split('\n'):
        result.add(wl)

proc renderPreviewPane(m: TempApp; width, rows: int; p: TuiPalette): seq[string] =
  let sel = selectedItem(m)
  let inner = max(16, width)
  if not sel.found:
    result.add(newStyle().foreground(p.statusEmpty).italic.width(inner).render(
        "Nothing selected."))
    while result.len < rows:
      result.add(spaces(inner))
    return

  let wrapped = wrappedDetailLines(sel.item, inner)
  let bodyRows = max(1, rows - 2)
  let maxScroll = max(0, wrapped.len - bodyRows)
  let scroll = clamp(m.detailScroll, 0, maxScroll)

  let hint =
    if sel.item.editPath.len > 0: "e edit"
    else: "preview"
  let pos =
    if wrapped.len > bodyRows:
      "L" & $(scroll + 1) & "-" & $min(wrapped.len, scroll + bodyRows) & "/" & $wrapped.len
    else: ""
  let rightInfo = (if pos.len > 0: pos & " · " else: "") & hint
  let titleW = max(8, inner - stringWidth(rightInfo) - 2)
  let headLeft = newStyle().foreground(p.primary).bold.render(
      clipText(sel.item.title, titleW))
  let headRight = newStyle().foreground(p.muted).render(rightInfo)
  let gap = max(1, inner - stringWidth(headLeft) - stringWidth(headRight))
  result.add(headLeft & spaces(gap) & headRight)
  result.add(newStyle().foreground(p.helpSep).render(repeat("─", inner)))

  let endIdx = min(wrapped.len, scroll + bodyRows)
  for i in scroll ..< endIdx:
    let ln = wrapped[i]
    let fg =
      if ln.startsWith("#"): p.primary
      elif ":" in ln and i < 8: p.tag
      else: p.text
    result.add(newStyle().foreground(fg).width(inner).render(clipText(ln, inner)))

  while result.len < rows:
    result.add(spaces(inner))

# --- Paginator & Help Footer --------------------------------------------------

proc renderPaginator(m: TempApp; width: int; p: TuiPalette): seq[string] =
  let items = filteredItems(m)
  let pages = totalPages(items.len, max(1, m.perPage))
  if pages < 2:
    return @["", ""]
  var dots: seq[string]
  let maxDots = min(pages, max(5, (width - 12) div 2))
  for i in 0 ..< maxDots:
    if i == m.page:
      dots.add(newStyle().foreground(p.activeDot).render("•"))
    else:
      dots.add(newStyle().foreground(p.inactiveDot).render("•"))
  let pageInfo = newStyle().foreground(p.statusEmpty).render(
      "  " & $(m.page + 1) & "/" & $pages)
  @["", "  " & dots.join(" ") & pageInfo]

proc helpPair(k, desc: string; p: TuiPalette): string =
  newStyle().foreground(p.helpKey).bold.render(k) & " " &
    newStyle().foreground(p.helpDesc).render(desc)

proc renderShortHelp(m: TempApp; width: int; p: TuiPalette): string =
  if m.mode != modeFilter and decorEnabled(m.decor) and
      m.decor.config.footer.len > 0:
    let ext = m.decor.renderZone(m.decor.config.footer, width,
        buildDecorContext(m))
    if ext.ok:
      return clipText(ext.text, width)
  var pairs: seq[tuple[k, d: string]]
  if m.mode == modeFilter:
    pairs = @[("enter", "apply"), ("esc", "clear")]
  else:
    let sel = selectedItem(m)
    pairs.add(("j/k", "move"))
    if m.filter.len > 0:
      pairs.add(("esc", "clear filter"))
    elif m.drill.len > 0:
      pairs.add(("esc", "back"))
    if sel.found and sel.item.drillable:
      pairs.add(("enter", "open"))
    if sel.found and sel.item.editPath.len > 0:
      pairs.add(("e", "$EDITOR"))
    pairs.add(("a", "new"))
    case m.pillar
    of pkTemplates:
      pairs.add(("A", "apply"))
      pairs.add(("i", "install"))
      pairs.add(("B", "seed"))
    of pkAgents:
      pairs.add(("p", "apply"))
      pairs.add(("B", "seed"))
    of pkSkills:
      pairs.add(("i", "install"))
      pairs.add(("u", "update"))
      pairs.add(("V", "audit"))
      pairs.add(("W", "fix"))
      pairs.add(("D", "diff"))
      pairs.add(("X", "xml"))
      pairs.add(("p", "link"))
    of pkRules:
      pairs.add(("p", "apply"))
    pairs.add(("S", "sync"))
    pairs.add(("/", "filter"))
    pairs.add(("F", "search"))
    pairs.add(("?", "help"))
    pairs.add(("q", "quit"))

  let sep = newStyle().foreground(p.helpSep).render(" • ")
  var line = "  "
  for i, pair in pairs:
    let chunk = (if i > 0: sep else: "") & helpPair(pair.k, pair.d, p)
    if stringWidth(line) + stringWidth(chunk) + 2 > width:
      line.add(newStyle().foreground(p.helpSep).render(" …"))
      break
    line.add(chunk)
  line

proc renderFullHelp(m: TempApp; width: int; p: TuiPalette): seq[string] =
  let col1 = @[
    newStyle().foreground(p.primary).bold.render("Navigation"),
    helpPair("1/2/3/4     ", "Templates/Agents/Skills/Rules", p),
    helpPair("[ / ] / tab ", "next / prev tab", p),
    helpPair("j / k       ", "move selection", p),
    helpPair("h / l       ", "prev / next page", p),
    helpPair("g / G       ", "first / last item", p),
    helpPair("enter       ", "drill in / reader", p),
    helpPair("esc / bksp  ", "go back / clear", p),
    helpPair("J / K       ", "scroll preview", p),
  ]
  let col2 = @[
    newStyle().foreground(p.primary).bold.render("Editing & Actions"),
    helpPair("e           ", "edit in $EDITOR", p),
    helpPair("a           ", "new in current tab", p),
    helpPair("d           ", "delete selected", p),
    helpPair("A           ", "apply template to dir", p),
    helpPair("i           ", "install template / skill", p),
    helpPair("u           ", "update git skills", p),
    helpPair("p           ", "apply agents/skills/rules", p),
    helpPair("V/W/X/D/O   ", "audit/fix/xml/diff/collect", p),
  ]
  let col3 = @[
    newStyle().foreground(p.primary).bold.render("Sync & System"),
    helpPair("S           ", "sync menu (knot)", p),
    helpPair("/           ", "live filter list", p),
    helpPair("F / ctrl+f  ", "global full-text search", p),
    helpPair("v           ", "toggle preview / reader", p),
    helpPair("C           ", "edit init.lua in $EDITOR", p),
    helpPair("I / B       ", "doctor / seed bundled", p),
    helpPair("r           ", "reload store & config", p),
    helpPair("? / q       ", "toggle help / quit", p),
  ]
  let colW = max(24, (width - 8) div 3)
  for row in 0 ..< col1.len:
    let a = clipText(col1[row], colW)
    let b = clipText(col2[row], colW)
    let c = clipText(col3[row], colW)
    let p1 = spaces(max(2, colW - stringWidth(a) + 2))
    let p2 = spaces(max(2, colW - stringWidth(b) + 2))
    result.add("  " & a & p1 & b & p2 & c)

# --- Main Dashboard Composition -----------------------------------------------

proc renderDashboard*(m: TempApp): string =
  let p = tuiPalette()
  let w = max(56, m.width - 4)
  let pp = computePerPage(m)
  m.perPage = pp
  let bodyRows = pp * CardHeight

  var lines: seq[string]
  lines.add(renderTitleBar(m, w, p))
  lines.add(renderScopeStatusBar(m, w, p))

  if previewVisible(m):
    let listW = max(44, (w * 58) div 100)
    let previewW = max(28, w - listW - 3)
    let cardLines = renderCardList(m, listW, bodyRows, p)
    let prevLines = renderPreviewPane(m, previewW, bodyRows, p)
    let divider = newStyle().foreground(p.helpSep).render(" │ ")
    for i in 0 ..< bodyRows:
      lines.add(cardLines[i] & divider & prevLines[i])
  else:
    lines.add(renderCardList(m, w, bodyRows, p))

  lines.add(renderPaginator(m, w, p))
  if m.showFullHelp:
    lines.add(renderFullHelp(m, w, p))
  else:
    lines.add(renderShortHelp(m, w, p))

  newStyle().padding(1, 2).render(lines.join("\n"))

# --- Modal Renderers (composited over dimmed backdrop) ------------------------

proc renderConfirmModal*(m: TempApp): string =
  let p = tuiPalette()
  let boxW = clamp(m.width - 14, 44, 64)
  let body = wrap(m.confirm.body, boxW - 4) & "\n\n  " &
    pillButton("Yes", m.confirm.yesFocused, p, danger = true) & "   " &
    pillButton("No", not m.confirm.yesFocused, p)
  dialogBox(m.confirm.title, body, "←/→ choose • y confirm • n/esc cancel", p, boxW)

proc renderFormModal*(m: TempApp): string =
  let p = tuiPalette()
  let boxW = clamp(m.width - 12, 46, 68)
  var parts: seq[string]
  if m.form.subtitle.len > 0:
    parts.add(newStyle().foreground(p.muted).italic.render(
        clipText(m.form.subtitle, boxW)))
    parts.add("")
  for i, f in m.form.fields:
    parts.add(renderFormField(f.label, f.input, i == m.form.focus, boxW, p))
    if i < m.form.fields.high:
      parts.add("")
  let foot =
    if m.form.fields.len > 1: "tab/↑↓ field • enter save • esc cancel"
    else: "enter submit • esc cancel"
  dialogBox(m.form.title, parts.join("\n"), foot, p, boxW)

proc renderMenuModal*(m: TempApp): string =
  let p = tuiPalette()
  let boxW = clamp(m.width - 12, 48, 72)
  var rows: seq[string]
  if m.menu.subtitle.len > 0:
    rows.add(newStyle().foreground(p.muted).italic.render(
        clipText(m.menu.subtitle, boxW)))
    rows.add("")
  for i, e in m.menu.entries:
    let sel = i == m.menu.cursor
    let bg = if sel: p.rowBgSelected elif (i mod 2) ==
        1: p.rowBgAlt else: p.rowBg
    let bar = cell(if sel: "┃ " else: "  ", 2, if sel: p.primary else: bg, bg, isBold = sel)
    let keyCell = cell("[" & e.key & "]", 5, p.primary, bg, isBold = true)
    let titleCell = cell(e.title, max(10, boxW - 7),
        if sel: p.primary else: p.text, bg, isBold = sel)
    rows.add(bar & keyCell & titleCell)
    rows.add(bar & cell("     " & e.subtitle, max(10, boxW - 2), p.muted, bg,
        isItalic = true))
  dialogBox(m.menu.title, rows.join("\n"),
      "j/k move • enter/number run • esc close", p, boxW)

proc readerWrappedCount*(lines: seq[string]; width: int): int =
  let boxW = clamp(width - 10, 50, 92)
  for raw in lines:
    if raw.len == 0:
      inc result
    else:
      result += wrap(raw, boxW).split('\n').len

proc renderReaderModal*(m: TempApp): string =
  let p = tuiPalette()
  let boxW = clamp(m.width - 10, 50, 92)
  let maxBody = max(6, m.height - 12)
  var wrapped: seq[string]
  for raw in m.overlayLines:
    if raw.len == 0:
      wrapped.add("")
    else:
      for wl in wrap(raw, boxW).split('\n'):
        wrapped.add(wl)
  let maxScroll = max(0, wrapped.len - maxBody)
  let startIdx = clamp(m.overlayScroll, 0, maxScroll)
  let endIdx = min(wrapped.len, startIdx + maxBody)
  var body: seq[string]
  for i in startIdx ..< endIdx:
    let ln = wrapped[i]
    let fg = if ln.startsWith("#"): p.primary else: p.text
    body.add(newStyle().foreground(fg).render(clipText(ln, boxW)))
  if body.len == 0:
    body.add(newStyle().foreground(p.muted).render("(empty)"))
  let pos =
    if wrapped.len > maxBody: "L" & $(startIdx + 1) & "-" & $endIdx & "/" &
        $wrapped.len & " • "
    else: ""
  let editHint = if m.overlayEditPath.len > 0: "e edit in $EDITOR • " else: ""
  dialogBox(m.overlayTitle, body.join("\n"), pos & editHint &
      "j/k scroll • esc close", p, boxW)

proc renderSearchModal*(m: TempApp): string =
  let p = tuiPalette()
  let boxW = clamp(m.width - 10, 52, 82)
  let maxHits = max(4, min(10, (m.height - 16) div 2))
  var parts = @[renderFormField("Query (full-text across store)",
      m.search.input, true, boxW, p), ""]
  if m.search.input.value().strip().len == 0:
    parts.add(newStyle().foreground(p.muted).italic.render(
        "Type to search templates, agents, skills, and rules…"))
  elif m.search.hits.len == 0:
    parts.add(newStyle().foreground(p.statusEmpty).italic.render("No matches found."))
  else:
    let startIdx = max(0, min(m.search.cursor - maxHits div 2,
        max(0, m.search.hits.len - maxHits)))
    let endIdx = min(m.search.hits.len, startIdx + maxHits)
    for i in startIdx ..< endIdx:
      let h = m.search.hits[i]
      let sel = i == m.search.cursor
      let bg = if sel: p.rowBgSelected elif (i mod 2) ==
          1: p.rowBgAlt else: p.rowBg
      let bar = cell(if sel: "┃ " else: "  ", 2, if sel: p.primary else: bg,
          bg, isBold = sel)
      let tag = cell("[" & h.kind & "]", 11, p.tag, bg)
      let ttl = cell(h.title, max(10, boxW - 13),
          if sel: p.primary else: p.text, bg, isBold = sel)
      parts.add(bar & tag & ttl)
      parts.add(bar & cell(if h.subtitle.len > 0: h.subtitle else: "—",
          max(10, boxW - 2), p.muted, bg, isItalic = true))
  dialogBox("Search Store (" & $m.search.hits.len & " hits)", parts.join("\n"),
      "↑/↓ move • enter open • ctrl+e $EDITOR • esc close", p, boxW)

proc renderSkillSelectModal*(m: TempApp): string =
  let p = tuiPalette()
  let boxW = clamp(m.width - 12, 50, 78)
  let maxRows = max(4, min(10, (m.height - 14) div 2))
  var rows = @[
    newStyle().foreground(p.muted).italic.render(
        "Source: " & clipText(m.skillSelect.sourceRaw, boxW - 8)),
    "",
  ]
  let startIdx = max(0, min(m.skillSelect.cursor - maxRows div 2,
      max(0, m.skillSelect.skills.len - maxRows)))
  let endIdx = min(m.skillSelect.skills.len, startIdx + maxRows)
  for i in startIdx ..< endIdx:
    let sk = m.skillSelect.skills[i]
    let sel = i == m.skillSelect.cursor
    let checked = i < m.skillSelect.selected.len and m.skillSelect.selected[i]
    let bg = if sel: p.rowBgSelected elif (i mod 2) ==
        1: p.rowBgAlt else: p.rowBg
    let bar = cell(if sel: "┃ " else: "  ", 2, if sel: p.primary else: bg, bg, isBold = sel)
    let box = cell(if checked: "[✓] " else: "[ ] ", 4,
        if checked: p.ok else: p.muted, bg, isBold = checked)
    let nameW = max(10, boxW - 18)
    let nm = cell(sk.name, nameW, if sel: p.primary else: p.text, bg, isBold = sel)
    let fc = cell($sk.files.len & " files", 12, p.tag, bg, al = alRight)
    rows.add(bar & box & nm & fc)
    let descText = if sk.description.len > 0: sk.description else: sk.relDir
    rows.add(bar & cell("    " & descText, max(10, boxW - 2), p.muted, bg,
        isItalic = true))
  var count = 0
  for b in m.skillSelect.selected:
    if b: inc count
  let title = "Install Skills (" & $count & "/" & $m.skillSelect.skills.len &
      " selected)"
  dialogBox(title, rows.join("\n"),
      "space toggle • a all/none • enter install • esc cancel", p, boxW)

proc composeModal*(baseView, modal: string): string =
  overlayCentered(dimBackdrop(baseView, tuiPalette()), modal)
