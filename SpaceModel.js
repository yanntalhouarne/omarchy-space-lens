.pragma library

// Pure, deterministic model for Space Lens:
// - Squarified treemap layout (Bruls, Huizing, van Wijk 2000)
// - Theme-aware 8-slot categorical palette parser with contrast selection
// - Strict markup neutralization for shared tooltip / notification sinks
// - Protected path guardrails and response payload validation / bounding
// - Locale-friendly byte, percent, and age formatting
// - Deterministic demo dataset for `omarchy agent look plugin` preview states

var MAX_ITEMS = 200
var MAX_TREEMAP_TILES = 18
var MAX_NAME_LEN = 120
var MAX_PATH_LEN = 1024
var MAX_LABEL_LEN = 80
var MAX_ERROR_LEN = 240
var MIN_TILE_SHARE = 0.008

var CATEGORY_META = {
  code:      { glyph: "󰅴", slot: 0 },
  media:     { glyph: "󰋩", slot: 1 },
  video:     { glyph: "󰕧", slot: 1 },
  audio:     { glyph: "󰝚", slot: 2 },
  archives:  { glyph: "󰗄", slot: 3 },
  caches:    { glyph: "󰃢", slot: 4 },
  documents: { glyph: "󰈙", slot: 5 },
  system:    { glyph: "󰒓", slot: 6 },
  folder:    { glyph: "󰉋", slot: 0 },
  file:      { glyph: "󰈔", slot: 5 },
  other:     { glyph: "󰉋", slot: 7 }
}

