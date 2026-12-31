import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// A program's columns (name, memory and CPU) and its close button, which asks
// before closing. The button stays muted until hovered, and a program that
// can't be closed shows a lock instead.
// Clicking elsewhere on the row shows or hides its processes.
// It only reports the clicks: the card decides what to do with them.
Item {
  id: row

  // Null paints a placeholder.
  required property var program
  required property var translations
  property string memory: ""
  property string cpu: ""
  // Column widths, shared with the card's header so they line up.
  required property real memoryWidth
  required property real cpuWidth
  required property real actionWidth
  // Whether the sample is recent enough to trust its pids.
  property bool fresh: false
  // Whether this program is waiting for confirmation.
  property bool confirming: false
  // Whether the keyboard selection is on this program.
  property bool selected: false
  // Whether its processes are shown under it.
  property bool expanded: false
  readonly property bool closable: fresh && program !== null && program.pids.length > 0
  readonly property bool asking: closable && confirming
  readonly property bool blocked: fresh && program !== null && !closable

  signal closeRequested()
  signal canceled()
  signal confirmed()
  signal toggled()

  height: Math.max(name.implicitHeight, row.actionWidth)

  CursorSurface {
    anchors.fill: parent
    hasCursor: row.selected
    foreground: Commons.Color.popups.text
  }
  // Under the buttons, so they keep their clicks.
  MouseArea {
    id: rowMouse
    anchors.fill: parent
    enabled: row.program !== null && !row.asking
    hoverEnabled: true
    cursorShape: Qt.PointingHandCursor
    onClicked: row.toggled()
  }

  CardText {
    id: name
    anchors.left: parent.left
    anchors.verticalCenter: parent.verticalCenter
    width: Math.min(implicitWidth, (row.asking ? confirmButton.x : memoryColumn.x) - extra.width - chevron.width - Style.space(8))
    elide: Text.ElideRight
    text: {
      if (!row.program)
        return "–"
      if (!row.asking)
        return row.program.name

      const count = row.program.pids.length
      const suffix = count > 1 ? " (" + count + ")" : ""
      return row.translations.t("confirm").arg(row.program.name + suffix)
    }
  }
  // How many processes the program groups. Never cut.
  CardText {
    id: extra
    anchors.left: name.right
    anchors.verticalCenter: parent.verticalCenter
    width: text ? implicitWidth + Style.space(4) : 0
    horizontalAlignment: Text.AlignRight
    visible: text !== ""
    text: row.program && !row.asking && row.program.details.length > 1 ? "(" + row.program.details.length + ")" : ""
    color: Commons.Color.muted
  }
  // Hints that the row expands, as on the CPU row. Only while hovered or
  // expanded, so the list stays clean.
  CardText {
    id: chevron
    anchors.left: extra.right
    anchors.verticalCenter: parent.verticalCenter
    width: Style.space(4) + implicitWidth
    horizontalAlignment: Text.AlignRight
    visible: !row.asking && (row.expanded || rowMouse.containsMouse)
    text: row.expanded ? "󰅀" : "󰅂"
    color: Commons.Color.muted
  }
  CardText {
    id: memoryColumn
    anchors.right: cpuColumn.left
    anchors.verticalCenter: parent.verticalCenter
    width: row.memoryWidth
    horizontalAlignment: Text.AlignRight
    visible: !row.asking
    text: row.memory
  }
  CardText {
    id: cpuColumn
    anchors.right: closeButton.left
    anchors.rightMargin: Style.space(8)
    anchors.verticalCenter: parent.verticalCenter
    width: row.cpuWidth
    horizontalAlignment: Text.AlignRight
    visible: !row.asking
    text: row.cpu
  }
  PanelActionButton {
    id: confirmButton
    anchors.right: closeButton.left
    anchors.verticalCenter: parent.verticalCenter
    size: row.actionWidth
    visible: row.asking
    iconText: "󰄬"
    tooltipText: row.translations.t("close")
    foreground: Commons.Color.urgent
    hoverColor: Commons.Color.urgent
    onClicked: row.confirmed()
  }
  // Shown dimmed until a fresh sample says whether it can close the program,
  // so the row doesn't change when the sample lands.
  // While asking, this cancels: a double click must not close anything.
  PanelActionButton {
    id: closeButton
    anchors.right: parent.right
    anchors.verticalCenter: parent.verticalCenter
    size: row.actionWidth
    visible: !row.blocked
    enabled: row.closable
    iconText: row.asking ? "󰅖" : "󰅙"
    tooltipText: row.translations.t(row.asking ? "cancel" : "close")
    foreground: row.asking ? Commons.Color.popups.text : Commons.Color.muted
    hoverColor: row.asking ? foreground : Commons.Color.urgent
    onClicked: {
      if (row.asking)
        row.canceled()
      else
        row.closeRequested()
    }
  }
  // In the close button's place, for programs that can't be closed.
  Item {
    anchors.fill: closeButton
    visible: row.blocked
    HoverHandler { id: blockedHover }
    CardText {
      anchors.centerIn: parent
      text: "󰌾"
      color: Commons.Color.muted
      font.pixelSize: Style.font.icon
    }
    PanelToolTip {
      visible: blockedHover.hovered
      text: row.translations.t("blocked")
    }
  }
}
