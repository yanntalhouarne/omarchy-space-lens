import QtQuick
import QtQuick.Layouts
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "SpaceModel.js" as Model

// Main Space Lens popup panel anchored to BarWidget via Omarchy's PopupCard.
// Three native tabs:
//   1. Lens    — storage hero bar, breadcrumbs, interactive squarified treemap, ranked breakdown
//   2. Reclaim — safe user-space Trash (with Restore/Empty), build artifacts, caches, large files
//   3. Drives  — removable USB/SD drives (Mount / Safe Eject / Inspect) and internal volumes
Item {
  id: popup

  property bool open: true
  signal closeRequested()
  function close() { closeRequested() }

  required property var strings
  required property string homeDir
  property var summary: null
  property var scanData: null
  property var reclaimData: null
  property var drives: []
  property var palette: ({ isLight: false, slots: [] })

  property string activeTab: "lens" // "lens" | "reclaim" | "drives"
  property string scanRoot: ""
  property string currentPath: ""
  property bool scanning: false
  property bool reclaiming: false
  property string busyDevice: ""
  property string scanError: ""
  property string reclaimError: ""
  property int warnPercent: 80
  property int urgentPercent: 92
  property int minLargeFileMB: 100

  property string toastText: ""
  property bool toastIsError: false
  property string undoTrashName: ""
  property string undoItemLabel: ""

  property string highlightedItemId: ""
  property var actionItem: null
  property var pendingTrashItem: null
  property bool showAllItems: false
  property bool confirmEmptyTrash: false
  property var expandedGroups: ({ trash: true, artifacts: true, caches: false, large: false })

  signal tabSelected(string tab)
  signal navigateRequested(string path)
  signal rootSwitched(string rootPath)
  signal refreshRequested()
  signal openPathRequested(string path)
  signal terminalPathRequested(string path)
  signal copyPathRequested(string path)
  signal trashMoveRequested(string path, string label, real bytes)
  signal trashRestoreRequested(string trashName, string label)
  signal trashEmptyRequested()
  signal driveMountRequested(string device, string label)
  signal driveEjectRequested(string device, string label)
  signal dismissToastRequested()

  implicitWidth: Style.space(516)
  implicitHeight: mainColumn.implicitHeight

  onOpenChanged: {
    if (open) {
      keySink.forceActiveFocus()
    } else {
      actionItem = null
      pendingTrashItem = null
      confirmEmptyTrash = false
      highlightedItemId = ""
    }
  }

  onCurrentPathChanged: {
    actionItem = null
    pendingTrashItem = null
    showAllItems = false
    highlightedItemId = ""
  }

  onActiveTabChanged: {
    actionItem = null
    pendingTrashItem = null
    confirmEmptyTrash = false
    highlightedItemId = ""
  }

  function _requestTrashConfirm(item) {
    if (!item || !item.path) return
    confirmEmptyTrash = false
    actionItem = null
    pendingTrashItem = { path: item.path, name: item.name || "", bytes: item.bytes || 0, id: item.id || item.path }
  }

  function _confirmPendingTrash() {
    if (!pendingTrashItem) return
    var t = pendingTrashItem
    pendingTrashItem = null
    trashMoveRequested(t.path, t.name, t.bytes)
  }

  function _numFmt(val, dec) {
    return Commons.I18n.formatNumber(val, dec)
  }

  function _cardRadius() {
    var cr = Style.cornerRadius
    if (cr <= 0) return Style.space(3)
    return Math.min(cr, Style.space(6))
  }

  function _severityColor(usedPct) {
    if (usedPct >= popup.urgentPercent) return Commons.Color.urgent
    if (usedPct >= popup.warnPercent) return Commons.Color.warning
    return Commons.Color.accent
  }

  function _slotSwatch(slotIndex) {
    var slots = (popup.palette && popup.palette.slots) ? popup.palette.slots : []
    if (!slots.length) return Commons.Color.accent
    return slots[Math.max(0, Math.floor(slotIndex || 0)) % slots.length].swatch
  }

  function _isGroupExpanded(gid) {
    return Boolean(popup.expandedGroups && popup.expandedGroups[gid])
  }

  function _toggleGroup(gid) {
    var next = {}
    for (var k in popup.expandedGroups) next[k] = popup.expandedGroups[k]
    next[gid] = !next[gid]
    popup.expandedGroups = next
  }

  function _groupTitle(gid) {
    if (gid === "trash") return strings.t("reclaim.group.trash")
    if (gid === "artifacts") return strings.t("reclaim.group.artifacts")
    if (gid === "caches") return strings.t("reclaim.group.caches")
    return strings.t("reclaim.group.large").arg(Commons.I18n.formatNumber(popup.minLargeFileMB))
  }

  function _groupDesc(gid) {
    if (gid === "trash") return strings.t("reclaim.group.trashDesc")
    if (gid === "artifacts") return strings.t("reclaim.group.artifactsDesc")
    if (gid === "caches") return strings.t("reclaim.group.cachesDesc")
    return strings.t("reclaim.group.largeDesc")
  }

  function _groupGlyph(gid) {
    if (gid === "trash") return "󰩹"
    if (gid === "artifacts") return "󰅴"
    if (gid === "caches") return "󰃢"
    return "󰈔"
  }

  function _ageText(item) {
    if (item.kind === "trash" && item.deletedAt) {
      return strings.t("reclaim.deletedOn").arg(item.deletedAt)
    }
    if (!item.ageDays || item.ageDays <= 0) return strings.t("reclaim.ageToday")
    return strings.tn("reclaim.ageDays", item.ageDays).arg(Commons.I18n.formatNumber(item.ageDays))
  }

  function _driveMeta(d) {
    var parts = []
    if (d.fstype) parts.push(d.fstype)
    if (d.transport) parts.push(d.transport)
    if (d.encrypted) parts.push(strings.t("drives.encrypted"))
    return parts.join(" · ")
  }

  readonly property var removableDrives: {
    var out = []
    var list = popup.drives || []
    for (var i = 0; i < list.length; i++) if (list[i].removable) out.push(list[i])
    return out
  }

  readonly property var internalDrives: {
    var out = []
    var list = popup.drives || []
    for (var i = 0; i < list.length; i++) if (!list[i].removable) out.push(list[i])
    return out
  }

  readonly property var rootChoices: {
    var choices = []
    var h = Model.sanitizePath(popup.homeDir)
    if (h) choices.push({ label: strings.t("root.home"), path: h, glyph: "󰉋" })
    choices.push({ label: strings.t("root.system"), path: "/", glyph: "󰋊" })
    var rem = popup.removableDrives
    for (var i = 0; i < rem.length; i++) {
      if (rem[i].mounted && rem[i].mountpoint) {
        choices.push({ label: Model.truncateText(rem[i].name, 14), path: rem[i].mountpoint, glyph: "󰕓" })
      }
    }
    return choices
  }

  readonly property var breadcrumbs: Model.buildBreadcrumbs(
    popup.currentPath || popup.scanRoot || popup.homeDir || "/",
    popup.scanRoot || popup.homeDir || "/",
    popup.homeDir
  )

  readonly property var scanItems: (popup.scanData && popup.scanData.items) ? popup.scanData.items : []
  readonly property var visibleBreakdownItems: {
    var all = popup.scanItems
    if (popup.showAllItems) return all
    return all.slice(0, 6)
  }

  readonly property real heroTotal: (popup.scanData && popup.scanData.volumeTotalBytes > 0)
    ? popup.scanData.volumeTotalBytes
    : (popup.summary ? popup.summary.totalBytes : 0)
  readonly property real heroFree: (popup.scanData && popup.scanData.volumeTotalBytes > 0)
    ? popup.scanData.volumeFreeBytes
    : (popup.summary ? popup.summary.freeBytes : 0)
  readonly property real heroUsed: (popup.scanData && popup.scanData.volumeTotalBytes > 0)
    ? popup.scanData.volumeUsedBytes
    : (popup.summary ? popup.summary.usedBytes : 0)
  readonly property real heroUsedPct: heroTotal > 0 ? Math.min(100, Math.max(0, (heroUsed / heroTotal) * 100)) : 0

  readonly property bool isBusy: (popup.activeTab === "lens" && popup.scanning)
    || (popup.activeTab === "reclaim" && popup.reclaiming)
    || popup.busyDevice !== ""

  // Subtle focus scope for Esc / 1-2-3 / Backspace / R keyboard shortcuts
  FocusScope {
    id: keySink
    width: parent.width
    height: mainColumn.implicitHeight
    focus: popup.open

    Keys.onPressed: function(event) {
      if (event.key === Qt.Key_Escape) {
        if (popup.pendingTrashItem) {
          popup.pendingTrashItem = null
        } else if (popup.confirmEmptyTrash) {
          popup.confirmEmptyTrash = false
        } else if (popup.actionItem) {
          popup.actionItem = null
        } else {
          popup.close()
        }
        event.accepted = true
      } else if (event.key === Qt.Key_1) {
        popup.tabSelected("lens")
        event.accepted = true
      } else if (event.key === Qt.Key_2) {
        popup.tabSelected("reclaim")
        event.accepted = true
      } else if (event.key === Qt.Key_3) {
        popup.tabSelected("drives")
        event.accepted = true
      } else if (event.key === Qt.Key_Backspace && popup.activeTab === "lens") {
        var up = Model.parentPath(popup.currentPath, popup.scanRoot)
        if (up && up !== popup.currentPath) popup.navigateRequested(up)
        event.accepted = true
      } else if (event.key === Qt.Key_R && !(event.modifiers & Qt.ControlModifier)) {
        popup.refreshRequested()
        event.accepted = true
      }
    }

    Column {
      id: mainColumn
      width: parent.width
      spacing: Style.space(10)

      // ===================== HEADER BAR =====================
      RowLayout {
        width: parent.width
        spacing: Style.space(8)

        Row {
          spacing: Style.space(6)
          Layout.alignment: Qt.AlignVCenter

          PlainText {
            text: "󰺔"
            color: Commons.Color.accent
            font.family: Style.font.family
            font.pixelSize: Style.font.iconLarge
            anchors.verticalCenter: parent.verticalCenter
          }
          PlainText {
            text: strings.t("plugin.name")
            color: Commons.Color.popups.text
            font.family: Style.font.family
            font.pixelSize: Style.font.title
            font.bold: true
            anchors.verticalCenter: parent.verticalCenter
          }
        }

        Item { Layout.fillWidth: true }

        // Segmented 3-tab bar
        Rectangle {
          radius: popup._cardRadius()
          color: Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g, Commons.Color.popups.text.b, 0.06)
          border.width: Style.spacing.hairline
          border.color: Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g, Commons.Color.popups.text.b, 0.10)
          implicitWidth: tabRow.implicitWidth + Style.space(4)
          implicitHeight: tabRow.implicitHeight + Style.space(4)
          Layout.alignment: Qt.AlignVCenter

          Row {
            id: tabRow
            anchors.centerIn: parent
            spacing: Style.space(2)

            Repeater {
              model: [
                { id: "lens",    glyph: "󰺔", label: strings.t("tab.lens"),    badge: 0 },
                { id: "reclaim", glyph: "󰃢", label: strings.t("tab.reclaim"), badge: (popup.summary && popup.summary.trashCount > 0) ? popup.summary.trashCount : 0 },
                { id: "drives",  glyph: "󰕓", label: strings.t("tab.drives"),  badge: popup.removableDrives.length }
              ]

              delegate: Rectangle {
                required property var modelData
                readonly property bool isCurrent: popup.activeTab === modelData.id
                radius: Math.max(1, popup._cardRadius() - 1)
                color: isCurrent
                  ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.22)
                  : (tabHover.containsMouse ? Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g, Commons.Color.popups.text.b, 0.07) : "transparent")
                border.width: isCurrent ? Style.spacing.hairline : 0
                border.color: Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.55)
                implicitWidth: tabInner.implicitWidth + Style.space(14)
                implicitHeight: Style.space(24)

                Behavior on color { ColorAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic } }

                Row {
                  id: tabInner
                  anchors.centerIn: parent
                  spacing: Style.space(4)

                  PlainText {
                    text: modelData.glyph
                    color: isCurrent ? Commons.Color.accent : Commons.Color.popups.text
                    opacity: isCurrent ? 1.0 : 0.72
                    font.family: Style.font.family
                    font.pixelSize: Style.font.bodySmall
                    anchors.verticalCenter: parent.verticalCenter
                  }
                  PlainText {
                    text: modelData.label
                    color: Commons.Color.popups.text
                    font.family: Style.font.family
                    font.pixelSize: Style.font.bodySmall
                    font.bold: isCurrent
                    anchors.verticalCenter: parent.verticalCenter
                  }
                  Rectangle {
                    visible: modelData.badge > 0
                    anchors.verticalCenter: parent.verticalCenter
                    radius: Style.space(6)
                    color: modelData.id === "drives"
                      ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.30)
                      : Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g, Commons.Color.popups.text.b, 0.14)
                    implicitWidth: Math.max(Style.space(14), badgeTxt.implicitWidth + Style.space(6))
                    implicitHeight: Style.space(13)

                    PlainText {
                      id: badgeTxt
                      anchors.centerIn: parent
                      text: modelData.badge > 99 ? "99+" : Commons.I18n.formatNumber(modelData.badge)
                      color: Commons.Color.popups.text
                      font.family: Style.font.family
                      font.pixelSize: Math.max(8, Style.font.caption - 1)
                      font.bold: true
                    }
                  }
                }

                MouseArea {
                  id: tabHover
                  anchors.fill: parent
                  hoverEnabled: true
                  cursorShape: Qt.PointingHandCursor
                  onClicked: popup.tabSelected(modelData.id)
                }
              }
            }
          }
        }

        // Refresh button
        Button {
          id: refreshBtn
          iconText: "󰑐"
          iconSize: Style.font.body
          iconSpinning: popup.isBusy
          tooltipText: Model.neutralizeInline(strings.t("action.refresh"), 60)
          horizontalPadding: Style.space(6)
          verticalPadding: Style.space(4)
          foreground: Commons.Color.popups.text
          accent: Commons.Color.accent
          Layout.alignment: Qt.AlignVCenter
          onClicked: popup.refreshRequested()
        }
      }

      // ===================== TAB 1: LENS =====================
      Column {
        width: parent.width
        spacing: Style.space(8)
        visible: popup.activeTab === "lens"

        // Storage hero card with multi-segment category usage bar
        Rectangle {
          width: parent.width
          radius: popup._cardRadius()
          color: Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g, Commons.Color.popups.text.b, 0.04)
          border.width: Style.spacing.hairline
          border.color: Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g, Commons.Color.popups.text.b, 0.09)
          implicitHeight: heroCol.implicitHeight + Style.space(14)

          Column {
            id: heroCol
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            anchors.leftMargin: Style.space(10)
            anchors.rightMargin: Style.space(10)
            spacing: Style.space(6)

            RowLayout {
              width: parent.width
              spacing: Style.space(8)

              PlainText {
                text: popup.heroTotal > 0
                  ? strings.t("lens.freeOf")
                      .arg(Model.formatBytes(popup.heroFree, popup._numFmt))
                      .arg(Model.formatBytes(popup.heroTotal, popup._numFmt))
                  : strings.t("tooltip.loading")
                color: Commons.Color.popups.text
                font.family: Style.font.family
                font.pixelSize: Style.font.subtitle
                font.bold: true
                Layout.fillWidth: true
                elide: Text.ElideRight
              }

              // Quick scan-root switcher chips
              Row {
                spacing: Style.space(3)
                Repeater {
                  model: popup.rootChoices
                  delegate: Rectangle {
                    required property var modelData
                    readonly property bool isRoot: (popup.scanRoot || popup.homeDir || "/") === modelData.path
                    radius: Math.max(1, popup._cardRadius() - 2)
                    color: isRoot
                      ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.22)
                      : (rcMouse.containsMouse ? Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g, Commons.Color.popups.text.b, 0.08) : "transparent")
                    border.width: Style.spacing.hairline
                    border.color: isRoot
                      ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.5)
                      : Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g, Commons.Color.popups.text.b, 0.12)
                    implicitWidth: rcRow.implicitWidth + Style.space(10)
                    implicitHeight: Style.space(19)

                    Row {
                      id: rcRow
                      anchors.centerIn: parent
                      spacing: Style.space(3)
                      PlainText {
                        text: modelData.glyph
                        color: isRoot ? Commons.Color.accent : Commons.Color.muted
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                      }
                      PlainText {
                        text: modelData.label
                        color: Commons.Color.popups.text
                        opacity: isRoot ? 1.0 : 0.78
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                        font.bold: isRoot
                      }
                    }

                    MouseArea {
                      id: rcMouse
                      anchors.fill: parent
                      hoverEnabled: true
                      cursorShape: Qt.PointingHandCursor
                      onClicked: popup.rootSwitched(modelData.path)
                    }
                  }
                }
              }

              Rectangle {
                visible: popup.heroTotal > 0
                radius: Math.max(1, popup._cardRadius() - 2)
                color: Qt.rgba(
                  popup._severityColor(popup.heroUsedPct).r,
                  popup._severityColor(popup.heroUsedPct).g,
                  popup._severityColor(popup.heroUsedPct).b,
                  0.18
                )
                implicitWidth: usedPctTxt.implicitWidth + Style.space(8)
                implicitHeight: Style.space(19)

                PlainText {
                  id: usedPctTxt
                  anchors.centerIn: parent
                  text: strings.t("lens.usedPct").arg(Model.formatPercent(popup.heroUsedPct / 100, popup._numFmt))
                  color: popup._severityColor(popup.heroUsedPct)
                  font.family: Style.font.family
                  font.pixelSize: Style.font.caption
                  font.bold: true
                }
              }
            }

            // Segmented macOS-style storage bar mirroring the active treemap palette
            Rectangle {
              id: segTrack
              width: parent.width
              height: Style.space(7)
              radius: height / 2
              color: Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g, Commons.Color.popups.text.b, 0.10)
              clip: true

              Row {
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                anchors.left: parent.left
                width: popup.heroTotal > 0 ? Math.max(0, Math.min(segTrack.width, segTrack.width * (popup.heroUsedPct / 100))) : 0
                spacing: 1
                clip: true

                Behavior on width {
                  NumberAnimation { duration: Style.duration(220); easing.type: Easing.OutCubic }
                }

                Repeater {
                  model: treemap.tiles.slice(0, 7)
                  delegate: Rectangle {
                    required property var modelData
                    height: segTrack.height
                    width: {
                      var folderBytes = (popup.scanData && popup.scanData.totalBytes > 0) ? popup.scanData.totalBytes : 0
                      var usedBytes = popup.heroUsed > 0 ? popup.heroUsed : folderBytes
                      if (usedBytes <= 0 || folderBytes <= 0) return 0
                      var share = Math.min(1, modelData.bytes / Math.max(usedBytes, folderBytes))
                      return Math.max(2, segTrack.width * (popup.heroUsedPct / 100) * share)
                    }
                    color: popup._slotSwatch(modelData.colorSlot)
                    opacity: (popup.highlightedItemId === "" || popup.highlightedItemId === modelData.id) ? 0.95 : 0.45
                  }
                }

                // Remainder of volume used outside current scanned folder
                Rectangle {
                  height: segTrack.height
                  width: Math.max(0, parent.width)
                  color: popup._severityColor(popup.heroUsedPct)
                  opacity: 0.35
                }
              }
            }
          }
        }

        // Breadcrumb navigation bar
        RowLayout {
          width: parent.width
          spacing: Style.space(4)

          readonly property bool canGoUp: popup.currentPath !== "" && popup.currentPath !== (popup.scanRoot || popup.homeDir || "/")

          Rectangle {
            implicitWidth: Style.space(22)
            implicitHeight: Style.space(22)
            radius: Math.max(1, popup._cardRadius() - 1)
            opacity: parent.canGoUp ? 1.0 : 0.35
            color: (parent.canGoUp && upMouse.containsMouse)
              ? Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g, Commons.Color.popups.text.b, 0.12)
              : Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g, Commons.Color.popups.text.b, 0.05)

            PlainText {
              anchors.centerIn: parent
              text: Commons.I18n.rightToLeft ? "󰅂" : "󰁍"
              color: Commons.Color.popups.text
              font.family: Style.font.family
              font.pixelSize: Style.font.bodySmall
            }

            MouseArea {
              id: upMouse
              anchors.fill: parent
              enabled: parent.parent.canGoUp
              hoverEnabled: true
              cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
              onClicked: {
                var up = Model.parentPath(popup.currentPath, popup.scanRoot)
                if (up && up !== popup.currentPath) popup.navigateRequested(up)
              }
            }
          }

          Row {
            Layout.fillWidth: true
            spacing: Style.space(2)
            clip: true

            Repeater {
              model: popup.breadcrumbs
              delegate: Row {
                required property var modelData
                required property int index
                spacing: Style.space(2)

                PlainText {
                  visible: index > 0
                  text: Commons.I18n.rightToLeft ? "󰅁" : "󰅂"
                  color: Commons.Color.muted
                  font.family: Style.font.family
                  font.pixelSize: Style.font.caption
                  anchors.verticalCenter: parent.verticalCenter
                }

                Rectangle {
                  radius: Style.space(3)
                  color: (!modelData.isCurrent && crumbMouse.containsMouse)
                    ? Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g, Commons.Color.popups.text.b, 0.10)
                    : "transparent"
                  implicitWidth: crumbTxt.implicitWidth + Style.space(8)
                  implicitHeight: Style.space(20)
                  anchors.verticalCenter: parent.verticalCenter

                  PlainText {
                    id: crumbTxt
                    anchors.centerIn: parent
                    text: modelData.label
                    color: modelData.isCurrent ? Commons.Color.popups.text : Commons.Color.muted
                    font.family: Style.font.family
                    font.pixelSize: Style.font.bodySmall
                    font.bold: modelData.isCurrent
                  }

                  MouseArea {
                    id: crumbMouse
                    anchors.fill: parent
                    enabled: !modelData.isCurrent
                    hoverEnabled: true
                    cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                    onClicked: popup.navigateRequested(modelData.path)
                  }
                }
              }
            }
          }

          PlainText {
            visible: popup.scanData && popup.scanData.ok && !popup.scanning
            text: popup.scanData
              ? Model.formatBytes(popup.scanData.totalBytes, popup._numFmt)
              : ""
            color: Commons.Color.muted
            font.family: Style.font.family
            font.pixelSize: Style.font.bodySmall
            font.bold: true
          }
        }

        // Interactive Squarified Treemap
        TreemapView {
          id: treemap
          width: parent.width
          mapHeight: Style.space(212)
          items: popup.scanItems
          totalBytes: popup.scanData ? popup.scanData.totalBytes : 0
          volumeTotalBytes: popup.heroTotal
          palette: popup.palette
          strings: popup.strings
          homeDir: popup.homeDir
          scanning: popup.scanning
          errorMessage: popup.scanError
          highlightedId: popup.highlightedItemId
          selectedActionId: popup.actionItem ? popup.actionItem.id : ""

          onTileHoverChanged: function(itemId) {
            popup.highlightedItemId = itemId
          }
          onTileActivated: function(tile) {
            popup.pendingTrashItem = null
            if (tile.isDir && tile.path) {
              popup.navigateRequested(tile.path)
            } else if (tile.path) {
              popup.actionItem = tile
            }
          }
          onTileContextRequested: function(tile) {
            popup.pendingTrashItem = null
            popup.actionItem = (popup.actionItem && popup.actionItem.id === tile.id) ? null : tile
          }
          onOtherActivated: {
            popup.showAllItems = !popup.showAllItems
          }
        }

        // Contextual inline action bar when user right-clicks a tile or clicks a file
        Rectangle {
          id: actionBar
          width: parent.width
          visible: popup.actionItem !== null
          radius: popup._cardRadius()
          color: Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.12)
          border.width: Style.spacing.hairline
          border.color: Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.45)
          implicitHeight: visible ? Style.space(34) : 0

          readonly property bool isProtected: popup.actionItem
            ? Model.isProtectedPath(popup.actionItem.path, popup.homeDir)
            : true

          RowLayout {
            anchors.fill: parent
            anchors.leftMargin: Style.space(8)
            anchors.rightMargin: Style.space(6)
            spacing: Style.space(6)

            PlainText {
              text: popup.actionItem ? popup.actionItem.name : ""
              color: Commons.Color.popups.text
              font.family: Style.font.family
              font.pixelSize: Style.font.bodySmall
              font.bold: true
              elide: Text.ElideMiddle
              Layout.fillWidth: true
            }

            PlainText {
              text: popup.actionItem ? Model.formatBytes(popup.actionItem.bytes, popup._numFmt) : ""
              color: Commons.Color.muted
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
            }

            Button {
              text: strings.t("action.open")
              iconText: "󰏌"
              fontSize: Style.font.caption
              iconSize: Style.font.caption
              horizontalPadding: Style.space(7)
              verticalPadding: Style.space(3)
              foreground: Commons.Color.popups.text
              accent: Commons.Color.accent
              onClicked: if (popup.actionItem) popup.openPathRequested(popup.actionItem.path)
            }

            Button {
              visible: popup.actionItem !== null && Boolean(popup.actionItem.isDir)
              text: strings.t("action.terminal")
              iconText: "󰆍"
              fontSize: Style.font.caption
              iconSize: Style.font.caption
              horizontalPadding: Style.space(7)
              verticalPadding: Style.space(3)
              foreground: Commons.Color.popups.text
              accent: Commons.Color.accent
              onClicked: if (popup.actionItem) popup.terminalPathRequested(popup.actionItem.path)
            }

            Button {
              text: strings.t("action.copyPath")
              iconText: "󰆏"
              fontSize: Style.font.caption
              iconSize: Style.font.caption
              horizontalPadding: Style.space(7)
              verticalPadding: Style.space(3)
              foreground: Commons.Color.popups.text
              accent: Commons.Color.accent
              onClicked: if (popup.actionItem) popup.copyPathRequested(popup.actionItem.path)
            }

            Button {
              visible: !actionBar.isProtected
              text: strings.t("action.trash")
              iconText: "󰩹"
              fontSize: Style.font.caption
              iconSize: Style.font.caption
              horizontalPadding: Style.space(7)
              verticalPadding: Style.space(3)
              foreground: Commons.Color.urgent
              accent: Commons.Color.urgent
              onClicked: popup._requestTrashConfirm(popup.actionItem)
            }

            PlainText {
              visible: actionBar.isProtected
              text: "󰕥 " + strings.t("lens.protected")
              color: Commons.Color.muted
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
            }

            Button {
              iconText: "󰅖"
              iconSize: Style.font.caption
              horizontalPadding: Style.space(4)
              verticalPadding: Style.space(3)
              foreground: Commons.Color.muted
              onClicked: popup.actionItem = null
            }
          }
        }

        // Inline 2-click confirmation strip before moving a file or folder to Trash
        Rectangle {
          width: parent.width
          visible: popup.pendingTrashItem !== null
          radius: popup._cardRadius()
          color: Qt.rgba(Commons.Color.urgent.r, Commons.Color.urgent.g, Commons.Color.urgent.b, 0.14)
          border.width: Style.spacing.hairline
          border.color: Qt.rgba(Commons.Color.urgent.r, Commons.Color.urgent.g, Commons.Color.urgent.b, 0.55)
          implicitHeight: visible ? Style.space(36) : 0

          RowLayout {
            anchors.fill: parent
            anchors.leftMargin: Style.space(10)
            anchors.rightMargin: Style.space(8)
            spacing: Style.space(6)

            PlainText {
              text: popup.pendingTrashItem
                ? ("󰩹 " + strings.t("action.confirmTrash")
                    .arg(popup.pendingTrashItem.name)
                    .arg(Model.formatBytes(popup.pendingTrashItem.bytes, popup._numFmt)))
                : ""
              color: Commons.Color.popups.text
              font.family: Style.font.family
              font.pixelSize: Style.font.bodySmall
              Layout.fillWidth: true
              elide: Text.ElideMiddle
            }
            Button {
              text: strings.t("action.cancel")
              fontSize: Style.font.caption
              horizontalPadding: Style.space(8)
              verticalPadding: Style.space(3)
              foreground: Commons.Color.popups.text
              onClicked: popup.pendingTrashItem = null
            }
            Button {
              text: strings.t("action.moveToTrash")
              iconText: "󰩹"
              fontSize: Style.font.caption
              iconSize: Style.font.caption
              horizontalPadding: Style.space(8)
              verticalPadding: Style.space(3)
              selected: true
              foreground: Commons.Color.urgent
              accent: Commons.Color.urgent
              onClicked: popup._confirmPendingTrash()
            }
          }
        }

        // Ranked breakdown list synchronized with treemap hover
        Flickable {
          id: breakdownFlick
          width: parent.width
          visible: !popup.scanning && popup.scanItems.length > 0
          height: visible ? Math.min(breakdownCol.implicitHeight, Style.space(184)) : 0
          contentWidth: width
          contentHeight: breakdownCol.implicitHeight
          clip: true
          boundsBehavior: Flickable.StopAtBounds

          Column {
            id: breakdownCol
            width: breakdownFlick.width
            spacing: Style.space(2)

            Repeater {
              model: popup.visibleBreakdownItems
              delegate: Rectangle {
                id: rowItem
                required property var modelData
                required property int index

                readonly property real share: (popup.scanData && popup.scanData.totalBytes > 0)
                  ? (modelData.bytes / popup.scanData.totalBytes)
                  : 0
                readonly property bool isPendingTrash: popup.pendingTrashItem !== null && popup.pendingTrashItem.path === modelData.path
                readonly property bool rowHovered: rowHover.hovered || openBtn.hot || copyBtn.hot || trashBtn.hot
                readonly property bool isHot: rowHovered || isPendingTrash || popup.highlightedItemId === modelData.id
                readonly property bool canTrash: !Model.isProtectedPath(modelData.path, popup.homeDir)
                readonly property int colorSlot: index < 15 ? (index % 7) : 7

                onRowHoveredChanged: {
                  if (rowHovered) popup.highlightedItemId = modelData.id
                  else if (popup.highlightedItemId === modelData.id) popup.highlightedItemId = ""
                }

                width: breakdownCol.width
                height: Style.space(27)
                radius: Math.max(1, popup._cardRadius() - 1)
                color: isPendingTrash
                  ? Qt.rgba(Commons.Color.urgent.r, Commons.Color.urgent.g, Commons.Color.urgent.b, 0.14)
                  : (isHot
                    ? Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g, Commons.Color.popups.text.b, 0.08)
                    : "transparent")
                border.width: isPendingTrash ? Style.spacing.hairline : 0
                border.color: Qt.rgba(Commons.Color.urgent.r, Commons.Color.urgent.g, Commons.Color.urgent.b, 0.45)

                Behavior on color { ColorAnimation { duration: Style.duration(90) } }

                HoverHandler {
                  id: rowHover
                  acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad | PointerDevice.Stylus
                }

                MouseArea {
                  id: rowMouse
                  anchors.fill: parent
                  acceptedButtons: Qt.LeftButton | Qt.RightButton
                  cursorShape: modelData.isDir ? Qt.PointingHandCursor : Qt.ArrowCursor
                  onClicked: function(mouse) {
                    popup.pendingTrashItem = null
                    if (mouse.button === Qt.RightButton || !modelData.isDir) {
                      popup.actionItem = (popup.actionItem && popup.actionItem.id === modelData.id) ? null : modelData
                    } else {
                      popup.navigateRequested(modelData.path)
                    }
                  }
                }

                RowLayout {
                  anchors.fill: parent
                  anchors.leftMargin: Style.space(6)
                  anchors.rightMargin: Style.space(6)
                  spacing: Style.space(7)

                  Rectangle {
                    width: Style.space(7)
                    height: Style.space(7)
                    radius: Style.space(2)
                    color: popup._slotSwatch(rowItem.colorSlot)
                    Layout.alignment: Qt.AlignVCenter
                  }

                  PlainText {
                    text: Model.categoryGlyph(modelData.category, modelData.isDir)
                    color: Commons.Color.popups.text
                    opacity: 0.78
                    font.family: Style.font.family
                    font.pixelSize: Style.font.bodySmall
                    Layout.alignment: Qt.AlignVCenter
                  }

                  PlainText {
                    text: modelData.name
                    color: Commons.Color.popups.text
                    font.family: Style.font.family
                    font.pixelSize: Style.font.bodySmall
                    font.bold: rowItem.isHot
                    elide: Text.ElideRight
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignVCenter
                  }

                  // Fixed-width slot so swapping mini bar <-> hover icons never reflows the row
                  Item {
                    Layout.preferredWidth: Style.space(90)
                    Layout.preferredHeight: Style.space(22)
                    Layout.alignment: Qt.AlignVCenter

                    Rectangle {
                      visible: !rowItem.isHot
                      anchors.left: parent.left
                      anchors.right: parent.right
                      anchors.verticalCenter: parent.verticalCenter
                      height: Style.space(4)
                      radius: 2
                      color: Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g, Commons.Color.popups.text.b, 0.10)

                      Rectangle {
                        anchors.left: parent.left
                        anchors.top: parent.top
                        anchors.bottom: parent.bottom
                        width: Math.max(2, parent.width * Math.min(1, rowItem.share))
                        radius: 2
                        color: popup._slotSwatch(rowItem.colorSlot)
                      }
                    }

                    Row {
                      id: rowActions
                      visible: rowItem.isHot
                      anchors.right: parent.right
                      anchors.verticalCenter: parent.verticalCenter
                      spacing: Style.space(2)

                      Button {
                        id: openBtn
                        iconText: "󰏌"
                        iconSize: Style.font.caption
                        tooltipText: Model.neutralizeInline(strings.t("action.open"), 40)
                        horizontalPadding: Style.space(5)
                        verticalPadding: Style.space(2)
                        foreground: Commons.Color.popups.text
                        onClicked: popup.openPathRequested(modelData.path)
                      }
                      Button {
                        id: copyBtn
                        iconText: "󰆏"
                        iconSize: Style.font.caption
                        tooltipText: Model.neutralizeInline(strings.t("action.copyPath"), 40)
                        horizontalPadding: Style.space(5)
                        verticalPadding: Style.space(2)
                        foreground: Commons.Color.popups.text
                        onClicked: popup.copyPathRequested(modelData.path)
                      }
                      Button {
                        id: trashBtn
                        visible: rowItem.canTrash
                        iconText: "󰩹"
                        iconSize: Style.font.caption
                        tooltipText: Model.neutralizeInline(strings.t("action.trash"), 40)
                        horizontalPadding: Style.space(5)
                        verticalPadding: Style.space(2)
                        foreground: Commons.Color.urgent
                        accent: Commons.Color.urgent
                        onClicked: popup._requestTrashConfirm(modelData)
                      }
                    }
                  }

                  PlainText {
                    text: Model.formatBytes(modelData.bytes, popup._numFmt)
                    color: Commons.Color.popups.text
                    font.family: Style.font.family
                    font.pixelSize: Style.font.bodySmall
                    horizontalAlignment: Text.AlignRight
                    Layout.preferredWidth: Style.space(62)
                    Layout.alignment: Qt.AlignVCenter
                  }

                  PlainText {
                    text: Model.formatPercent(rowItem.share, popup._numFmt)
                    color: Commons.Color.muted
                    font.family: Style.font.family
                    font.pixelSize: Style.font.caption
                    horizontalAlignment: Text.AlignRight
                    Layout.preferredWidth: Style.space(34)
                    Layout.alignment: Qt.AlignVCenter
                  }
                }
              }
            }
          }
        }

        // Expand / collapse toggle when folder has >6 items
        Row {
          visible: !popup.scanning && popup.scanItems.length > 6
          anchors.horizontalCenter: parent.horizontalCenter

          Button {
            text: popup.showAllItems
              ? strings.t("action.collapseOther")
              : (strings.t("action.expandOther") + " (" + Commons.I18n.formatNumber(popup.scanItems.length) + ")")
            fontSize: Style.font.caption
            horizontalPadding: Style.space(10)
            verticalPadding: Style.space(2)
            foreground: Commons.Color.muted
            accent: Commons.Color.accent
            onClicked: popup.showAllItems = !popup.showAllItems
          }
        }
      }

      // ===================== TAB 2: RECLAIM =====================
      Column {
        width: parent.width
        spacing: Style.space(8)
        visible: popup.activeTab === "reclaim"

        // Hero reclaim summary banner
        Rectangle {
          width: parent.width
          radius: popup._cardRadius()
          color: Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.10)
          border.width: Style.spacing.hairline
          border.color: Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.30)
          implicitHeight: reclaimHeroRow.implicitHeight + Style.space(16)

          RowLayout {
            id: reclaimHeroRow
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            anchors.leftMargin: Style.space(12)
            anchors.rightMargin: Style.space(12)
            spacing: Style.space(10)

            Column {
              Layout.fillWidth: true
              spacing: Style.space(2)

              PlainText {
                text: strings.t("reclaim.heroLabel")
                color: Commons.Color.muted
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
                font.bold: true
              }
              PlainText {
                text: popup.reclaiming
                  ? "—"
                  : Model.formatBytes(popup.reclaimData ? popup.reclaimData.totalReclaimableBytes : 0, popup._numFmt)
                color: Commons.Color.popups.text
                font.family: Style.font.family
                font.pixelSize: Style.font.heading
                font.bold: true
              }
              PlainText {
                text: "󰕥 " + strings.t("reclaim.heroSub")
                color: Commons.Color.muted
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
                elide: Text.ElideRight
                width: parent.width
              }
            }

            Button {
              visible: !popup.reclaiming
                && popup.reclaimData !== null
                && popup.reclaimData.groups.length > 0
                && popup.reclaimData.groups[0].id === "trash"
                && popup.reclaimData.groups[0].itemCount > 0
              text: strings.t("action.emptyTrash")
              iconText: "󰆴"
              fontSize: Style.font.bodySmall
              iconSize: Style.font.bodySmall
              horizontalPadding: Style.space(10)
              verticalPadding: Style.space(5)
              bordered: true
              foreground: Commons.Color.urgent
              accent: Commons.Color.urgent
              onClicked: {
                popup.pendingTrashItem = null
                popup.confirmEmptyTrash = true
              }
            }
          }
        }

        // Inline confirm banner for permanent Empty Trash
        Rectangle {
          width: parent.width
          visible: popup.confirmEmptyTrash
          radius: popup._cardRadius()
          color: Qt.rgba(Commons.Color.urgent.r, Commons.Color.urgent.g, Commons.Color.urgent.b, 0.14)
          border.width: Style.spacing.hairline
          border.color: Qt.rgba(Commons.Color.urgent.r, Commons.Color.urgent.g, Commons.Color.urgent.b, 0.55)
          implicitHeight: visible ? Style.space(36) : 0

          RowLayout {
            anchors.fill: parent
            anchors.leftMargin: Style.space(10)
            anchors.rightMargin: Style.space(8)
            spacing: Style.space(6)

            PlainText {
              text: "󰀦 " + strings.t("action.confirmEmpty")
              color: Commons.Color.popups.text
              font.family: Style.font.family
              font.pixelSize: Style.font.bodySmall
              Layout.fillWidth: true
              elide: Text.ElideRight
            }
            Button {
              text: strings.t("action.cancel")
              fontSize: Style.font.caption
              horizontalPadding: Style.space(8)
              verticalPadding: Style.space(3)
              foreground: Commons.Color.popups.text
              onClicked: popup.confirmEmptyTrash = false
            }
            Button {
              text: strings.t("action.confirm")
              fontSize: Style.font.caption
              horizontalPadding: Style.space(8)
              verticalPadding: Style.space(3)
              selected: true
              foreground: Commons.Color.urgent
              accent: Commons.Color.urgent
              onClicked: {
                popup.confirmEmptyTrash = false
                popup.trashEmptyRequested()
              }
            }
          }
        }

        // Inline 2-click confirmation strip for Reclaim item Trash
        Rectangle {
          width: parent.width
          visible: popup.pendingTrashItem !== null
          radius: popup._cardRadius()
          color: Qt.rgba(Commons.Color.urgent.r, Commons.Color.urgent.g, Commons.Color.urgent.b, 0.14)
          border.width: Style.spacing.hairline
          border.color: Qt.rgba(Commons.Color.urgent.r, Commons.Color.urgent.g, Commons.Color.urgent.b, 0.55)
          implicitHeight: visible ? Style.space(36) : 0

          RowLayout {
            anchors.fill: parent
            anchors.leftMargin: Style.space(10)
            anchors.rightMargin: Style.space(8)
            spacing: Style.space(6)

            PlainText {
              text: popup.pendingTrashItem
                ? ("󰩹 " + strings.t("action.confirmTrash")
                    .arg(popup.pendingTrashItem.name)
                    .arg(Model.formatBytes(popup.pendingTrashItem.bytes, popup._numFmt)))
                : ""
              color: Commons.Color.popups.text
              font.family: Style.font.family
              font.pixelSize: Style.font.bodySmall
              Layout.fillWidth: true
              elide: Text.ElideMiddle
            }
            Button {
              text: strings.t("action.cancel")
              fontSize: Style.font.caption
              horizontalPadding: Style.space(8)
              verticalPadding: Style.space(3)
              foreground: Commons.Color.popups.text
              onClicked: popup.pendingTrashItem = null
            }
            Button {
              text: strings.t("action.moveToTrash")
              iconText: "󰩹"
              fontSize: Style.font.caption
              iconSize: Style.font.caption
              horizontalPadding: Style.space(8)
              verticalPadding: Style.space(3)
              selected: true
              foreground: Commons.Color.urgent
              accent: Commons.Color.urgent
              onClicked: popup._confirmPendingTrash()
            }
          }
        }

        // Reclaim scanning state
        Item {
          width: parent.width
          height: visible ? Style.space(180) : 0
          visible: popup.reclaiming

          Column {
            anchors.centerIn: parent
            spacing: Style.space(8)
            PlainText {
              anchors.horizontalCenter: parent.horizontalCenter
              text: "󰑐"
              color: Commons.Color.accent
              font.family: Style.font.family
              font.pixelSize: Style.font.iconLarge
              RotationAnimation on rotation {
                from: 0; to: 360
                duration: 950
                loops: Animation.Infinite
                running: popup.reclaiming && !Style.reduceMotion
              }
            }
            PlainText {
              anchors.horizontalCenter: parent.horizontalCenter
              text: strings.t("reclaim.scanning")
              color: Commons.Color.muted
              font.family: Style.font.family
              font.pixelSize: Style.font.bodySmall
            }
          }
        }

        // Error or clean state
        Column {
          width: parent.width
          spacing: Style.space(4)
          topPadding: Style.space(28)
          bottomPadding: Style.space(28)
          visible: !popup.reclaiming && (popup.reclaimError !== "" || (popup.reclaimData && popup.reclaimData.totalReclaimableBytes === 0))

          PlainText {
            anchors.horizontalCenter: parent.horizontalCenter
            text: popup.reclaimError !== "" ? "󰀦" : "󰗠"
            color: popup.reclaimError !== "" ? Commons.Color.urgent : Commons.Color.accent
            font.family: Style.font.family
            font.pixelSize: Style.font.display
          }
          PlainText {
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            text: popup.reclaimError !== "" ? popup.reclaimError : strings.t("reclaim.nothing")
            color: popup.reclaimError !== "" ? Commons.Color.urgent : Commons.Color.muted
            font.family: Style.font.family
            font.pixelSize: Style.font.bodySmall
          }
        }

        // Collapsible reclaim groups list
        Flickable {
          id: reclaimFlick
          width: parent.width
          visible: !popup.reclaiming && popup.reclaimError === "" && popup.reclaimData !== null && popup.reclaimData.totalReclaimableBytes > 0
          height: visible ? Math.min(reclaimListCol.implicitHeight, Style.space(416)) : 0
          contentWidth: width
          contentHeight: reclaimListCol.implicitHeight
          clip: true
          boundsBehavior: Flickable.StopAtBounds

          Column {
            id: reclaimListCol
            width: reclaimFlick.width
            spacing: Style.space(6)

            Repeater {
              model: (popup.reclaimData && popup.reclaimData.groups) ? popup.reclaimData.groups : []
              delegate: Rectangle {
                id: groupCard
                required property var modelData
                required property int index
                readonly property bool isOpen: popup._isGroupExpanded(modelData.id) && modelData.items.length > 0

                width: reclaimListCol.width
                radius: popup._cardRadius()
                color: Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g, Commons.Color.popups.text.b, 0.04)
                border.width: Style.spacing.hairline
                border.color: Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g, Commons.Color.popups.text.b, 0.09)
                implicitHeight: groupCol.implicitHeight + Style.space(8)

                Column {
                  id: groupCol
                  anchors.left: parent.left
                  anchors.right: parent.right
                  anchors.top: parent.top
                  anchors.margins: Style.space(4)
                  spacing: Style.space(3)

                  // Group header row
                  Rectangle {
                    width: parent.width
                    height: Style.space(34)
                    radius: Math.max(1, popup._cardRadius() - 2)
                    color: (modelData.items.length > 0 && grpMouse.containsMouse)
                      ? Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g, Commons.Color.popups.text.b, 0.06)
                      : "transparent"

                    MouseArea {
                      id: grpMouse
                      anchors.fill: parent
                      enabled: modelData.items.length > 0
                      hoverEnabled: true
                      cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                      onClicked: popup._toggleGroup(modelData.id)
                    }

                    RowLayout {
                      anchors.fill: parent
                      anchors.leftMargin: Style.space(6)
                      anchors.rightMargin: Style.space(6)
                      spacing: Style.space(8)

                      Rectangle {
                        readonly property color swatchColor: popup._slotSwatch(groupCard.index)
                        width: Style.space(22)
                        height: Style.space(22)
                        radius: Style.space(4)
                        color: Qt.rgba(swatchColor.r, swatchColor.g, swatchColor.b, 0.22)
                        PlainText {
                          anchors.centerIn: parent
                          text: popup._groupGlyph(modelData.id)
                          color: parent.swatchColor
                          font.family: Style.font.family
                          font.pixelSize: Style.font.bodySmall
                        }
                      }

                      Column {
                        Layout.fillWidth: true
                        spacing: 0
                        PlainText {
                          text: popup._groupTitle(modelData.id)
                            + (modelData.itemCount > 0 ? (" · " + Commons.I18n.formatNumber(modelData.itemCount)) : "")
                          color: Commons.Color.popups.text
                          font.family: Style.font.family
                          font.pixelSize: Style.font.bodySmall
                          font.bold: true
                        }
                        PlainText {
                          text: popup._groupDesc(modelData.id)
                          color: Commons.Color.muted
                          font.family: Style.font.family
                          font.pixelSize: Style.font.caption
                          elide: Text.ElideRight
                          width: parent.width
                        }
                      }

                      PlainText {
                        text: modelData.totalBytes > 0
                          ? Model.formatBytes(modelData.totalBytes, popup._numFmt)
                          : strings.t("reclaim.groupEmpty")
                        color: modelData.totalBytes > 0 ? Commons.Color.popups.text : Commons.Color.muted
                        font.family: Style.font.family
                        font.pixelSize: Style.font.bodySmall
                        font.bold: modelData.totalBytes > 0
                      }

                      PlainText {
                        visible: modelData.items.length > 0
                        text: Commons.I18n.rightToLeft ? "󰅁" : "󰅂"
                        color: Commons.Color.muted
                        font.family: Style.font.family
                        font.pixelSize: Style.font.bodySmall
                        rotation: groupCard.isOpen ? 90 : 0
                        Behavior on rotation { NumberAnimation { duration: Style.duration(140); easing.type: Easing.OutCubic } }
                      }
                    }
                  }

                  // Expanded items
                  Repeater {
                    model: groupCard.isOpen ? modelData.items.slice(0, 12) : []
                    delegate: Rectangle {
                      id: rRow
                      required property var modelData
                      readonly property bool isPendingTrash: popup.pendingTrashItem !== null && popup.pendingTrashItem.path === modelData.path
                      width: groupCol.width
                      height: Style.space(32)
                      radius: Math.max(1, popup._cardRadius() - 2)
                      color: isPendingTrash
                        ? Qt.rgba(Commons.Color.urgent.r, Commons.Color.urgent.g, Commons.Color.urgent.b, 0.14)
                        : (rHover.hovered
                          ? Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g, Commons.Color.popups.text.b, 0.06)
                          : "transparent")
                      border.width: isPendingTrash ? Style.spacing.hairline : 0
                      border.color: Qt.rgba(Commons.Color.urgent.r, Commons.Color.urgent.g, Commons.Color.urgent.b, 0.45)

                      HoverHandler {
                        id: rHover
                        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad | PointerDevice.Stylus
                      }

                      RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: Style.space(10)
                        anchors.rightMargin: Style.space(6)
                        spacing: Style.space(7)

                        PlainText {
                          text: modelData.isDir ? "󰉋" : "󰈔"
                          color: Commons.Color.muted
                          font.family: Style.font.family
                          font.pixelSize: Style.font.bodySmall
                        }

                        Column {
                          Layout.fillWidth: true
                          spacing: 0
                          PlainText {
                            text: modelData.name
                            color: Commons.Color.popups.text
                            font.family: Style.font.family
                            font.pixelSize: Style.font.bodySmall
                            elide: Text.ElideMiddle
                            width: parent.width
                          }
                          PlainText {
                            text: modelData.subtitle + " · " + popup._ageText(modelData)
                            color: Commons.Color.muted
                            font.family: Style.font.family
                            font.pixelSize: Style.font.caption
                            elide: Text.ElideMiddle
                            width: parent.width
                          }
                        }

                        PlainText {
                          text: Model.formatBytes(modelData.bytes, popup._numFmt)
                          color: Commons.Color.popups.text
                          font.family: Style.font.family
                          font.pixelSize: Style.font.bodySmall
                          font.bold: true
                        }

                        Button {
                          visible: modelData.kind !== "trash" && modelData.path !== ""
                          iconText: "󰏌"
                          iconSize: Style.font.caption
                          tooltipText: Model.neutralizeInline(strings.t("action.open"), 40)
                          horizontalPadding: Style.space(5)
                          verticalPadding: Style.space(3)
                          foreground: Commons.Color.muted
                          onClicked: popup.openPathRequested(modelData.path)
                        }

                        Button {
                          visible: modelData.kind === "trash"
                          text: strings.t("action.restore")
                          iconText: "󰦛"
                          fontSize: Style.font.caption
                          iconSize: Style.font.caption
                          horizontalPadding: Style.space(7)
                          verticalPadding: Style.space(3)
                          foreground: Commons.Color.accent
                          accent: Commons.Color.accent
                          onClicked: popup.trashRestoreRequested(modelData.trashName, modelData.name)
                        }

                        Button {
                          visible: modelData.kind !== "trash" && !Model.isProtectedPath(modelData.path, popup.homeDir)
                          text: strings.t("action.trash")
                          iconText: "󰩹"
                          fontSize: Style.font.caption
                          iconSize: Style.font.caption
                          horizontalPadding: Style.space(7)
                          verticalPadding: Style.space(3)
                          foreground: Commons.Color.urgent
                          accent: Commons.Color.urgent
                          onClicked: popup._requestTrashConfirm(modelData)
                        }
                      }
                    }
                  }
                }
              }
            }
          }
        }
      }

      // ===================== TAB 3: DRIVES =====================
      Flickable {
        id: drivesFlick
        width: parent.width
        visible: popup.activeTab === "drives"
        height: visible ? Math.min(drivesCol.implicitHeight, Style.space(460)) : 0
        contentWidth: width
        contentHeight: drivesCol.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds

        Column {
          id: drivesCol
          width: drivesFlick.width
          spacing: Style.space(8)

          // Removable drives section
          PlainText {
            text: strings.t("drives.removableSection").toUpperCase()
            color: Commons.Color.muted
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            font.bold: true
            font.letterSpacing: 0.6
          }

          Rectangle {
            width: parent.width
            visible: popup.removableDrives.length === 0
            radius: popup._cardRadius()
            color: Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g, Commons.Color.popups.text.b, 0.03)
            border.width: Style.spacing.hairline
            border.color: Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g, Commons.Color.popups.text.b, 0.08)
            implicitHeight: Style.space(44)

            Row {
              anchors.centerIn: parent
              spacing: Style.space(6)
              PlainText {
                text: "󰕓"
                color: Commons.Color.muted
                font.family: Style.font.family
                font.pixelSize: Style.font.body
              }
              PlainText {
                text: strings.t("drives.noRemovable")
                color: Commons.Color.muted
                font.family: Style.font.family
                font.pixelSize: Style.font.bodySmall
              }
            }
          }

          Repeater {
            model: popup.removableDrives
            delegate: Rectangle {
              required property var modelData
              readonly property bool working: popup.busyDevice !== "" && popup.busyDevice === modelData.device

              width: drivesCol.width
              radius: popup._cardRadius()
              color: Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, modelData.mounted ? 0.09 : 0.04)
              border.width: Style.spacing.hairline
              border.color: Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, modelData.mounted ? 0.35 : 0.16)
              implicitHeight: remCardCol.implicitHeight + Style.space(16)

              Column {
                id: remCardCol
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                anchors.leftMargin: Style.space(10)
                anchors.rightMargin: Style.space(10)
                spacing: Style.space(6)

                RowLayout {
                  width: parent.width
                  spacing: Style.space(8)

                  Rectangle {
                    width: Style.space(28)
                    height: Style.space(28)
                    radius: Style.space(5)
                    color: Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.20)
                    PlainText {
                      anchors.centerIn: parent
                      text: (modelData.transport === "mmc" || modelData.transport === "sd") ? "󰑹" : "󰕓"
                      color: Commons.Color.accent
                      font.family: Style.font.family
                      font.pixelSize: Style.font.icon
                    }
                  }

                  Column {
                    Layout.fillWidth: true
                    spacing: 1
                    Row {
                      spacing: Style.space(6)
                      PlainText {
                        text: modelData.name
                        color: Commons.Color.popups.text
                        font.family: Style.font.family
                        font.pixelSize: Style.font.body
                        font.bold: true
                      }
                      PlainText {
                        visible: popup._driveMeta(modelData) !== ""
                        text: popup._driveMeta(modelData)
                        color: Commons.Color.muted
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                        anchors.verticalCenter: parent.verticalCenter
                      }
                    }
                    PlainText {
                      text: modelData.mounted
                        ? strings.t("drives.freeOf")
                            .arg(Model.formatBytes(modelData.freeBytes, popup._numFmt))
                            .arg(Model.formatBytes(modelData.totalBytes, popup._numFmt))
                          + " · " + modelData.device
                        : (strings.t("drives.unmounted") + " · " + Model.formatBytes(modelData.totalBytes, popup._numFmt)
                          + (modelData.model ? (" · " + modelData.model) : ""))
                      color: Commons.Color.muted
                      font.family: Style.font.family
                      font.pixelSize: Style.font.caption
                      elide: Text.ElideRight
                      width: parent.width
                    }
                  }

                  Button {
                    visible: modelData.mounted && !working
                    iconText: "󰺔"
                    text: strings.t("action.inspect")
                    fontSize: Style.font.caption
                    iconSize: Style.font.caption
                    horizontalPadding: Style.space(7)
                    verticalPadding: Style.space(4)
                    foreground: Commons.Color.popups.text
                    accent: Commons.Color.accent
                    onClicked: {
                      popup.rootSwitched(modelData.mountpoint)
                      popup.tabSelected("lens")
                    }
                  }

                  Button {
                    visible: modelData.mounted && !working
                    iconText: "󰏌"
                    tooltipText: Model.neutralizeInline(strings.t("action.open"), 40)
                    iconSize: Style.font.caption
                    horizontalPadding: Style.space(6)
                    verticalPadding: Style.space(4)
                    foreground: Commons.Color.popups.text
                    onClicked: popup.openPathRequested(modelData.mountpoint)
                  }

                  Button {
                    visible: !modelData.mounted
                    iconText: working ? "󰑐" : "󰋊"
                    iconSpinning: working
                    text: working ? strings.t("drives.mounting") : strings.t("action.mount")
                    fontSize: Style.font.caption
                    iconSize: Style.font.caption
                    horizontalPadding: Style.space(9)
                    verticalPadding: Style.space(4)
                    bordered: true
                    foreground: Commons.Color.accent
                    accent: Commons.Color.accent
                    onClicked: if (!working) popup.driveMountRequested(modelData.device, modelData.name)
                  }

                  Button {
                    visible: modelData.mounted
                    iconText: working ? "󰑐" : "󰇪"
                    iconSpinning: working
                    text: working ? strings.t("drives.ejecting") : strings.t("action.eject")
                    fontSize: Style.font.caption
                    iconSize: Style.font.caption
                    horizontalPadding: Style.space(9)
                    verticalPadding: Style.space(4)
                    bordered: true
                    foreground: Commons.Color.accent
                    accent: Commons.Color.accent
                    onClicked: if (!working) popup.driveEjectRequested(modelData.device, modelData.name)
                  }
                }

                Rectangle {
                  visible: modelData.mounted && modelData.totalBytes > 0
                  width: parent.width
                  height: Style.space(5)
                  radius: height / 2
                  color: Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g, Commons.Color.popups.text.b, 0.12)

                  Rectangle {
                    anchors.left: parent.left
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    width: Math.max(2, parent.width * Math.min(1, modelData.usedPercent / 100))
                    radius: height / 2
                    color: popup._severityColor(modelData.usedPercent)
                  }
                }
              }
            }
          }

          // Internal volumes section
          PlainText {
            topPadding: Style.space(4)
            text: strings.t("drives.internalSection").toUpperCase()
            color: Commons.Color.muted
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            font.bold: true
            font.letterSpacing: 0.6
          }

          Repeater {
            model: popup.internalDrives
            delegate: Rectangle {
              required property var modelData
              width: drivesCol.width
              radius: popup._cardRadius()
              color: Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g, Commons.Color.popups.text.b, 0.04)
              border.width: Style.spacing.hairline
              border.color: Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g, Commons.Color.popups.text.b, 0.09)
              implicitHeight: intCardCol.implicitHeight + Style.space(16)

              Column {
                id: intCardCol
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                anchors.leftMargin: Style.space(10)
                anchors.rightMargin: Style.space(10)
                spacing: Style.space(6)

                RowLayout {
                  width: parent.width
                  spacing: Style.space(8)

                  Rectangle {
                    width: Style.space(28)
                    height: Style.space(28)
                    radius: Style.space(5)
                    color: Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g, Commons.Color.popups.text.b, 0.08)
                    PlainText {
                      anchors.centerIn: parent
                      text: "󰋊"
                      color: popup._severityColor(modelData.usedPercent)
                      font.family: Style.font.family
                      font.pixelSize: Style.font.icon
                    }
                  }

                  Column {
                    Layout.fillWidth: true
                    spacing: 1
                    Row {
                      spacing: Style.space(6)
                      PlainText {
                        text: modelData.name
                        color: Commons.Color.popups.text
                        font.family: Style.font.family
                        font.pixelSize: Style.font.body
                        font.bold: true
                      }
                      PlainText {
                        text: modelData.mountpoint
                        color: Commons.Color.accent
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                        anchors.verticalCenter: parent.verticalCenter
                      }
                      PlainText {
                        visible: popup._driveMeta(modelData) !== ""
                        text: popup._driveMeta(modelData)
                        color: Commons.Color.muted
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                        anchors.verticalCenter: parent.verticalCenter
                      }
                    }
                    PlainText {
                      text: strings.t("drives.freeOf")
                        .arg(Model.formatBytes(modelData.freeBytes, popup._numFmt))
                        .arg(Model.formatBytes(modelData.totalBytes, popup._numFmt))
                        + " (" + Model.formatPercent(modelData.usedPercent / 100, popup._numFmt) + ")"
                        + (modelData.model ? (" · " + modelData.model) : "")
                      color: Commons.Color.muted
                      font.family: Style.font.family
                      font.pixelSize: Style.font.caption
                      elide: Text.ElideRight
                      width: parent.width
                    }
                  }

                  Button {
                    visible: modelData.mounted
                    iconText: "󰺔"
                    text: strings.t("action.inspect")
                    fontSize: Style.font.caption
                    iconSize: Style.font.caption
                    horizontalPadding: Style.space(7)
                    verticalPadding: Style.space(4)
                    foreground: Commons.Color.popups.text
                    accent: Commons.Color.accent
                    onClicked: {
                      popup.rootSwitched(modelData.mountpoint)
                      popup.tabSelected("lens")
                    }
                  }

                  Button {
                    visible: modelData.mounted
                    iconText: "󰏌"
                    tooltipText: Model.neutralizeInline(strings.t("action.open"), 40)
                    iconSize: Style.font.caption
                    horizontalPadding: Style.space(6)
                    verticalPadding: Style.space(4)
                    foreground: Commons.Color.popups.text
                    onClicked: popup.openPathRequested(modelData.mountpoint)
                  }
                }

                Rectangle {
                  visible: modelData.totalBytes > 0
                  width: parent.width
                  height: Style.space(5)
                  radius: height / 2
                  color: Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g, Commons.Color.popups.text.b, 0.10)

                  Rectangle {
                    anchors.left: parent.left
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    width: Math.max(2, parent.width * Math.min(1, modelData.usedPercent / 100))
                    radius: height / 2
                    color: popup._severityColor(modelData.usedPercent)
                  }
                }
              }
            }
          }
        }
      }

      // ===================== FOOTER / TOAST =====================
      Rectangle {
        width: parent.width
        visible: popup.toastText !== ""
        radius: Math.max(1, popup._cardRadius() - 1)
        color: popup.toastIsError
          ? Qt.rgba(Commons.Color.urgent.r, Commons.Color.urgent.g, Commons.Color.urgent.b, 0.16)
          : Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.16)
        border.width: Style.spacing.hairline
        border.color: popup.toastIsError
          ? Qt.rgba(Commons.Color.urgent.r, Commons.Color.urgent.g, Commons.Color.urgent.b, 0.45)
          : Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.45)
        implicitHeight: visible ? Style.space(28) : 0

        RowLayout {
          anchors.fill: parent
          anchors.leftMargin: Style.space(8)
          anchors.rightMargin: Style.space(6)
          spacing: Style.space(6)

          PlainText {
            text: popup.toastIsError ? "󰀦" : "󰗠"
            color: popup.toastIsError ? Commons.Color.urgent : Commons.Color.accent
            font.family: Style.font.family
            font.pixelSize: Style.font.bodySmall
          }
          PlainText {
            text: popup.toastText
            color: Commons.Color.popups.text
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            elide: Text.ElideRight
            Layout.fillWidth: true
          }
          Button {
            visible: popup.undoTrashName !== "" && !popup.toastIsError
            text: strings.t("action.undo")
            iconText: "󰦛"
            fontSize: Style.font.caption
            iconSize: Style.font.caption
            horizontalPadding: Style.space(7)
            verticalPadding: Style.space(2)
            foreground: Commons.Color.accent
            accent: Commons.Color.accent
            onClicked: popup.trashRestoreRequested(popup.undoTrashName, popup.undoItemLabel)
          }
          Button {
            iconText: "󰅖"
            iconSize: Style.font.caption
            horizontalPadding: Style.space(4)
            verticalPadding: Style.space(2)
            foreground: Commons.Color.muted
            onClicked: popup.dismissToastRequested()
          }
        }
      }

      RowLayout {
        width: parent.width
        visible: popup.toastText === "" && popup.activeTab === "lens" && popup.scanData !== null && popup.scanData.ok && !popup.scanning
        spacing: Style.space(6)

        PlainText {
          text: popup.scanData
            ? strings.tn("lens.filesScanned", popup.scanData.fileCount)
                .arg(Commons.I18n.formatNumber(popup.scanData.fileCount))
                .arg(Commons.I18n.formatNumber(popup.scanData.durationMs))
            : ""
          color: Commons.Color.muted
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
        }

        PlainText {
          visible: popup.scanData !== null && Boolean(popup.scanData.cached)
          text: "· " + strings.t("lens.cached")
          color: Commons.Color.muted
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
        }

        PlainText {
          visible: popup.scanData !== null && Boolean(popup.scanData.partial || popup.scanData.capped)
          text: "· " + (popup.scanData && popup.scanData.capped ? strings.t("lens.capped") : strings.t("lens.partial"))
          color: Commons.Color.warning
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
        }

        Item { Layout.fillWidth: true }

        PlainText {
          text: Model.displayPath(popup.currentPath, popup.homeDir)
          color: Commons.Color.muted
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
          elide: Text.ElideMiddle
          Layout.maximumWidth: Style.space(220)
        }
      }
    }
  }
}