// Neutralize markup-shaped dynamic text before passing it to Omarchy-owned
// components whose internal Text.textFormat cannot be forced to PlainText
// (e.g. WidgetButton.tooltipText, Button.tooltipText, desktop notifications).
// Replaces `<` and `>` with visually equivalent Unicode lookalikes that Qt's
// Qt::mightBeRichText() never classifies as HTML, and strips ASCII controls.
function neutralizeMarkup(value, maxLen) {
  var limit = (typeof maxLen === "number" && maxLen > 0) ? Math.floor(maxLen) : 240
  if (value === null || value === undefined) return ""
  var str = String(value)
  // Strip NUL and C0/C1 control chars except newline/tab (collapsed to space unless single-line)
  str = str.replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F-\u009F]/g, "")
  str = str.replace(/[\u202A-\u202E\u2066-\u2069]/g, "")
  // Defang HTML/rich-text metacharacters so Qt AutoText never parses tags or entities
  str = str.replace(/</g, "\u2039").replace(/>/g, "\u203A")
  str = str.replace(/&([a-zA-Z][a-zA-Z0-9]{1,12}|#[0-9]{1,7}|#x[0-9a-fA-F]{1,6});/g, "&\u200B$1;")
  if (str.length > limit) {
    str = str.slice(0, Math.max(1, limit - 1)) + "\u2026"
  }
  return str
}

function neutralizeInline(value, maxLen) {
  return neutralizeMarkup(String(value === null || value === undefined ? "" : value).replace(/[\r\n\t]+/g, " "), maxLen).trim()
}

function truncateText(value, maxLen) {
  var limit = (typeof maxLen === "number" && maxLen > 0) ? Math.floor(maxLen) : MAX_NAME_LEN
  var str = String(value === null || value === undefined ? "" : value)
  str = str.replace(/[\u0000-\u001F\u007F-\u009F]/g, " ")
  if (str.length <= limit) return str
  return str.slice(0, Math.max(1, limit - 1)) + "\u2026"
}

function clampNumber(value, minVal, maxVal, fallback) {
  var n = Number(value)
  if (!isFinite(n)) return fallback
  if (n < minVal) return minVal
  if (n > maxVal) return maxVal
  return n
}

function safeBytes(value) {
  var n = Number(value)
  if (!isFinite(n) || n < 0) return 0
  if (n > 1e17) return 1e17
  return Math.floor(n)
}

function sanitizePath(value) {
  if (typeof value !== "string") return ""
  if (value.indexOf("\u0000") !== -1) return ""
  if (/[\u0001-\u001F\u007F]/.test(value)) return ""
  var trimmed = value.trim()
  if (trimmed.length === 0 || trimmed.length > MAX_PATH_LEN) return ""
  if (trimmed.charAt(0) !== "/") return ""
  // Reject dot-dot segments for traversal defense
  var parts = trimmed.split("/")
  for (var i = 0; i < parts.length; i++) {
    if (parts[i] === "..") return ""
  }
  if (trimmed.length > 1) {
    trimmed = trimmed.replace(/\/+$/, "")
    if (trimmed === "") trimmed = "/"
  }
  return trimmed
}

function sanitizeDevicePath(value) {
  if (typeof value !== "string") return ""
  var trimmed = value.trim()
  if (!/^\/dev\/[A-Za-z0-9._\/-]{1,64}$/.test(trimmed)) return ""
  if (trimmed.indexOf("..") !== -1 || trimmed.indexOf("//") !== -1) return ""
  return trimmed
}

function isProtectedPath(path, homeDir) {
  var clean = sanitizePath(path)
  if (!clean) return true
  var sysProtected = [
    "/", "/bin", "/boot", "/dev", "/etc", "/home", "/lib", "/lib64",
    "/mnt", "/opt", "/proc", "/root", "/run", "/sbin", "/srv", "/sys",
    "/tmp", "/usr", "/var"
  ]
  for (var i = 0; i < sysProtected.length; i++) {
    if (clean === sysProtected[i]) return true
  }
  var home = sanitizePath(homeDir || "")
  if (home) {
    if (clean === home) return true
    // Refuse moving anything outside home directory to Trash from Space Lens
    if (clean.indexOf(home + "/") !== 0) return true
    var userProtected = [
      home + "/Desktop",
      home + "/Documents",
      home + "/Downloads",
      home + "/Music",
      home + "/Pictures",
      home + "/Videos",
      home + "/.config",
      home + "/.config/omarchy",
      home + "/.local",
      home + "/.local/share",
      home + "/.local/share/Trash",
      home + "/.local/state",
      home + "/.cache",
      home + "/.ssh",
      home + "/.gnupg",
      home + "/.pki"
    ]
    for (var j = 0; j < userProtected.length; j++) {
      if (clean === userProtected[j]) return true
    }
    if (clean.indexOf(home + "/.ssh/") === 0 || clean.indexOf(home + "/.gnupg/") === 0) {
      return true
    }
  }
  return false
}

function displayPath(path, homeDir) {
  var clean = sanitizePath(path)
  if (!clean) return ""
  var home = sanitizePath(homeDir || "")
  if (home && clean === home) return "~"
  if (home && clean.indexOf(home + "/") === 0) {
    return "~" + clean.slice(home.length)
  }
  return clean
}

function parentPath(path, stopRoot) {
  var clean = sanitizePath(path)
  if (!clean || clean === "/") return "/"
  var stop = sanitizePath(stopRoot || "/")
  if (stop && clean === stop) return stop
  var idx = clean.lastIndexOf("/")
  var up = idx <= 0 ? "/" : clean.slice(0, idx)
  if (stop && stop !== "/" && up.indexOf(stop) !== 0) return stop
  return up
}

function buildBreadcrumbs(currentPath, rootPath, homeDir) {
  var cur = sanitizePath(currentPath) || sanitizePath(homeDir) || "/"
  var root = sanitizePath(rootPath) || "/"
  var home = sanitizePath(homeDir || "")
  if (cur.indexOf(root) !== 0) root = "/"

  var crumbs = []
  var rootLabel = root === "/" ? "/" : (home && root === home ? "~" : root.split("/").pop())
  crumbs.push({ label: truncateText(rootLabel, 24), path: root, isCurrent: cur === root })

  if (cur !== root) {
    var rel = root === "/" ? cur.slice(1) : cur.slice(root.length + 1)
    var segments = rel.split("/").filter(function(s) { return s.length > 0 })
    var acc = root === "/" ? "" : root
    for (var i = 0; i < segments.length; i++) {
      acc += "/" + segments[i]
      crumbs.push({
        label: truncateText(segments[i], 24),
        path: acc,
        isCurrent: i === segments.length - 1
      })
    }
  }

  // Collapse middle breadcrumbs if deeper than 4 levels so bar stays single-line
  if (crumbs.length > 4) {
    return [
      crumbs[0],
      { label: "\u2026", path: crumbs[crumbs.length - 3].path, isCurrent: false, collapsed: true },
      crumbs[crumbs.length - 2],
      crumbs[crumbs.length - 1]
    ]
  }
  return crumbs
}

function defaultNumberFormatter(value, decimals) {
  var n = Number(value)
  if (!isFinite(n)) return "0"
  return decimals > 0 ? n.toFixed(decimals) : String(Math.round(n))
}

function formatBytes(bytes, numFmt) {
  var fmt = typeof numFmt === "function" ? numFmt : defaultNumberFormatter
  var b = safeBytes(bytes)
  if (b < 1000) return fmt(b, 0) + " B"
  var units = ["KB", "MB", "GB", "TB", "PB"]
  var val = b / 1000
  var idx = 0
  while (val >= 999.5 && idx < units.length - 1) {
    val /= 1000
    idx++
  }
  var decimals = val >= 100 ? 0 : (val >= 10 ? 1 : 2)
  // Clean trailing .00 / .0 while keeping locale decimal when non-zero
  var rounded = Number(val.toFixed(decimals))
  if (decimals === 2 && Math.abs(rounded * 10 - Math.round(rounded * 10)) < 1e-6) decimals = 1
  if (decimals === 1 && Math.abs(rounded - Math.round(rounded)) < 1e-6) decimals = 0
  return fmt(rounded, decimals) + " " + units[idx]
}

function formatCompactBytes(bytes, numFmt) {
  var fmt = typeof numFmt === "function" ? numFmt : defaultNumberFormatter
  var b = safeBytes(bytes)
  if (b < 1000) return fmt(b, 0) + "B"
  var units = ["K", "M", "G", "T", "P"]
  var val = b / 1000
  var idx = 0
  while (val >= 999.5 && idx < units.length - 1) {
    val /= 1000
    idx++
  }
  var decimals = val >= 10 ? 0 : 1
  var rounded = Number(val.toFixed(decimals))
  if (decimals === 1 && Math.abs(rounded - Math.round(rounded)) < 1e-6) decimals = 0
  return fmt(rounded, decimals) + units[idx]
}

function formatPercent(ratio, numFmt) {
  var fmt = typeof numFmt === "function" ? numFmt : defaultNumberFormatter
  var pct = clampNumber(Number(ratio) * 100, 0, 100, 0)
  if (pct > 0 && pct < 1) return "<" + fmt(1, 0) + "%"
  var decimals = pct < 10 && Math.abs(pct - Math.round(pct)) >= 0.05 ? 1 : 0
  return fmt(pct, decimals) + "%"
}

function formatBarLabel(summary, mode, vertical, numFmt) {
  var fmt = typeof numFmt === "function" ? numFmt : defaultNumberFormatter
  var m = String(mode || "free")
  if (!summary || !summary.totalBytes) {
    return vertical ? "󰋊" : "󰋊 —"
  }
  if (m === "icon") return "󰋊"
  var val = ""
  if (m === "usedPct") {
    val = fmt(Math.round(clampNumber(summary.usedPercent, 0, 100, 0)), 0) + "%"
  } else if (m === "used") {
    val = formatCompactBytes(summary.usedBytes, fmt)
  } else {
    val = formatCompactBytes(summary.freeBytes, fmt)
  }
  if (vertical) return "󰋊\n" + val
  return "󰋊 " + val
}

function categoryGlyph(category, isDir) {
  if (category && CATEGORY_META[category]) {
    if (isDir && (category === "file" || category === "folder")) return "󰉋"
    return CATEGORY_META[category].glyph
  }
  return isDir ? "󰉋" : "󰈔"
}

function categorySlot(category, fallbackIndex) {
  if (category && CATEGORY_META[category] !== undefined && category !== "folder") {
    return CATEGORY_META[category].slot
  }
  return Math.abs(Math.floor(fallbackIndex || 0)) % 7
}

// --- Color parsing & theme-harmonious treemap palette ---

function parseHexColor(value) {
  if (typeof value !== "string") return null
  var m = value.trim().match(/^#([0-9a-fA-F]{6})$/)
  if (!m) return null
  var hex = m[1]
  return {
    r: parseInt(hex.slice(0, 2), 16),
    g: parseInt(hex.slice(2, 4), 16),
    b: parseInt(hex.slice(4, 6), 16),
    hex: "#" + hex.toLowerCase()
  }
}

function rgbToHex(r, g, b) {
  function ch(v) {
    var c = Math.max(0, Math.min(255, Math.round(v)))
    var s = c.toString(16)
    return s.length === 1 ? "0" + s : s
  }
  return "#" + ch(r) + ch(g) + ch(b)
}

function mixHex(hexA, hexB, t) {
  var a = parseHexColor(hexA)
  var b = parseHexColor(hexB)
  if (!a || !b) return hexA || hexB || "#6b7280"
  var k = clampNumber(t, 0, 1, 0.5)
  return rgbToHex(
    a.r + (b.r - a.r) * k,
    a.g + (b.g - a.g) * k,
    a.b + (b.b - a.b) * k
  )
}

function relativeLuminance(hex) {
  var c = parseHexColor(hex)
  if (!c) return 0
  function lin(u) {
    var s = u / 255
    return s <= 0.03928 ? s / 12.92 : Math.pow((s + 0.055) / 1.055, 2.4)
  }
  return 0.2126 * lin(c.r) + 0.7152 * lin(c.g) + 0.0722 * lin(c.b)
}

function contrastRatio(hexA, hexB) {
  var la = relativeLuminance(hexA)
  var lb = relativeLuminance(hexB)
  var hi = Math.max(la, lb)
  var lo = Math.min(la, lb)
  return (hi + 0.05) / (lo + 0.05)
}

function pickContrastText(bgHex, lightCandidate, darkCandidate) {
  var light = parseHexColor(lightCandidate) ? lightCandidate : "#f8fafc"
  var dark = parseHexColor(darkCandidate) ? darkCandidate : "#111317"
  var cl = contrastRatio(bgHex, light)
  var cd = contrastRatio(bgHex, dark)
  if (Math.max(cl, cd) < 3.6) {
    // Fallback to pure crisp dark/light if theme candidates are low contrast
    return contrastRatio(bgHex, "#ffffff") >= contrastRatio(bgHex, "#0d0f12")
      ? "#ffffff"
      : "#0d0f12"
  }
  return cl >= cd ? light : dark
}

function colorDistance(hexA, hexB) {
  var a = parseHexColor(hexA)
  var b = parseHexColor(hexB)
  if (!a || !b) return 0
  var dr = a.r - b.r
  var dg = a.g - b.g
  var db = a.b - b.b
  return Math.sqrt(dr * dr + dg * dg + db * db)
}

// Parse flat TOML colors.toml (supports both named Omarchy tokens and Base16/color0..15).
function parseColorsToml(raw) {
  var out = {}
  if (typeof raw !== "string" || !raw) return out
  var lines = raw.split("\n")
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i].replace(/^\s+|\s+$/g, "")
    if (!line || line.charAt(0) === "#") continue
    var m = line.match(/^([A-Za-z0-9_-]+)\s*=\s*["']([^"']+)["']/)
    if (!m) continue
    out[m[1].toLowerCase()] = m[2].trim()
  }
  return out
}

