import assert from "node:assert/strict"
import fs from "node:fs"
import path from "node:path"
import test from "node:test"
import vm from "node:vm"
import { fileURLToPath } from "node:url"

const __dirname = path.dirname(fileURLToPath(import.meta.url))
const repoRoot = path.resolve(__dirname, "..")
const modelSource = fs
  .readFileSync(path.join(repoRoot, "SpaceModel.js"), "utf8")
  .replace(/^\s*\.pragma\s+library\s*/m, "")

function loadModel() {
  const ctx = vm.createContext({ Math, Number, String, Boolean, Array, Object, JSON, RegExp, Date, isFinite, parseInt })
  vm.runInContext(modelSource, ctx, { filename: "SpaceModel.js" })
  return ctx
}

const Model = loadModel()

test("neutralizeMarkup defangs HTML/tracker markup and control characters", () => {
  const tracker = '<img src="https://example.invalid/tracker"> &amp; <b>bold</b>\u0000\u0007\u202Eevil'
  const clean = Model.neutralizeMarkup(tracker)
  assert.ok(!clean.includes("<"), "must not contain literal <")
  assert.ok(!clean.includes(">"), "must not contain literal >")
  assert.ok(!clean.includes("\u0000"), "must strip NUL")
  assert.ok(!clean.includes("\u0007"), "must strip BEL")
  assert.ok(!clean.includes("\u202E"), "must strip bidi override")
  assert.ok(!/&amp;/.test(clean), "must neutralize HTML entities")
})

test("shared tooltip and notification sinks neutralize markup-shaped dynamic names", () => {
  const evilSummary = Model.parseSummaryPayload({
    totalBytes: 100_000_000_000,
    usedBytes: 40_000_000_000,
    freeBytes: 60_000_000_000,
    usedPercent: 40,
    trashCount: 2,
    trashBytes: 5_000_000,
    drives: [
      {
        device: "/dev/sda1",
        parentDisk: "/dev/sda",
        name: '<img src="https://example.invalid/pwn">USB',
        mountpoint: "/run/media/u/usb",
        removable: true,
        mounted: true,
        totalBytes: 64_000_000_000,
        usedBytes: 10_000_000_000,
        freeBytes: 54_000_000_000
      }
    ]
  })
  const tip = Model.buildBarTooltip(evilSummary, {
    title: "Space Lens",
    freeLine: "%1 free of %2 (%3 used)",
    removableLine: "%1 removable drive",
    trashLine: "Trash: %1 (%2 items)",
    hint: "Click to open"
  })
  assert.ok(!tip.includes("<img"), "tooltip must not contain <img tag")
  assert.ok(!tip.includes("<"), "tooltip must not contain raw <")
  assert.ok(!tip.includes(">"), "tooltip must not contain raw >")

  const notifyArgs = Model.buildNotificationArgs(
    "Space Lens",
    'Moved <a href="https://example.invalid">bad.txt</a> to Trash'
  )
  assert.equal(notifyArgs[0], "omarchy-notification-send")
  assert.ok(!notifyArgs[2].includes("<"), "notification body must not contain raw <")
  assert.ok(!notifyArgs[2].includes(">"), "notification body must not contain raw >")
})

