import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "SpaceModel.js" as Model

// Space Lens bar widget:
// Displays free disk space (or used % / used / icon) plus a slim capacity
// underline meter and a compact USB badge whenever removable drives are attached.
// Heavy directory treemap and cleanup scans run strictly on demand when opened.
BarWidget {
  id: root
  moduleName: "io.github.yanntalhouarne.space-lens"

  // Public / previewable properties (`omarchy agent look plugin --set ...`)
  property bool popupOpen: false
  property string activeTab: "lens"
  property bool demoMode: false
  property string demoVariant: "normal" // "normal" | "warning" | "urgent" | "usb"
  property string highlightedItemId: ""

  // Live settings from shell.json / manifest defaults
  readonly property string barDisplay: String(root.setting("barDisplay", "free") || "free")
  readonly property bool showBarMeter: root.setting("showBarMeter", true) !== false
  readonly property bool showRemovableBadge: root.setting("showRemovableBadge", true) !== false
  readonly property int warnPercent: Math.round(Model.clampNumber(root.setting("warnPercent", 80), 50, 95, 80))
  readonly property int urgentPercent: Math.round(Model.clampNumber(root.setting("urgentPercent", 92), Math.max(60, warnPercent + 1), 99, 92))
  readonly property string configuredScanRoot: Model.sanitizePath(String(root.setting("scanRoot", "") || ""))
  readonly property int minLargeFileMB: Math.round(Model.clampNumber(root.setting("minLargeFileMB", 100), 10, 10240, 100))
  readonly property int pollIntervalSec: Math.round(Model.clampNumber(root.setting("pollIntervalSec", 60), 10, 600, 60))
  readonly property bool notifyOnAction: root.setting("notifyOnAction", true) !== false

  readonly property string homeDir: demoMode
    ? "/home/demo"
    : (Model.sanitizePath(String(Quickshell.env("HOME") || "")) || "/")

  readonly property string helperPath: {
    var u = String(Qt.resolvedUrl("helpers/space_helper.py"))
    if (u.indexOf("file://") === 0) u = u.slice(7)
    try { return decodeURIComponent(u) } catch (e) { return u }
  }

  // Runtime state (avoiding standard Item property names like `state`)
  property var summary: null
  property var scanData: null
  property var reclaimData: null
  property var drives: []
  property string scanRoot: ""
  property string currentPath: ""
  property bool scanning: false
  property bool reclaiming: false
  property string busyDevice: ""
  property string scanError: ""
  property string reclaimError: ""
  property int _scanGen: 0
  property int _reclaimGen: 0
  property string _colorsTomlRaw: ""

  property string toastText: ""
  property bool toastIsError: false
  property string undoTrashName: ""
  property string undoItemLabel: ""

  readonly property var _demoBundle: demoMode ? Model.buildDemoState(demoVariant) : null
  readonly property var activeSummary: (demoMode && _demoBundle) ? _demoBundle.summary : summary
  readonly property var activeScan: (demoMode && _demoBundle) ? _demoBundle.scan : scanData
  readonly property var activeReclaim: (demoMode && _demoBundle) ? _demoBundle.reclaim : reclaimData
  readonly property var activeDrives: (demoMode && _demoBundle) ? _demoBundle.drives : drives

  readonly property real usedPercent: activeSummary ? Model.clampNumber(activeSummary.usedPercent, 0, 100, 0) : 0
  readonly property bool isUrgent: activeSummary !== null && usedPercent >= urgentPercent
  readonly property bool isWarning: activeSummary !== null && !isUrgent && usedPercent >= warnPercent
  readonly property int removableCount: activeSummary ? (activeSummary.removableCount || 0) : 0
  readonly property bool usbBadgeVisible: showRemovableBadge && removableCount > 0 && !root.vertical

  // Re-evaluate palette live whenever active Omarchy theme switches
  readonly property var themePalette: Model.buildThemePalette(_colorsTomlRaw, {
    background: String(Commons.Color.popups.background),
    foreground: String(Commons.Color.popups.text),
    accent: String(Commons.Color.accent),
    warning: String(Commons.Color.warning),
    urgent: String(Commons.Color.urgent),
    muted: String(Commons.Color.muted)
  })

  implicitWidth: button.implicitWidth + (usbBadgeVisible ? usbPill.implicitWidth + Style.space(2) : 0)
  implicitHeight: button.implicitHeight

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  function _numFmt(val, dec) {
    return Commons.I18n.formatNumber(val, dec)
  }

  function close() {
    popupOpen = false
  }

  function _showToast(text, isError, trashName, itemLabel) {
    toastText = Model.truncateText(text, 180)
    toastIsError = Boolean(isError)
    undoTrashName = trashName ? String(trashName) : ""
    undoItemLabel = itemLabel ? String(itemLabel) : ""
    toastTimer.restart()
  }

  function _sendNotification(body) {
    if (!notifyOnAction || demoMode) return
    var args = Model.buildNotificationArgs(strings.t("plugin.name"), body)
    Quickshell.execDetached(args)
  }

  function _ensureInitialRoot() {
    if (!scanRoot) scanRoot = configuredScanRoot || homeDir
    if (!currentPath) currentPath = scanRoot
  }

  function refreshSummary() {
    if (demoMode) return
    if (summaryProc.running) return
    summaryProc.command = ["python3", helperPath, "summary"]
    summaryProc.running = true
  }

  function runScan(targetPath, force) {
    if (demoMode) return
    var clean = Model.sanitizePath(targetPath || currentPath || scanRoot || homeDir)
    if (!clean) return
    currentPath = clean
    scanError = ""
    scanning = true
    var argv = ["python3", helperPath, "scan", clean]
    if (force) argv.push("--force")
    if (scanProc.running) {
      scanProc.requestGen = 0
      scanProc.pendingCommand = argv
      scanProc.running = false
      return
    }
    _scanGen++
    scanProc.pendingCommand = []
    scanProc.requestGen = _scanGen
    scanProc.command = argv
    scanProc.running = true
  }

  function runReclaim() {
    if (demoMode) return
    reclaimError = ""
    reclaiming = true
    var argv = ["python3", helperPath, "reclaim", String(minLargeFileMB)]
    if (reclaimProc.running) {
      reclaimProc.requestGen = 0
      reclaimProc.pendingCommand = argv
      reclaimProc.running = false
      return
    }
    _reclaimGen++
    reclaimProc.pendingCommand = []
    reclaimProc.requestGen = _reclaimGen
    reclaimProc.command = argv
    reclaimProc.running = true
  }

  function refreshDrives() {
    if (demoMode) return
    if (drivesProc.running) return
    drivesProc.command = ["python3", helperPath, "drives"]
    drivesProc.running = true
  }

  function openTab(tabName) {
    var wasOpen = popupOpen
    activeTab = tabName
    _ensureInitialRoot()
    if (!wasOpen) {
      popupOpen = true
      return
    }
    if (demoMode) return
    if (tabName === "lens" && (!scanData || scanData.path !== currentPath)) {
      runScan(currentPath, false)
    } else if (tabName === "reclaim" && !reclaimData) {
      runReclaim()
    } else if (tabName === "drives") {
      refreshDrives()
    }
  }

  function refreshActiveTab() {
    if (demoMode) return
    refreshSummary()
    if (activeTab === "lens") runScan(currentPath || scanRoot || homeDir, true)
    else if (activeTab === "reclaim") runReclaim()
    else if (activeTab === "drives") refreshDrives()
  }

  function _runAction(argv, meta) {
    if (demoMode) return
    if (actionProc.running) return
    actionProc.meta = meta || ({})
    actionProc.command = argv
    actionProc.running = true
  }

  onUnderFullscreenChanged: {
    if (underFullscreen && popupOpen) close()
  }

  onPopupOpenChanged: {
    if (popupOpen && !demoMode) {
      _ensureInitialRoot()
      refreshSummary()
      if (activeTab === "lens") runScan(currentPath, false)
      else if (activeTab === "reclaim") runReclaim()
      else if (activeTab === "drives") refreshDrives()
    }
  }

  // Re-read colors.toml when Omarchy pushes a live theme update over shell IPC
  Connections {
    target: Commons.Color
    function onBackgroundChanged() { themeFile.reload() }
    function onAccentChanged() { themeFile.reload() }
    function onForegroundChanged() { themeFile.reload() }
  }

  Component.onCompleted: {
    _ensureInitialRoot()
    if (!demoMode) refreshSummary()
  }

  Component.onDestruction: {
    scanProc.pendingCommand = []
    scanProc.requestGen = 0
    reclaimProc.pendingCommand = []
    reclaimProc.requestGen = 0
    if (summaryProc.running) summaryProc.running = false
    if (scanProc.running) scanProc.running = false
    if (reclaimProc.running) reclaimProc.running = false
    if (drivesProc.running) drivesProc.running = false
    if (actionProc.running) actionProc.running = false
    if (copyPathProc.running) copyPathProc.running = false
    if (udevProc.running) udevProc.running = false
  }

  FileView {
    id: themeFile
    path: Commons.Color.currentThemePath + "/colors.toml"
    watchChanges: false
    printErrors: false
    onLoaded: root._colorsTomlRaw = text()
    onLoadFailed: root._colorsTomlRaw = ""
  }

  // Lightweight periodic free-space polling (no directory walks)
  Timer {
    interval: root.pollIntervalSec * 1000
    running: !root.demoMode
    repeat: true
    onTriggered: root.refreshSummary()
  }

  Timer {
    id: toastTimer
    interval: 6500
    onTriggered: {
      root.toastText = ""
      root.undoTrashName = ""
      root.undoItemLabel = ""
    }
  }

  // Debounce USB/SD hotplug notifications so udiskie automount finishes first
  Timer {
    id: hotplugDebounce
    interval: 450
    onTriggered: {
      root.refreshSummary()
      if (root.popupOpen && root.activeTab === "drives") root.refreshDrives()
    }
  }
  Timer {
    id: hotplugSettle
    interval: 1800
    onTriggered: {
      root.refreshSummary()
      if (root.popupOpen && root.activeTab === "drives") root.refreshDrives()
    }
  }

  // Event-driven kernel block-device monitor (zero CPU while idle)
  Process {
    id: udevProc
    running: !root.demoMode
    command: ["udevadm", "monitor", "--udev", "--subsystem-match=block"]
    stdout: SplitParser {
      onRead: function(line) {
        if (String(line).indexOf("UDEV") === 0) {
          hotplugDebounce.restart()
          hotplugSettle.restart()
        }
      }
    }
  }

  Process {
    id: summaryProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var parsed = Model.parseSummaryPayload(text)
        if (parsed) {
          root.summary = parsed
          root.drives = parsed.drives
        }
      }
    }
  }

  Process {
    id: scanProc
    property int requestGen: 0
    property var pendingCommand: []
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        if (scanProc.requestGen === 0 || scanProc.requestGen !== root._scanGen) return
        root.scanning = false
        var parsed = Model.parseScanPayload(text)
        if (parsed.ok) {
          root.scanData = parsed
          root.scanError = ""
          if (parsed.path) root.currentPath = parsed.path
        } else {
          root.scanError = parsed.error
        }
      }
    }
    onExited: function(code) {
      if (pendingCommand.length > 0) {
        var nextCmd = pendingCommand
        pendingCommand = []
        root._scanGen++
        requestGen = root._scanGen
        command = nextCmd
        running = true
        return
      }
      if (scanProc.requestGen !== 0 && scanProc.requestGen === root._scanGen && code !== 0 && root.scanning) {
        root.scanning = false
        root.scanError = "Helper exited with code " + code
      }
    }
  }

  Process {
    id: reclaimProc
    property int requestGen: 0
    property var pendingCommand: []
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        if (reclaimProc.requestGen === 0 || reclaimProc.requestGen !== root._reclaimGen) return
        root.reclaiming = false
        var parsed = Model.parseReclaimPayload(text)
        if (parsed.ok) {
          root.reclaimData = parsed
          root.reclaimError = ""
        } else {
          root.reclaimError = parsed.error
        }
      }
    }
    onExited: function(code) {
      if (pendingCommand.length > 0) {
        var nextCmd = pendingCommand
        pendingCommand = []
        root._reclaimGen++
        requestGen = root._reclaimGen
        command = nextCmd
        running = true
        return
      }
      if (reclaimProc.requestGen !== 0 && reclaimProc.requestGen === root._reclaimGen && code !== 0 && root.reclaiming) {
        root.reclaiming = false
        root.reclaimError = "Helper exited with code " + code
      }
    }
  }

  Process {
    id: drivesProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var parsed = Model.parseDrivesPayload(text)
        if (parsed.ok) root.drives = parsed.drives
      }
    }
  }

  Process {
    id: actionProc
    property var meta: ({})
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.busyDevice = ""
        var res = Model.parseActionPayload(text)
        var m = actionProc.meta || ({})
        if (!res.ok) {
          var errMsg = strings.t("toast.error").arg(res.error || "error")
          root._showToast(errMsg, true, "", "")
          root._sendNotification(errMsg)
          if (res.action === "trash-empty" || res.action === "trash-move" || res.action === "trash-restore") {
            root.reclaimData = null
            root.refreshSummary()
            if (root.activeTab === "reclaim") root.runReclaim()
            else if (root.activeTab === "lens") root.runScan(root.currentPath, true)
          }
          return
        }
        var msg = res.message
        if (res.action === "trash-move") {
          var freed = res.freedBytes > 0 ? res.freedBytes : (m.bytes || 0)
          msg = strings.t("toast.trashed").arg(m.label || "").arg(Model.formatBytes(freed, root._numFmt))
          root._showToast(msg, false, res.trashName || "", m.label || "")
          root._sendNotification(msg)
          root.reclaimData = null
          root.refreshSummary()
          if (root.activeTab === "lens") root.runScan(root.currentPath, true)
          else if (root.activeTab === "reclaim") root.runReclaim()
        } else if (res.action === "trash-restore") {
          msg = strings.t("toast.restored").arg(m.label || "")
          root._showToast(msg, false, "", "")
          root._sendNotification(msg)
          root.reclaimData = null
          root.refreshSummary()
          if (root.activeTab === "lens") root.runScan(root.currentPath, true)
          else if (root.activeTab === "reclaim") root.runReclaim()
        } else if (res.action === "trash-empty") {
          msg = strings.t("toast.emptied").arg(Model.formatBytes(res.freedBytes, root._numFmt))
          root._showToast(msg, false, "", "")
          root._sendNotification(msg)
          root.reclaimData = null
          root.refreshSummary()
          if (root.activeTab === "reclaim") root.runReclaim()
          else if (root.activeTab === "lens") root.runScan(root.currentPath, true)
        } else if (res.action === "drive-eject") {
          msg = strings.t("toast.ejected").arg(m.label || "")
          root._showToast(msg, false, "", "")
          root._sendNotification(msg)
          root.refreshSummary()
          root.refreshDrives()
        } else if (res.action === "drive-mount") {
          msg = strings.t("toast.mounted").arg(m.label || "")
          root._showToast(msg, false, "", "")
          root._sendNotification(msg)
          root.refreshSummary()
          root.refreshDrives()
        }
      }
    }
    onExited: function(code) {
      if (code !== 0 && root.busyDevice !== "") root.busyDevice = ""
    }
  }

  Process {
    id: copyPathProc
    property string payload: ""
    onStarted: {
      if (stdinEnabled) {
        write(payload)
        payload = ""
        stdinEnabled = false
      }
    }
    onExited: function(code) {
      payload = ""
      stdinEnabled = false
      if (code === 0) {
        root._showToast(strings.t("toast.copied"), false, "", "")
      } else {
        root._showToast(strings.t("toast.error").arg("wl-copy"), true, "", "")
      }
    }
  }

  // ===================== BAR APPEARANCE =====================
  WidgetButton {
    id: button
    anchors.left: parent.left
    anchors.top: parent.top
    anchors.bottom: parent.bottom
    bar: root.bar
    active: root.isUrgent
    foreground: root.bar ? root.bar.barForeground : Commons.Color.foreground
    text: Model.formatBarLabel(root.activeSummary, root.barDisplay, root.vertical, root._numFmt)
    tooltipText: Model.buildBarTooltip(root.activeSummary, {
      title: strings.t("plugin.name"),
      loading: strings.t("tooltip.loading"),
      freeLine: strings.t("tooltip.freeLine"),
      removableLine: strings.tn("tooltip.removable", root.removableCount),
      trashLine: strings.tn("tooltip.trash", root.activeSummary ? root.activeSummary.trashCount : 0),
      hint: strings.t("tooltip.hint")
    }, root._numFmt)

    onPressed: function(mouseButton) {
      if (mouseButton === Qt.MiddleButton) {
        root.refreshSummary()
        if (root.popupOpen) root.refreshActiveTab()
      } else if (mouseButton === Qt.RightButton) {
        var target = root.removableCount > 0 ? "drives" : "reclaim"
        if (root.popupOpen && root.activeTab === target) root.close()
        else root.openTab(target)
      } else {
        if (root.popupOpen) root.close()
        else root.openTab(root.activeTab || "lens")
      }
    }

    // Slim, razor-sharp capacity underline inside the bar button
    Rectangle {
      visible: root.showBarMeter && !root.vertical && root.activeSummary !== null && root.activeSummary.totalBytes > 0
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.bottom: parent.bottom
      anchors.leftMargin: Style.space(6)
      anchors.rightMargin: Style.space(6)
      anchors.bottomMargin: Style.space(2)
      height: Math.max(1.5, Style.spaceReal(2))
      radius: height / 2
      color: Qt.rgba(button.foreground.r, button.foreground.g, button.foreground.b, 0.22)

      Rectangle {
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        width: Math.max(2, parent.width * Math.min(1, root.usedPercent / 100))
        radius: height / 2
        color: root.isUrgent
          ? Commons.Color.urgent
          : (root.isWarning ? Commons.Color.warning : Commons.Color.accent)

        Behavior on width {
          NumberAnimation { duration: Style.duration(220); easing.type: Easing.OutCubic }
        }
      }
    }
  }

  // Compact removable-drive chip beside the disk readout when a USB/SD is attached
  Rectangle {
    id: usbPill
    visible: root.usbBadgeVisible
    anchors.left: button.right
    anchors.leftMargin: Style.space(2)
    anchors.verticalCenter: parent.verticalCenter
    radius: Math.min(Style.cornerRadius > 0 ? Style.cornerRadius : Style.space(4), Style.space(6))
    color: usbMouse.containsMouse
      ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.30)
      : Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.18)
    border.width: Style.spacing.hairline
    border.color: Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.45)
    implicitWidth: usbRow.implicitWidth + Style.space(8)
    implicitHeight: Math.min(parent.height - Style.space(6), Style.space(18))

    Behavior on color { ColorAnimation { duration: Style.duration(120) } }

    Row {
      id: usbRow
      anchors.centerIn: parent
      spacing: Style.space(2)
      PlainText {
        text: "󰕓"
        color: Commons.Color.accent
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
        anchors.verticalCenter: parent.verticalCenter
      }
      PlainText {
        visible: root.removableCount > 1
        text: Commons.I18n.formatNumber(root.removableCount)
        color: Commons.Color.accent
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
        font.bold: true
        anchors.verticalCenter: parent.verticalCenter
      }
    }

    MouseArea {
      id: usbMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: {
        if (root.popupOpen && root.activeTab === "drives") root.close()
        else root.openTab("drives")
      }
    }
  }

  // ===================== POPUP PANEL =====================
  SpacePopup {
    id: popup
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen
    strings: strings
    homeDir: root.homeDir
    summary: root.activeSummary
    scanData: root.activeScan
    reclaimData: root.activeReclaim
    drives: root.activeDrives
    palette: root.themePalette
    activeTab: root.activeTab
    scanRoot: root.demoMode ? "/home/demo" : (root.scanRoot || root.homeDir)
    currentPath: root.demoMode ? "/home/demo" : (root.currentPath || root.scanRoot || root.homeDir)
    scanning: root.demoMode ? false : root.scanning
    reclaiming: root.demoMode ? false : root.reclaiming
    busyDevice: root.busyDevice
    scanError: root.demoMode ? "" : root.scanError
    reclaimError: root.demoMode ? "" : root.reclaimError
    warnPercent: root.warnPercent
    urgentPercent: root.urgentPercent
    minLargeFileMB: root.minLargeFileMB
    toastText: root.toastText
    toastIsError: root.toastIsError
    undoTrashName: root.undoTrashName
    undoItemLabel: root.undoItemLabel
    highlightedItemId: root.highlightedItemId

    onTabSelected: function(tab) { root.openTab(tab) }
    onNavigateRequested: function(path) { root.runScan(path, false) }
    onRootSwitched: function(rootPath) {
      var clean = Model.sanitizePath(rootPath)
      if (!clean) return
      root.scanRoot = clean
      root.currentPath = clean
      root.runScan(clean, false)
    }
    onRefreshRequested: root.refreshActiveTab()
    onOpenPathRequested: function(path) {
      var clean = Model.sanitizePath(path)
      if (!clean || root.demoMode) return
      Quickshell.execDetached(["xdg-open", clean])
    }
    onTerminalPathRequested: function(path) {
      var clean = Model.sanitizePath(path)
      if (!clean || root.demoMode) return
      Quickshell.execDetached({ command: ["omarchy-launch-terminal"], workingDirectory: clean })
    }
    onCopyPathRequested: function(path) {
      var clean = Model.sanitizePath(path)
      if (!clean || root.demoMode) return
      if (copyPathProc.running) copyPathProc.running = false
      copyPathProc.payload = clean
      copyPathProc.stdinEnabled = true
      copyPathProc.command = ["wl-copy", "--type", "text/plain;charset=utf-8"]
      copyPathProc.running = true
    }
    onTrashMoveRequested: function(path, label, bytes) {
      var clean = Model.sanitizePath(path)
      if (!clean || Model.isProtectedPath(clean, root.homeDir)) return
      root._runAction(["python3", root.helperPath, "trash-move", clean], { label: label, bytes: bytes })
    }
    onTrashRestoreRequested: function(trashName, label) {
      if (!trashName || trashName.indexOf("/") !== -1) return
      root._runAction(["python3", root.helperPath, "trash-restore", trashName], { label: label || trashName })
    }
    onTrashEmptyRequested: {
      root._runAction(["python3", root.helperPath, "trash-empty"], {})
    }
    onDriveMountRequested: function(device, label) {
      var clean = Model.sanitizeDevicePath(device)
      if (!clean) return
      root.busyDevice = clean
      root._runAction(["python3", root.helperPath, "drive-mount", clean], { label: label })
    }
    onDriveEjectRequested: function(device, label) {
      var clean = Model.sanitizeDevicePath(device)
      if (!clean) return
      root.busyDevice = clean
      root._runAction(["python3", root.helperPath, "drive-eject", clean], { label: label })
    }
    onDismissToastRequested: {
      root.toastText = ""
      root.undoTrashName = ""
      root.undoItemLabel = ""
      toastTimer.stop()
    }
  }
}