// Build an 8-slot treemap tile palette directly from the active Omarchy theme.
// Each slot returns { fill, fillHover, border, text, subtext }.
function buildThemePalette(tomlRaw, fallbackColors) {
  var fb = fallbackColors || {}
  var bg = parseHexColor(fb.background) ? fb.background : "#101315"
  var fg = parseHexColor(fb.foreground) ? fb.foreground : "#eef1f2"
  var accent = parseHexColor(fb.accent) ? fb.accent : "#89b4fa"
  var warning = parseHexColor(fb.warning) ? fb.warning : "#e0af68"
  var urgent = parseHexColor(fb.urgent) ? fb.urgent : "#f38ba8"
  var muted = parseHexColor(fb.muted) ? fb.muted : "#585b70"

  var parsed = parseColorsToml(tomlRaw || "")
  if (parseHexColor(parsed.background)) bg = parsed.background
  if (parseHexColor(parsed.foreground)) fg = parsed.foreground
  if (parseHexColor(parsed.accent)) accent = parsed.accent
  if (parseHexColor(parsed.muted)) muted = parsed.muted

  var isLight = parsed.mode === "light" || relativeLuminance(bg) > 0.45

  function pickValid(keys, defHex) {
    for (var i = 0; i < keys.length; i++) {
      var val = parsed[keys[i]]
      if (parseHexColor(val)) return val
    }
    return defHex
  }

  var rawSlots = [
    pickValid(["blue", "color4", "accent"], accent),
    pickValid(["green", "color2", "bright_green"], mixHex(accent, "#74c7ec", 0.45)),
    pickValid(["cyan", "color6", "bright_cyan"], mixHex(accent, fg, 0.25)),
    pickValid(["magenta", "color5", "bright_magenta"], mixHex(accent, urgent, 0.45)),
    pickValid(["yellow", "color3", "bright_yellow"], warning),
    pickValid(["red", "color1", "bright_red"], urgent),
    pickValid(["bright_blue", "color12", "active_tab_background"], mixHex(accent, muted, 0.35)),
    muted
  ]

  // Deduplicate slots that share identical hex values (some monochrome themes alias blue=accent)
  var distinct = []
  for (var s = 0; s < rawSlots.length; s++) {
    var candidate = rawSlots[s]
    var tooClose = false
    for (var p = 0; p < distinct.length; p++) {
      if (colorDistance(candidate, distinct[p]) < 24) {
        tooClose = true
        break
      }
    }
    if (tooClose) {
      var target = (s % 2 === 0) ? (isLight ? "#1f2937" : "#f8fafc") : bg
      candidate = mixHex(candidate, target, 0.18 + (s % 3) * 0.1)
    }
    distinct.push(candidate)
  }

  var slots = []
  for (var i = 0; i < distinct.length; i++) {
    var base = distinct[i]
    // Ground each tile into the popup surface so it looks rich and cohesive,
    // keeping dark-theme tiles deep enough for crisp light labels across every tile
    var fill = (i === 7)
      ? mixHex(bg, fg, isLight ? 0.14 : 0.14)
      : mixHex(base, bg, isLight ? 0.42 : 0.48)
    // Keep dark-theme tiles uniformly deep & rich so light foreground text always passes WCAG AA
    if (!isLight) {
      var guard = 0
      while (relativeLuminance(fill) > 0.145 && guard < 5) {
        fill = mixHex(fill, bg, 0.24)
        guard++
      }
      if (colorDistance(fill, bg) < 34) {
        fill = mixHex(fill, base, 0.30)
      }
    } else {
      var lguard = 0
      while (relativeLuminance(fill) < 0.58 && lguard < 5) {
        fill = mixHex(fill, "#ffffff", 0.25)
        lguard++
      }
      if (colorDistance(fill, bg) < 30) {
        fill = mixHex(fill, base, 0.30)
      }
    }
    var fillHover = mixHex(fill, isLight ? "#000000" : "#ffffff", 0.12)
    var border = mixHex(base, fg, isLight ? 0.16 : 0.28)
    var text = (!isLight && contrastRatio(fill, fg) >= 4.5)
      ? fg
      : ((isLight && contrastRatio(fill, fg) >= 4.5)
        ? fg
        : pickContrastText(fill, isLight ? "#ffffff" : fg, isLight ? fg : bg))
    var subtext = mixHex(text, fill, 0.22)
    slots.push({
      swatch: base,
      fill: fill,
      fillHover: fillHover,
      border: border,
      text: text,
      subtext: subtext
    })
  }
  return { isLight: isLight, slots: slots }
}