test("computeTreemap preserves bounds, area, and zero overlaps", () => {
  const items = [
    { id: "a", name: "Work", path: "/home/u/Work", bytes: 50_000, isDir: true, category: "code" },
    { id: "b", name: "Videos", path: "/home/u/Videos", bytes: 30_000, isDir: true, category: "video" },
    { id: "c", name: "Pictures", path: "/home/u/Pictures", bytes: 15_000, isDir: true, category: "media" },
    { id: "d", name: "Docs", path: "/home/u/Docs", bytes: 4_000, isDir: true, category: "documents" },
    { id: "e", name: "Tiny1", path: "/home/u/t1", bytes: 400, isDir: false, category: "file" },
    { id: "f", name: "Tiny2", path: "/home/u/t2", bytes: 300, isDir: false, category: "file" },
    { id: "g", name: "Tiny3", path: "/home/u/t3", bytes: 200, isDir: false, category: "file" },
    { id: "h", name: "Tiny4", path: "/home/u/t4", bytes: 100, isDir: false, category: "file" }
  ]
  const width = 500
  const height = 220
  const result = Model.computeTreemap(items, width, height, { gap: 2, maxTiles: 10 })
  assert.equal(result.totalBytes, 100_000)
  assert.ok(result.tiles.length >= 5)
  assert.ok(result.otherItems.length === 4, "tiny <0.8% items grouped into Other")
  const otherTile = result.tiles.find((t) => t.isOther)
  assert.ok(otherTile, "Other tile present")
  assert.equal(otherTile.bytes, 1000)

  // Bounds & non-overlap checks
  for (let i = 0; i < result.tiles.length; i++) {
    const a = result.tiles[i]
    assert.ok(a.x >= 0 && a.y >= 0, `tile ${a.id} origin non-negative`)
    assert.ok(a.w > 0 && a.h > 0, `tile ${a.id} positive dimensions`)
    assert.ok(a.x + a.w <= width + 0.2, `tile ${a.id} fits width`)
    assert.ok(a.y + a.h <= height + 0.2, `tile ${a.id} fits height`)
    for (let j = i + 1; j < result.tiles.length; j++) {
      const b = result.tiles[j]
      const overlapX = Math.min(a.x + a.w, b.x + b.w) - Math.max(a.x, b.x)
      const overlapY = Math.min(a.y + a.h, b.y + b.h) - Math.max(a.y, b.y)
      assert.ok(overlapX <= 0.2 || overlapY <= 0.2, `tiles ${a.id} and ${b.id} must not overlap`)
    }
  }
})

test("computeTreemap handles empty, zero-byte, and single-item edge cases", () => {
  assert.equal(Model.computeTreemap([], 400, 200).tiles.length, 0)
  assert.equal(Model.computeTreemap([{ id: "z", name: "empty", path: "/home/u/e", bytes: 0 }], 400, 200).tiles.length, 0)
  const one = Model.computeTreemap([{ id: "only", name: "Only", path: "/home/u/only", bytes: 12345, isDir: true }], 400, 200)
  assert.equal(one.tiles.length, 1)
  assert.equal(one.tiles[0].x, 0)
  assert.equal(one.tiles[0].y, 0)
  assert.equal(one.tiles[0].w, 400)
  assert.equal(one.tiles[0].h, 200)
})

test("buildThemePalette adapts to dark and light Omarchy themes with readable text contrast", () => {
  const darkToml = `
mode = "dark"
background = "#0c0b0c"
foreground = "#FAFCFB"
accent = "#b59790"
red = "#c38b7b"
green = "#87a9b0"
blue = "#b59790"
cyan = "#a5a0b6"
magenta = "#c4d8e2"
yellow = "#6B5E73"
`
  const darkPal = Model.buildThemePalette(darkToml, {})
  assert.equal(darkPal.isLight, false)
  assert.equal(darkPal.slots.length, 8)
  for (const s of darkPal.slots) {
    assert.ok(Model.contrastRatio(s.fill, s.text) >= 3.5, `dark slot contrast ${s.fill} vs ${s.text}`)
  }

  const lightToml = `
mode = "light"
background = "#eff1f5"
foreground = "#4c4f69"
accent = "#1e66f5"
red = "#d20f39"
green = "#40a02b"
blue = "#1e66f5"
cyan = "#179299"
magenta = "#8839ef"
yellow = "#df8e1d"
`
  const lightPal = Model.buildThemePalette(lightToml, {})
  assert.equal(lightPal.isLight, true)
  assert.equal(lightPal.slots.length, 8)
  for (const s of lightPal.slots) {
    assert.ok(Model.contrastRatio(s.fill, s.text) >= 3.5, `light slot contrast ${s.fill} vs ${s.text}`)
  }
})

