import QtQuick
import qs.Commons
import qs.Ui

// Thin PopupCard shell wrapping SpacePanelContent so the popup inherits
// Omarchy's native open/close motion, click-outside dismissal, screen clamping,
// and RTL mirroring.
PopupCard {
  id: card

  required property var strings
  required property string homeDir
  property var summary: null
  property var scanData: null
  property var reclaimData: null
  property var drives: []
  property var palette: ({ isLight: false, slots: [] })

  property string activeTab: "lens"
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

  contentWidth: card.fittedContentWidth(Style.space(544))
  contentHeight: card.fittedContentHeight(inner.implicitHeight, Style.space(660))

  onHighlightedItemIdChanged: inner.highlightedItemId = highlightedItemId

  SpacePanelContent {
    id: inner
    width: parent.width
    open: card.open
    strings: card.strings
    homeDir: card.homeDir
    summary: card.summary
    scanData: card.scanData
    reclaimData: card.reclaimData
    drives: card.drives
    palette: card.palette
    activeTab: card.activeTab
    scanRoot: card.scanRoot
    currentPath: card.currentPath
    scanning: card.scanning
    reclaiming: card.reclaiming
    busyDevice: card.busyDevice
    scanError: card.scanError
    reclaimError: card.reclaimError
    warnPercent: card.warnPercent
    urgentPercent: card.urgentPercent
    minLargeFileMB: card.minLargeFileMB
    toastText: card.toastText
    toastIsError: card.toastIsError
    undoTrashName: card.undoTrashName
    undoItemLabel: card.undoItemLabel

    onCloseRequested: card.close()
    onTabSelected: function(tab) { card.tabSelected(tab) }
    onNavigateRequested: function(path) { card.navigateRequested(path) }
    onRootSwitched: function(rootPath) { card.rootSwitched(rootPath) }
    onRefreshRequested: card.refreshRequested()
    onOpenPathRequested: function(path) { card.openPathRequested(path) }
    onTerminalPathRequested: function(path) { card.terminalPathRequested(path) }
    onCopyPathRequested: function(path) { card.copyPathRequested(path) }
    onTrashMoveRequested: function(path, label, bytes) { card.trashMoveRequested(path, label, bytes) }
    onTrashRestoreRequested: function(trashName, label) { card.trashRestoreRequested(trashName, label) }
    onTrashEmptyRequested: card.trashEmptyRequested()
    onDriveMountRequested: function(device, label) { card.driveMountRequested(device, label) }
    onDriveEjectRequested: function(device, label) { card.driveEjectRequested(device, label) }
    onDismissToastRequested: card.dismissToastRequested()
  }
}