// --- Squarified Treemap Layout ---

function worstAspectRatio(rowAreas, shortSide) {
  if (!rowAreas.length || shortSide <= 0) return Infinity
  var sum = 0
  var maxA = 0
  var minA = Infinity
  for (var i = 0; i < rowAreas.length; i++) {
    var a = rowAreas[i]
    sum += a
    if (a > maxA) maxA = a
    if (a < minA) minA = a
  }
  if (minA <= 0 || sum <= 0) return Infinity
  var s2 = shortSide * shortSide
  var sum2 = sum * sum
  return Math.max((s2 * maxA) / sum2, sum2 / (s2 * minA))
}

function layoutRow(row, rect, totalRowArea, horizontal, results) {
  if (!row.length || totalRowArea <= 0) return
  if (horizontal) {
    // Strip spans full height along left edge
    var stripW = rect.h > 0 ? totalRowArea / rect.h : 0
    var curY = rect.y
    for (var i = 0; i < row.length; i++) {
      var h = (i === row.length - 1) ? (rect.y + rect.h - curY) : (stripW > 0 ? row[i]._area / stripW : 0)
      results.push({
        item: row[i].item,
        rawX: rect.x,
        rawY: curY,
        rawW: Math.max(0, stripW),
        rawH: Math.max(0, h)
      })
      curY += h
    }
    rect.x += stripW
    rect.w = Math.max(0, rect.w - stripW)
  } else {
    // Strip spans full width along top edge
    var stripH = rect.w > 0 ? totalRowArea / rect.w : 0
    var curX = rect.x
    for (var j = 0; j < row.length; j++) {
      var w = (j === row.length - 1) ? (rect.x + rect.w - curX) : (stripH > 0 ? row[j]._area / stripH : 0)
      results.push({
        item: row[j].item,
        rawX: curX,
        rawY: rect.y,
        rawW: Math.max(0, w),
        rawH: Math.max(0, stripH)
      })
      curX += w
    }
    rect.y += stripH
    rect.h = Math.max(0, rect.h - stripH)
  }
}