test("isProtectedPath and sanitizePath enforce strict deletion guardrails", () => {
  const home = "/home/yann"
  assert.equal(Model.isProtectedPath("/", home), true)
  assert.equal(Model.isProtectedPath("/etc", home), true)
  assert.equal(Model.isProtectedPath("/etc/passwd", home), true)
  assert.equal(Model.isProtectedPath("/home/yann", home), true)
  assert.equal(Model.isProtectedPath("/home/yann/.ssh", home), true)
  assert.equal(Model.isProtectedPath("/home/yann/.ssh/id_ed25519", home), true)
  assert.equal(Model.isProtectedPath("/home/yann/.config", home), true)
  assert.equal(Model.isProtectedPath("/home/yann/Downloads", home), true)
  assert.equal(Model.isProtectedPath("/home/yann/Downloads/../.ssh", home), true)
  assert.equal(Model.isProtectedPath("/home/yann/Work/app\u0000evil", home), true)
  assert.equal(Model.isProtectedPath("/home/yann/Downloads/old.iso", home), false)
  assert.equal(Model.isProtectedPath("/home/yann/Work/app/node_modules", home), false)

  assert.equal(Model.sanitizeDevicePath("/dev/sda1"), "/dev/sda1")
  assert.equal(Model.sanitizeDevicePath("/dev/mapper/root"), "/dev/mapper/root")
  assert.equal(Model.sanitizeDevicePath("/dev/sda1; rm -rf /"), "")
  assert.equal(Model.sanitizeDevicePath("/etc/passwd"), "")
  assert.equal(Model.sanitizeDevicePath("/dev/../etc/shadow"), "")
})

test("byte formatting, bar labels, and breadcrumbs behave consistently", () => {
  assert.equal(Model.formatBytes(0), "0 B")
  assert.equal(Model.formatBytes(1_500_000_000), "1.5 GB")
  assert.equal(Model.formatCompactBytes(222_587_125_760), "223G")
  assert.equal(Model.formatCompactBytes(8_420_000_000), "8.4G")

  const demo = Model.buildDemoState("normal")
  assert.equal(Model.formatBarLabel(demo.summary, "free", false), "󰋊 284G")
  assert.equal(Model.formatBarLabel(demo.summary, "usedPct", false), "󰋊 45%")
  assert.equal(Model.formatBarLabel(demo.summary, "icon", false), "󰋊")

  const crumbs = Model.buildBreadcrumbs("/home/yann/Work/a/b/c/d", "/home/yann", "/home/yann")
  assert.equal(crumbs.length, 4)
  assert.equal(crumbs[0].label, "~")
  assert.equal(crumbs[1].label, "\u2026")
  assert.equal(crumbs[3].label, "d")
  assert.equal(crumbs[3].isCurrent, true)
})

test("all QML text elements use PlainText wrapper instead of raw Text", () => {
  const qmlFiles = fs.readdirSync(repoRoot).filter((f) => f.endsWith(".qml") && f !== "PlainText.qml")
  assert.ok(qmlFiles.length >= 3)
  for (const file of qmlFiles) {
    const src = fs.readFileSync(path.join(repoRoot, file), "utf8")
    const rawTextMatch = src.match(/(^|[^\w.])Text\s*\{/m)
    assert.equal(rawTextMatch, null, `${file} must use PlainText instead of raw AutoText Text {}`)
  }
})

test("every i18n catalog parses cleanly and matches en.json keys", () => {
  const i18nDir = path.join(repoRoot, "i18n")
  const en = JSON.parse(fs.readFileSync(path.join(i18nDir, "en.json"), "utf8"))
  const enKeys = Object.keys(en).sort()
  const files = fs.readdirSync(i18nDir).filter((f) => f.endsWith(".json"))
  assert.ok(files.length >= 5)
  for (const file of files) {
    const cat = JSON.parse(fs.readFileSync(path.join(i18nDir, file), "utf8"))
    assert.deepEqual(Object.keys(cat).sort(), enKeys, `${file} keys must match en.json`)
  }
})
