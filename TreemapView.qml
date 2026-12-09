import QtQuick
import QtQuick.Layouts
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "SpaceModel.js" as Model

// Interactive, theme-aware squarified treemap with hover inspection,
// drill-down animation, RTL mirroring, and right-click context trigger.
Item {
  id: root

  property var items: []
  property real totalBytes: 0
  property real volumeTotalBytes: 0
  property var palette: ({ isLight: false, slots: [] })
  property var strings: null
  property string homeDir: ""
  property bool scanning: false
  property string errorMessage: ""
  property string highlightedId: ""
  property string selectedActionId: ""
  property int mapHeight: Style.space(212)

  // Expose computed otherItems so parent can expand the ranked list on click
  readonly property var layoutData: Model.computeTreemap(
    root.items || [],
    tileStage.width,
    tileStage.height,
    {
      gap: Style.space(3),
      maxTiles: 16,
      minShare: 0.008,
      otherLabel: root.strings ? root.strings.t("lens.other") : "Other"
    }
  )
  readonly property var tiles: layoutData.tiles || []
  readonly property var otherItems: layoutData.otherItems || []

  property var _hoveredTile: null
  readonly property var activeTile: {
    if (_hoveredTile) return _hoveredTile
    if (highlightedId) {
      for (var i = 0; i < tiles.length; i++) {
        if (tiles[i].id === highlightedId) return tiles[i]
      }
    }
    return null
  }

  signal tileActivated(var tile)
  signal tileContextRequested(var tile)
  signal tileHoverChanged(string itemId)
  signal otherActivated()

  implicitHeight: mapHeight + Style.space(6) + inspectorStrip.implicitHeight

  function _numFmt(val, dec) {
    return Commons.I18n.formatNumber(val, dec)
  }

  function _slotStyle(slotIndex) {
    var slots = (root.palette && root.palette.slots) ? root.palette.slots : []
    if (!slots.length) {
      return {
        swatch: String(Commons.Color.accent),
        fill: String(Commons.Color.accent),
        fillHover: String(Commons.Color.accent),
        border: String(Commons.Color.popups.border),
        text: String(Commons.Color.popups.text),
        subtext: String(Commons.Color.muted)
      }
    }
    var idx = Math.max(0, Math.floor(slotIndex || 0)) % slots.length
    return slots[idx]
  }

  function _tileRadius() {
    var cr = Style.cornerRadius
    if (cr <= 0) return Style.space(3)
    return Math.min(cr, Style.space(6))
  }

  // Trigger a gentle fade/scale settle when switching folders
  function pulseTransition() {
    if (Style.reduceMotion) return
    tileStage.opacity = 0.72
    tileStage.scale = 0.985
    tileStage.opacity = 1
    tileStage.scale = 1
  }

  onItemsChanged: {
    _hoveredTile = null
    pulseTransition()
  }

  Rectangle {
    id: mapFrame
    anchors.top: parent.top
    anchors.left: parent.left
    anchors.right: parent.right
    height: root.mapHeight
    radius: root._tileRadius() + Style.space(1)
    color: Qt.rgba(
      Commons.Color.popups.text.r,
      Commons.Color.popups.text.g,
      Commons.Color.popups.text.b,
      root.palette && root.palette.isLight ? 0.05 : 0.04
    )
    border.width: Style.spacing.hairline
    border.color: Qt.rgba(
      Commons.Color.popups.text.r,
      Commons.Color.popups.text.g,
      Commons.Color.popups.text.b,
      0.10
    )
    clip: true

    // Live treemap tiles
    Item {
      id: tileStage
      anchors.fill: parent
      anchors.margins: Style.space(3)
      visible: !root.scanning && root.errorMessage === "" && root.tiles.length > 0

      Behavior on opacity {
        NumberAnimation { duration: Style.duration(170); easing.type: Easing.OutCubic }
      }
      Behavior on scale {
        NumberAnimation { duration: Style.duration(170); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
      }

      Repeater {
        model: root.tiles

        delegate: Rectangle {
          id: tileRect
          required property var modelData
          required property int index

          readonly property var st: root._slotStyle(modelData.colorSlot)
          readonly property color borderBase: st.border
          readonly property bool isHot: tileMouse.containsMouse || (root.highlightedId !== "" && root.highlightedId === modelData.id)
          readonly property bool isActionTarget: root.selectedActionId !== "" && root.selectedActionId === modelData.id
          readonly property bool isDimmed: (root.highlightedId !== "" && !isHot)

          // Explicit RTL mirroring because x is positioned geometrically
          x: tileStage.LayoutMirroring.enabled
            ? Math.max(0, tileStage.width - modelData.x - modelData.w)
            : modelData.x
          y: modelData.y
          width: Math.max(1, modelData.w)
          height: Math.max(1, modelData.h)
          radius: Math.min(root._tileRadius(), Math.max(1, Math.min(width, height) * 0.25))
          color: isHot ? st.fillHover : st.fill
          border.width: (isHot || isActionTarget) ? Math.max(1, Style.space(1.5)) : Style.spacing.hairline
          border.color: isActionTarget
            ? Commons.Color.popups.text
            : (isHot
              ? Qt.rgba(
                  Commons.Color.popups.text.r,
                  Commons.Color.popups.text.g,
                  Commons.Color.popups.text.b,
                  0.68
                )
              : Qt.rgba(borderBase.r, borderBase.g, borderBase.b, 0.42))
          opacity: isDimmed ? 0.72 : 1.0
          clip: true

          Behavior on color {
            ColorAnimation { duration: Style.duration(110); easing.type: Easing.OutCubic }
          }
          Behavior on opacity {
            NumberAnimation { duration: Style.duration(110); easing.type: Easing.OutCubic }
          }

          // Subtle top-to-bottom sheen for dimensional depth without gradients fighting theme colors
          Rectangle {
            anchors.fill: parent
            radius: parent.radius
            gradient: Gradient {
              GradientStop { position: 0.0; color: Qt.rgba(1, 1, 1, isHot ? 0.14 : 0.08) }
              GradientStop { position: 0.55; color: Qt.rgba(1, 1, 1, 0.0) }
              GradientStop { position: 1.0; color: Qt.rgba(0, 0, 0, 0.14) }
            }
          }

          // Crisp inner top edge highlight
          Rectangle {
            visible: tileRect.width >= 20 && tileRect.height >= 14
            anchors.top: parent.top
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.leftMargin: parent.radius * 0.5
            anchors.rightMargin: parent.radius * 0.5
            anchors.topMargin: 1
            height: 1
            color: Qt.rgba(1, 1, 1, isHot ? 0.28 : 0.14)
          }

          // Subtle drill-in folder corner badge on large directory tiles
          PlainText {
            visible: modelData.isDir && tileRect.width >= 82 && tileRect.height >= 42
            anchors.top: parent.top
            anchors.right: parent.right
            anchors.topMargin: Style.space(5)
            anchors.rightMargin: Style.space(6)
            text: Commons.I18n.rightToLeft ? "󰅁" : "󰅂"
            color: tileRect.st.subtext
            opacity: tileRect.isHot ? 0.95 : 0.55
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
          }

          // Label stack (adaptive to tile width & height so text never collides)
          Column {
            visible: modelData.showLabel
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: Math.min(Style.space(7), Math.max(Style.space(3), tileRect.width * 0.08))
            anchors.rightMargin: (modelData.isDir && tileRect.width >= 82 && tileRect.height >= 42)
              ? Style.space(18)
              : Math.min(Style.space(7), Math.max(Style.space(3), tileRect.width * 0.08))
            spacing: Style.space(1)

            Row {
              width: parent.width
              spacing: Style.space(4)

              PlainText {
                visible: tileRect.width >= 76
                text: modelData.glyph
                color: tileRect.st.text
                opacity: 0.9
                font.family: Style.font.family
                font.pixelSize: tileRect.height >= 80 ? Style.font.body : Style.font.bodySmall
                anchors.verticalCenter: parent.verticalCenter
              }

              PlainText {
                width: Math.max(8, parent.width - (tileRect.width >= 76 ? Style.space(18) : 0))
                text: modelData.name
                color: tileRect.st.text
                font.family: Style.font.family
                font.pixelSize: (tileRect.width >= 140 && tileRect.height >= 90)
                  ? Style.font.subtitle
                  : (tileRect.height >= 48 ? Style.font.bodySmall : Style.font.caption)
                font.bold: true
                elide: Text.ElideRight
                maximumLineCount: 1
                anchors.verticalCenter: parent.verticalCenter
              }
            }

            PlainText {
              visible: modelData.showSize
              width: parent.width
              text: Model.formatBytes(modelData.bytes, root._numFmt)
                + (modelData.showPercent ? (" · " + Model.formatPercent(modelData.ratio, root._numFmt)) : "")
              color: tileRect.st.subtext
              font.family: Style.font.family
              font.pixelSize: (tileRect.width >= 140 && tileRect.height >= 90)
                ? Style.font.bodySmall
                : Style.font.caption
              elide: Text.ElideRight
              maximumLineCount: 1
            }

            PlainText {
              visible: modelData.isOther && tileRect.width >= 96 && tileRect.height >= 72
              width: parent.width
              text: root.strings
                ? root.strings.tn("lens.otherDetail", modelData.childCount).arg(Commons.I18n.formatNumber(modelData.childCount))
                : (modelData.childCount + " items")
              color: tileRect.st.subtext
              opacity: 0.85
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
              elide: Text.ElideRight
            }
          }

          // Compact centered glyph for medium-small unlabeled tiles
          PlainText {
            visible: !modelData.showLabel && modelData.showGlyph
            anchors.centerIn: parent
            text: modelData.glyph
            color: tileRect.st.text
            opacity: tileRect.isHot ? 0.95 : 0.72
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
          }

          // Subtle diagonal corner dot for partially-readable system folders
          Rectangle {
            visible: modelData.partial && tileRect.width >= 30 && tileRect.height >= 24
            anchors.bottom: parent.bottom
            anchors.right: parent.right
            anchors.margins: Style.space(4)
            width: Style.space(5)
            height: Style.space(5)
            radius: width / 2
            color: Commons.Color.warning
          }

          MouseArea {
            id: tileMouse
            anchors.fill: parent
            hoverEnabled: true
            acceptedButtons: Qt.LeftButton | Qt.RightButton
            cursorShape: (modelData.isDir || modelData.isOther) ? Qt.PointingHandCursor : Qt.ArrowCursor

            onEntered: {
              root._hoveredTile = modelData
              root.tileHoverChanged(modelData.id)
            }
            onExited: {
              if (root._hoveredTile && root._hoveredTile.id === modelData.id) {
                root._hoveredTile = null
                root.tileHoverChanged("")
              }
            }
            onClicked: function(mouse) {
              if (mouse.button === Qt.RightButton) {
                if (!modelData.isOther) root.tileContextRequested(modelData)
              } else {
                if (modelData.isOther) root.otherActivated()
                else root.tileActivated(modelData)
              }
            }
          }
        }
      }
    }

    // Scanning skeleton treemap so opening a folder feels instantaneous & zero-jump
    Item {
      id: skeletonLayer
      anchors.fill: parent
      anchors.margins: Style.space(3)
      visible: root.scanning

      property real pulse: 0.08
      SequentialAnimation on pulse {
        running: root.scanning && !Style.reduceMotion
        loops: Animation.Infinite
        NumberAnimation { from: 0.06; to: 0.14; duration: 650; easing.type: Easing.OutCubic }
        NumberAnimation { from: 0.14; to: 0.06; duration: 650; easing.type: Easing.OutCubic }
      }

      readonly property var blocks: [
        { rx: 0.00, ry: 0.00, rw: 0.44, rh: 0.62 },
        { rx: 0.00, ry: 0.64, rw: 0.44, rh: 0.36 },
        { rx: 0.45, ry: 0.00, rw: 0.33, rh: 0.50 },
        { rx: 0.79, ry: 0.00, rw: 0.21, rh: 0.50 },
        { rx: 0.45, ry: 0.52, rw: 0.24, rh: 0.48 },
        { rx: 0.70, ry: 0.52, rw: 0.30, rh: 0.27 },
        { rx: 0.70, ry: 0.81, rw: 0.30, rh: 0.19 }
      ]

      Repeater {
        model: skeletonLayer.blocks
        delegate: Rectangle {
          required property var modelData
          x: modelData.rx * skeletonLayer.width
          y: modelData.ry * skeletonLayer.height
          width: Math.max(4, modelData.rw * skeletonLayer.width)
          height: Math.max(4, modelData.rh * skeletonLayer.height)
          radius: root._tileRadius()
          color: Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, skeletonLayer.pulse)
        }
      }

      Rectangle {
        anchors.centerIn: parent
        radius: root._tileRadius()
        color: Qt.rgba(Commons.Color.popups.background.r, Commons.Color.popups.background.g, Commons.Color.popups.background.b, 0.90)
        border.width: Style.spacing.hairline
        border.color: Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.45)
        implicitWidth: scanRow.implicitWidth + Style.space(18)
        implicitHeight: scanRow.implicitHeight + Style.space(10)

        Row {
          id: scanRow
          anchors.centerIn: parent
          spacing: Style.space(6)
          PlainText {
            text: "󰑐"
            color: Commons.Color.accent
            font.family: Style.font.family
            font.pixelSize: Style.font.body
            RotationAnimation on rotation {
              from: 0; to: 360
              duration: 950
              loops: Animation.Infinite
              running: root.scanning && !Style.reduceMotion
            }
          }
          PlainText {
            text: root.strings ? root.strings.t("lens.scanning") : "Scanning folder sizes..."
            color: Commons.Color.popups.text
            font.family: Style.font.family
            font.pixelSize: Style.font.bodySmall
          }
        }
      }
    }

    // Empty or error overlay
    Column {
      anchors.centerIn: parent
      width: Math.min(parent.width - Style.space(32), Style.space(340))
      spacing: Style.space(4)
      visible: !root.scanning && (root.errorMessage !== "" || root.tiles.length === 0)

      PlainText {
        anchors.horizontalCenter: parent.horizontalCenter
        text: root.errorMessage !== "" ? "󰀦" : "󰉋"
        color: root.errorMessage !== "" ? Commons.Color.urgent : Commons.Color.muted
        font.family: Style.font.family
        font.pixelSize: Style.font.iconLarge
      }
      PlainText {
        width: parent.width
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.WordWrap
        text: root.errorMessage !== ""
          ? root.errorMessage
          : (root.strings ? root.strings.t("lens.empty") : "This folder is empty.")
        color: root.errorMessage !== "" ? Commons.Color.urgent : Commons.Color.muted
        font.family: Style.font.family
        font.pixelSize: Style.font.bodySmall
      }
    }
  }

  // Live hover inspector strip directly below the treemap
  Rectangle {
    id: inspectorStrip
    anchors.top: mapFrame.bottom
    anchors.topMargin: Style.space(6)
    anchors.left: parent.left
    anchors.right: parent.right
    implicitHeight: Style.space(26)
    radius: Math.min(root._tileRadius(), Style.space(4))
    color: Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g, Commons.Color.popups.text.b, root.activeTile ? 0.07 : 0.03)
    border.width: Style.spacing.hairline
    border.color: Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g, Commons.Color.popups.text.b, root.activeTile ? 0.14 : 0.06)

    RowLayout {
      anchors.fill: parent
      anchors.leftMargin: Style.space(8)
      anchors.rightMargin: Style.space(8)
      spacing: Style.space(6)
      visible: root.activeTile !== null

      Rectangle {
        width: Style.space(8)
        height: Style.space(8)
        radius: Style.space(2)
        Layout.alignment: Qt.AlignVCenter
        color: root.activeTile ? root._slotStyle(root.activeTile.colorSlot).swatch : "transparent"
      }

      PlainText {
        id: inspName
        text: root.activeTile ? root.activeTile.name : ""
        color: Commons.Color.popups.text
        font.family: Style.font.family
        font.pixelSize: Style.font.bodySmall
        font.bold: true
        elide: Text.ElideRight
        maximumLineCount: 1
        Layout.maximumWidth: inspectorStrip.width * 0.30
        Layout.alignment: Qt.AlignVCenter
      }

      PlainText {
        id: inspDetail
        text: {
          if (!root.activeTile) return ""
          var t = root.activeTile
          var sizeTxt = Model.formatBytes(t.bytes, root._numFmt)
          var shareTxt = Model.formatPercent(t.ratio, root._numFmt)
          if (t.isOther) {
            return sizeTxt + " · " + (root.strings
              ? root.strings.tn("lens.otherDetail", t.childCount).arg(Commons.I18n.formatNumber(t.childCount))
              : (t.childCount + " items"))
          }
          var out = sizeTxt + " (" + shareTxt + ")"
          if (t.isDir && t.childCount > 0 && root.strings) {
            out += " · " + root.strings.tn("lens.itemsCount", t.childCount).arg(Commons.I18n.formatNumber(t.childCount))
          }
          return out
        }
        color: Commons.Color.popups.text
        opacity: 0.78
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
        elide: Text.ElideRight
        Layout.fillWidth: true
        Layout.alignment: Qt.AlignVCenter
      }

      PlainText {
        id: inspHint
        text: {
          if (!root.activeTile || !root.strings) return ""
          if (root.activeTile.isOther) return root.strings.t("lens.otherHint")
          return root.activeTile.isDir ? root.strings.t("lens.folderHint") : root.strings.t("lens.fileHint")
        }
        color: Commons.Color.muted
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
        visible: inspectorStrip.width >= Style.space(420)
        Layout.alignment: Qt.AlignVCenter
      }
    }

    PlainText {
      visible: root.activeTile === null
      anchors.verticalCenter: parent.verticalCenter
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.leftMargin: Style.space(8)
      anchors.rightMargin: Style.space(8)
      text: root.strings ? root.strings.t("lens.hoverHint") : "Click a folder to drill in · Right-click any tile for actions"
      color: Commons.Color.muted
      font.family: Style.font.family
      font.pixelSize: Style.font.caption
      elide: Text.ElideRight
    }
  }
}