// Compute squarified treemap rectangles inside (width x height).
// Small tail items are grouped into a single synthetic `isOther: true` tile.
function computeTreemap(items, width, height, options) {
  var w = Number(width) || 0
  var h = Number(height) || 0
  if (!Array.isArray(items) || items.length === 0 || w <= 2 || h <= 2) {
    return { tiles: [], otherItems: [], totalBytes: 0 }
  }
  var opts = options || {}
  var gap = clampNumber(opts.gap !== undefined ? opts.gap : 3, 0, 12, 3)
  var maxTiles = Math.max(3, Math.floor(opts.maxTiles || MAX_TREEMAP_TILES))
  var minShare = clampNumber(opts.minShare !== undefined ? opts.minShare : MIN_TILE_SHARE, 0, 0.2, MIN_TILE_SHARE)
  var otherLabel = typeof opts.otherLabel === "string" && opts.otherLabel ? opts.otherLabel : "Other"

  // Copy & sort positive-size items descending
  var positive = []
  var totalBytes = 0
  for (var i = 0; i < items.length; i++) {
    var it = items[i]
    var b = safeBytes(it && it.bytes)
    if (b <= 0) continue
    totalBytes += b
    positive.push(it)
  }
  if (totalBytes <= 0 || positive.length === 0) {
    return { tiles: [], otherItems: [], totalBytes: 0 }
  }
  positive.sort(function(a, b) {
    return safeBytes(b.bytes) - safeBytes(a.bytes)
  })

  // Partition into primary tiles + grouped "Other" tail
  var primary = []
  var otherItems = []
  var otherBytes = 0
  for (var k = 0; k < positive.length; k++) {
    var entry = positive[k]
    var share = safeBytes(entry.bytes) / totalBytes
    var roomLeft = maxTiles - 1
    if (primary.length < 2 || (primary.length < roomLeft && share >= minShare)) {
      primary.push(entry)
    } else if (primary.length === roomLeft && k === positive.length - 1 && share >= minShare) {
      primary.push(entry)
    } else {
      otherItems.push(entry)
      otherBytes += safeBytes(entry.bytes)
    }
  }
  if (otherItems.length === 1) {
    primary.push(otherItems[0])
    otherItems = []
    otherBytes = 0
  } else if (otherItems.length > 1 && otherBytes > 0) {
    primary.push({
      id: "__other__",
      name: otherLabel,
      path: "",
      bytes: otherBytes,
      isDir: false,
      isOther: true,
      category: "other",
      childCount: otherItems.length
    })
  }

  var totalArea = w * h
  var nodes = []
  for (var n = 0; n < primary.length; n++) {
    var pBytes = safeBytes(primary[n].bytes)
    nodes.push({
      item: primary[n],
      _area: (pBytes / totalBytes) * totalArea
    })
  }

  var rect = { x: 0, y: 0, w: w, h: h }
  var placed = []
  var row = []
  var rowAreas = []
  var rowSum = 0
  var idx = 0

  while (idx < nodes.length) {
    var cur = nodes[idx]
    var shortSide = Math.min(rect.w, rect.h)
    if (row.length === 0) {
      row.push(cur)
      rowAreas.push(cur._area)
      rowSum = cur._area
      idx++
    } else {
      var curWorst = worstAspectRatio(rowAreas, shortSide)
      rowAreas.push(cur._area)
      var nextWorst = worstAspectRatio(rowAreas, shortSide)
      if (nextWorst <= curWorst) {
        row.push(cur)
        rowSum += cur._area
        idx++
      } else {
        rowAreas.pop()
        layoutRow(row, rect, rowSum, rect.w >= rect.h, placed)
        row = []
        rowAreas = []
        rowSum = 0
      }
    }
  }
  if (row.length > 0) {
    layoutRow(row, rect, rowSum, rect.w >= rect.h, placed)
  }

  // Convert raw boxes into crisp, non-overlapping inset tiles
  var halfGap = gap / 2
  var tiles = []
  for (var t = 0; t < placed.length; t++) {
    var pl = placed[t]
    var x1 = Math.max(0, pl.rawX + (pl.rawX > 0.5 ? halfGap : 0))
    var y1 = Math.max(0, pl.rawY + (pl.rawY > 0.5 ? halfGap : 0))
    var x2 = Math.min(w, pl.rawX + pl.rawW - (pl.rawX + pl.rawW < w - 0.5 ? halfGap : 0))
    var y2 = Math.min(h, pl.rawY + pl.rawH - (pl.rawY + pl.rawH < h - 0.5 ? halfGap : 0))
    var tw = Math.max(1, x2 - x1)
    var th = Math.max(1, y2 - y1)
    var src = pl.item
    var ratio = safeBytes(src.bytes) / totalBytes
    var slot = src.isOther ? 7 : (src.colorSlot !== undefined ? src.colorSlot : (t % 7))
    tiles.push({
      id: String(src.id || src.path || ("tile-" + t)),
      name: truncateText(src.name || "", MAX_NAME_LEN),
      path: src.isOther ? "" : sanitizePath(src.path || ""),
      bytes: safeBytes(src.bytes),
      ratio: ratio,
      isDir: Boolean(src.isDir),
      isOther: Boolean(src.isOther),
      partial: Boolean(src.partial),
      category: String(src.category || (src.isDir ? "folder" : "file")),
      glyph: src.isOther ? "󰕮" : categoryGlyph(src.category, src.isDir),
      childCount: Math.max(0, Math.floor(Number(src.childCount) || 0)),
      colorSlot: slot,
      x: Math.round(x1 * 10) / 10,
      y: Math.round(y1 * 10) / 10,
      w: Math.round(tw * 10) / 10,
      h: Math.round(th * 10) / 10,
      showLabel: tw >= 56 && th >= 26,
      showSize: tw >= 64 && th >= 44,
      showPercent: tw >= 96 && th >= 60,
      showGlyph: tw >= 32 && th >= 24
    })
  }

  return { tiles: tiles, otherItems: otherItems, totalBytes: totalBytes }
}

// --- JSON Payload Validators & Normalizers ---

function parseJsonSafe(raw) {
  if (typeof raw !== "string") return null
  var trimmed = raw.trim()
  if (!trimmed || trimmed.length > 4 * 1024 * 1024) return null
  try {
    var parsed = JSON.parse(trimmed)
    return (parsed && typeof parsed === "object") ? parsed : null
  } catch (e) {
    return null
  }
}

function normalizeDrive(raw) {
  if (!raw || typeof raw !== "object") return null
  var total = safeBytes(raw.totalBytes || raw.sizeBytes)
  var avail = safeBytes(raw.freeBytes)
  var used = safeBytes(raw.usedBytes)
  if (used === 0 && total > 0 && avail > 0 && raw.mounted) {
    used = Math.max(0, total - avail)
  }
  var pct = total > 0 ? clampNumber((used / total) * 100, 0, 100, 0) : 0
  return {
    id: truncateText(raw.id || raw.device || raw.mountpoint || "drive", 96),
    name: truncateText(raw.name || raw.label || raw.mountpoint || raw.device || "Drive", MAX_LABEL_LEN),
    device: sanitizeDevicePath(raw.device || ""),
    parentDisk: sanitizeDevicePath(raw.parentDisk || ""),
    mountpoint: sanitizePath(raw.mountpoint || ""),
    fstype: truncateText(raw.fstype || "", 24),
    transport: truncateText(raw.transport || "", 24),
    model: truncateText(raw.model || "", 64),
    encrypted: Boolean(raw.encrypted),
    removable: Boolean(raw.removable),
    mounted: Boolean(raw.mounted && sanitizePath(raw.mountpoint || "")),
    isSystem: Boolean(raw.isSystem),
    totalBytes: total,
    usedBytes: used,
    freeBytes: avail,
    usedPercent: Math.round(pct * 10) / 10
  }
}

function parseSummaryPayload(raw) {
  var data = typeof raw === "string" ? parseJsonSafe(raw) : raw
  if (!data || data.ok === false) return null
  var total = safeBytes(data.totalBytes)
  var free = safeBytes(data.freeBytes)
  var used = safeBytes(data.usedBytes)
  if (used === 0 && total > 0 && free <= total) used = total - free
  var pct = total > 0 ? clampNumber(data.usedPercent !== undefined ? data.usedPercent : (used / total) * 100, 0, 100, 0) : 0
  var drives = []
  if (Array.isArray(data.drives)) {
    var dLimit = Math.min(data.drives.length, 32)
    for (var i = 0; i < dLimit; i++) {
      var nd = normalizeDrive(data.drives[i])
      if (nd) drives.push(nd)
    }
  }
  var removableCount = 0
  var removableNames = []
  for (var j = 0; j < drives.length; j++) {
    if (drives[j].removable) {
      removableCount++
      if (removableNames.length < 4) removableNames.push(drives[j].name)
    }
  }
  return {
    mountpoint: sanitizePath(data.mountpoint || "/") || "/",
    homeMountpoint: sanitizePath(data.homeMountpoint || "/") || "/",
    totalBytes: total,
    usedBytes: used,
    freeBytes: free,
    usedPercent: Math.round(pct * 10) / 10,
    trashCount: Math.max(0, Math.min(999999, Math.floor(Number(data.trashCount) || 0))),
    trashBytes: safeBytes(data.trashBytes),
    removableCount: removableCount,
    removableNames: removableNames,
    drives: drives
  }
}

function parseScanPayload(raw) {
  var data = typeof raw === "string" ? parseJsonSafe(raw) : raw
  if (!data) return { ok: false, error: "Invalid scan output", items: [], totalBytes: 0 }
  if (data.ok === false) {
    return { ok: false, error: truncateText(data.error || "Scan failed", MAX_ERROR_LEN), items: [], totalBytes: 0 }
  }
  var path = sanitizePath(data.path || "")
  var rawItems = Array.isArray(data.items) ? data.items : []
  var limit = Math.min(rawItems.length, MAX_ITEMS)
  var items = []
  for (var i = 0; i < limit; i++) {
    var it = rawItems[i]
    if (!it || typeof it !== "object") continue
    var itemPath = sanitizePath(it.path || "")
    if (!itemPath) continue
    items.push({
      id: itemPath,
      name: truncateText(it.name || itemPath.split("/").pop() || itemPath, MAX_NAME_LEN),
      path: itemPath,
      bytes: safeBytes(it.bytes),
      isDir: Boolean(it.isDir),
      partial: Boolean(it.partial),
      category: truncateText(it.category || (it.isDir ? "folder" : "file"), 24),
      childCount: Math.max(0, Math.floor(Number(it.childCount) || 0)),
      mtime: Math.max(0, Math.floor(Number(it.mtime) || 0))
    })
  }
  items.sort(function(a, b) { return b.bytes - a.bytes })
  return {
    ok: true,
    path: path,
    totalBytes: safeBytes(data.totalBytes),
    fileCount: Math.max(0, Math.floor(Number(data.fileCount) || 0)),
    durationMs: Math.max(0, Math.floor(Number(data.durationMs) || 0)),
    cached: Boolean(data.cached),
    capped: Boolean(data.capped),
    partial: Boolean(data.partial),
    volumeTotalBytes: safeBytes(data.volumeTotalBytes),
    volumeFreeBytes: safeBytes(data.volumeFreeBytes),
    volumeUsedBytes: safeBytes(data.volumeUsedBytes),
    items: items
  }
}

function parseReclaimPayload(raw) {
  var data = typeof raw === "string" ? parseJsonSafe(raw) : raw
  if (!data) return { ok: false, error: "Invalid reclaim output", groups: [], trashItems: [], totalReclaimableBytes: 0 }
  if (data.ok === false) {
    return { ok: false, error: truncateText(data.error || "Reclaim scan failed", MAX_ERROR_LEN), groups: [], trashItems: [], totalReclaimableBytes: 0 }
  }
  var groups = []
  var rawGroups = Array.isArray(data.groups) ? data.groups : []
  for (var g = 0; g < Math.min(rawGroups.length, 16); g++) {
    var rg = rawGroups[g]
    if (!rg || typeof rg !== "object") continue
    var gItems = []
    var rItems = Array.isArray(rg.items) ? rg.items : []
    for (var i = 0; i < Math.min(rItems.length, 80); i++) {
      var ri = rItems[i]
      if (!ri || typeof ri !== "object") continue
      var p = sanitizePath(ri.path || "")
      var tName = truncateText(ri.trashName || "", 200)
      if (!p && !tName) continue
      gItems.push({
        id: truncateText(ri.id || p || tName, 256),
        name: truncateText(ri.name || "", MAX_NAME_LEN),
        subtitle: truncateText(ri.subtitle || "", MAX_NAME_LEN),
        path: p,
        trashName: tName,
        originalPath: truncateText(ri.originalPath || "", MAX_PATH_LEN),
        deletedAt: truncateText(ri.deletedAt || "", 32),
        bytes: safeBytes(ri.bytes),
        kind: truncateText(ri.kind || rg.id || "cache", 24),
        ageDays: Math.max(0, Math.floor(Number(ri.ageDays) || 0)),
        isDir: Boolean(ri.isDir)
      })
    }
    groups.push({
      id: truncateText(rg.id || ("group-" + g), 32),
      totalBytes: safeBytes(rg.totalBytes),
      itemCount: Math.max(gItems.length, Math.floor(Number(rg.itemCount) || 0)),
      items: gItems
    })
  }
  return {
    ok: true,
    totalReclaimableBytes: safeBytes(data.totalReclaimableBytes),
    durationMs: Math.max(0, Math.floor(Number(data.durationMs) || 0)),
    minLargeFileMB: clampNumber(data.minLargeFileMB, 10, 10240, 100),
    groups: groups
  }
}

function parseDrivesPayload(raw) {
  var data = typeof raw === "string" ? parseJsonSafe(raw) : raw
  if (!data || data.ok === false) {
    return { ok: false, error: truncateText((data && data.error) || "Failed to list drives", MAX_ERROR_LEN), drives: [] }
  }
  var drives = []
  var list = Array.isArray(data.drives) ? data.drives : []
  for (var i = 0; i < Math.min(list.length, 48); i++) {
    var d = normalizeDrive(list[i])
    if (d) drives.push(d)
  }
  return { ok: true, drives: drives }
}

function parseActionPayload(raw) {
  var data = typeof raw === "string" ? parseJsonSafe(raw) : raw
  if (!data) return { ok: false, error: "Unexpected response from helper" }
  return {
    ok: Boolean(data.ok),
    action: truncateText(data.action || "", 32),
    message: truncateText(data.message || "", MAX_ERROR_LEN),
    error: truncateText(data.error || "", MAX_ERROR_LEN),
    freedBytes: safeBytes(data.freedBytes),
    trashName: truncateText(data.trashName || "", 200),
    mountpoint: sanitizePath(data.mountpoint || "")
  }
}

function buildBarTooltip(summary, labels, numFmt) {
  var l = labels || {}
  var header = neutralizeInline(l.title || "Space Lens", 60)
  if (!summary || !summary.totalBytes) {
    return header + "\n" + neutralizeInline(l.loading || "Reading disk space...", 100)
  }
  var lines = [
    header,
    neutralizeInline(
      (l.freeLine || "%1 free of %2 (%3 used)")
        .replace("%1", formatBytes(summary.freeBytes, numFmt))
        .replace("%2", formatBytes(summary.totalBytes, numFmt))
        .replace("%3", formatPercent(summary.usedPercent / 100, numFmt)),
      120
    )
  ]
  if (summary.removableCount > 0) {
    var names = summary.removableNames && summary.removableNames.length
      ? " (" + summary.removableNames.map(function(n) { return neutralizeInline(n, 24) }).join(", ") + ")"
      : ""
    lines.push(neutralizeInline(
      (l.removableLine || "%1 removable drive connected").replace("%1", String(summary.removableCount)) + names,
      140
    ))
  }
  if (summary.trashCount > 0) {
    lines.push(neutralizeInline(
      (l.trashLine || "Trash: %1 (%2 items)")
        .replace("%1", formatBytes(summary.trashBytes, numFmt))
        .replace("%2", String(summary.trashCount)),
      120
    ))
  }
  if (l.hint) lines.push(neutralizeInline(l.hint, 120))
  return lines.join("\n")
}

function buildNotificationArgs(title, body) {
  return [
    "omarchy-notification-send",
    neutralizeInline(title || "Space Lens", 80),
    neutralizeInline(body || "", 200)
  ]
}

// Merge partial inline settings patch into existing widget settings object.
function mergeInlineSettings(existing, patch) {
  var out = {}
  if (existing && typeof existing === "object") {
    for (var k in existing) {
      if (Object.prototype.hasOwnProperty.call(existing, k)) out[k] = existing[k]
    }
  }
  if (patch && typeof patch === "object") {
    for (var p in patch) {
      if (Object.prototype.hasOwnProperty.call(patch, p)) out[p] = patch[p]
    }
  }
  return out
}

// Deterministic sample dataset used only when `demoMode === true`
// (for `omarchy agent look plugin` and marketplace `preview.png`).
function buildDemoState(variant) {
  var v = String(variant || "normal")
  var total = 512000000000
  var used = 228400000000
  if (v === "warning") used = 428000000000
  else if (v === "urgent") used = 481500000000
  var free = total - used
  var pct = Math.round((used / total) * 1000) / 10

  var drives = [
    {
      id: "/dev/mapper/root",
      name: "Omarchy NVMe",
      device: "/dev/mapper/root",
      parentDisk: "/dev/nvme0n1",
      mountpoint: "/",
      fstype: "btrfs",
      transport: "nvme",
      model: "Samsung 990 PRO 512GB",
      encrypted: true,
      removable: false,
      mounted: true,
      isSystem: true,
      totalBytes: total,
      usedBytes: used,
      freeBytes: free,
      usedPercent: pct
    },
    {
      id: "/dev/nvme0n1p1",
      name: "EFI Boot",
      device: "/dev/nvme0n1p1",
      parentDisk: "/dev/nvme0n1",
      mountpoint: "/boot",
      fstype: "vfat",
      transport: "nvme",
      model: "Samsung 990 PRO 512GB",
      encrypted: false,
      removable: false,
      mounted: true,
      isSystem: true,
      totalBytes: 2147483648,
      usedBytes: 388000000,
      freeBytes: 1759483648,
      usedPercent: 18.1
    },
    {
      id: "/dev/sda1",
      name: "BACKUP_SSD",
      device: "/dev/sda1",
      parentDisk: "/dev/sda",
      mountpoint: "/run/media/demo/BACKUP_SSD",
      fstype: "exfat",
      transport: "usb",
      model: "SanDisk Extreme Pro",
      encrypted: false,
      removable: true,
      mounted: true,
      isSystem: false,
      totalBytes: 1000000000000,
      usedBytes: 342000000000,
      freeBytes: 658000000000,
      usedPercent: 34.2
    },
    {
      id: "/dev/sdb1",
      name: "CAMERA_SD",
      device: "/dev/sdb1",
      parentDisk: "/dev/sdb",
      mountpoint: "",
      fstype: "exfat",
      transport: "usb",
      model: "Generic SDXC Reader",
      encrypted: false,
      removable: true,
      mounted: false,
      isSystem: false,
      totalBytes: 128000000000,
      usedBytes: 0,
      freeBytes: 0,
      usedPercent: 0
    }
  ]

  var summary = {
    mountpoint: "/",
    homeMountpoint: "/",
    totalBytes: total,
    usedBytes: used,
    freeBytes: free,
    usedPercent: pct,
    trashCount: 3,
    trashBytes: 1860000000,
    removableCount: (v === "normal" || v === "usb") ? 2 : 0,
    removableNames: (v === "normal" || v === "usb") ? ["BACKUP_SSD", "CAMERA_SD"] : [],
    drives: (v === "normal" || v === "usb") ? drives : drives.slice(0, 2)
  }

  var scan = {
    ok: true,
    path: "/home/demo",
    totalBytes: 186400000000,
    fileCount: 94218,
    durationMs: 412,
    cached: false,
    capped: false,
    partial: false,
    volumeTotalBytes: total,
    volumeFreeBytes: free,
    volumeUsedBytes: used,
    items: [
      { id: "/home/demo/Work", name: "Work", path: "/home/demo/Work", bytes: 58200000000, isDir: true, category: "code", childCount: 18 },
      { id: "/home/demo/Videos", name: "Videos", path: "/home/demo/Videos", bytes: 41600000000, isDir: true, category: "video", childCount: 42 },
      { id: "/home/demo/.local", name: ".local", path: "/home/demo/.local", bytes: 27900000000, isDir: true, category: "system", childCount: 9 },
      { id: "/home/demo/Pictures", name: "Pictures", path: "/home/demo/Pictures", bytes: 19400000000, isDir: true, category: "media", childCount: 1240 },
      { id: "/home/demo/Downloads", name: "Downloads", path: "/home/demo/Downloads", bytes: 14800000000, isDir: true, category: "archives", childCount: 64 },
      { id: "/home/demo/.cache", name: ".cache", path: "/home/demo/.cache", bytes: 9600000000, isDir: true, category: "caches", childCount: 83 },
      { id: "/home/demo/Music", name: "Music", path: "/home/demo/Music", bytes: 7200000000, isDir: true, category: "audio", childCount: 312 },
      { id: "/home/demo/Documents", name: "Documents", path: "/home/demo/Documents", bytes: 4300000000, isDir: true, category: "documents", childCount: 198 },
      { id: "/home/demo/.config", name: ".config", path: "/home/demo/.config", bytes: 1900000000, isDir: true, category: "system", childCount: 47 },
      { id: "/home/demo/Notes", name: "Notes", path: "/home/demo/Notes", bytes: 820000000, isDir: true, category: "documents", childCount: 215 },
      { id: "/home/demo/.zshrc", name: "archive-2026.tar.zst", path: "/home/demo/archive-2026.tar.zst", bytes: 680000000, isDir: false, category: "archives", childCount: 0 }
    ]
  }

  var reclaim = {
    ok: true,
    totalReclaimableBytes: 18420000000,
    durationMs: 285,
    minLargeFileMB: 100,
    groups: [
      {
        id: "trash",
        totalBytes: 1860000000,
        itemCount: 3,
        items: [
          { id: "t1", name: "screen-recording-2026.mp4", subtitle: "~/Videos", trashName: "screen-recording-2026.mp4", originalPath: "/home/demo/Videos/screen-recording-2026.mp4", deletedAt: "2026-12-07", bytes: 1120000000, kind: "trash", ageDays: 1, isDir: false },
          { id: "t2", name: "old-export-bundle", subtitle: "~/Downloads", trashName: "old-export-bundle", originalPath: "/home/demo/Downloads/old-export-bundle", deletedAt: "2026-12-04", bytes: 540000000, kind: "trash", ageDays: 4, isDir: true },
          { id: "t3", name: "draft-slides.pdf", subtitle: "~/Documents", trashName: "draft-slides.pdf", originalPath: "/home/demo/Documents/draft-slides.pdf", deletedAt: "2026-11-29", bytes: 200000000, kind: "trash", ageDays: 9, isDir: false }
        ]
      },
      {
        id: "artifacts",
        totalBytes: 8740000000,
        itemCount: 3,
        items: [
          { id: "a1", name: "target", subtitle: "~/Work/rust-indexer", path: "/home/demo/Work/rust-indexer/target", bytes: 4920000000, kind: "artifacts", ageDays: 19, isDir: true },
          { id: "a2", name: "node_modules", subtitle: "~/Work/marketing-site", path: "/home/demo/Work/marketing-site/node_modules", bytes: 2410000000, kind: "artifacts", ageDays: 34, isDir: true },
          { id: "a3", name: ".venv", subtitle: "~/Work/ml-scratch", path: "/home/demo/Work/ml-scratch/.venv", bytes: 1410000000, kind: "artifacts", ageDays: 42, isDir: true }
        ]
      },
      {
        id: "caches",
        totalBytes: 4980000000,
        itemCount: 3,
        items: [
          { id: "c1", name: "uv", subtitle: "~/.cache/uv", path: "/home/demo/.cache/uv", bytes: 2150000000, kind: "caches", ageDays: 6, isDir: true },
          { id: "c2", name: "go-build", subtitle: "~/.cache/go-build", path: "/home/demo/.cache/go-build", bytes: 1640000000, kind: "caches", ageDays: 12, isDir: true },
          { id: "c3", name: "thumbnails", subtitle: "~/.cache/thumbnails", path: "/home/demo/.cache/thumbnails", bytes: 1190000000, kind: "caches", ageDays: 3, isDir: true }
        ]
      },
      {
        id: "large",
        totalBytes: 2840000000,
        itemCount: 2,
        items: [
          { id: "l1", name: "archlinux-2026.12.iso", subtitle: "~/Downloads", path: "/home/demo/Downloads/archlinux-2026.12.iso", bytes: 1620000000, kind: "large", ageDays: 22, isDir: false },
          { id: "l2", name: "demo-capture-4k.mkv", subtitle: "~/Videos", path: "/home/demo/Videos/demo-capture-4k.mkv", bytes: 1220000000, kind: "large", ageDays: 15, isDir: false }
        ]
      }
    ]
  }

  return {
    homeDir: "/home/demo",
    summary: summary,
    scan: scan,
    reclaim: reclaim,
    drives: drives
  }
}
