import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// A program's memory and its close button, which asks before closing.
// The button stays muted until hovered, and a program that can't be closed
// shows a lock instead.
// It only reports the clicks: the card decides what to do with them.
Item {
  id: row

  // Null paints a placeholder.
  required property var program
  required property var translations
  property string value: ""
  property real fraction: 0
  // Whether the sample is recent enough to trust its pids.
  property bool fresh: false
  // Whether this program is waiting for confirmation.
  property bool confirming: false
  readonly property bool closable: fresh && program !== null && program.pids.length > 0
  readonly property bool asking: closable && confirming
  readonly property bool blocked: fresh && program !== null && !closable

  signal closeRequested()
  signal canceled()
  signal confirmed()

  height: Math.max(meter.implicitHeight, closeButton.height)

  Meter {
    id: meter
    anchors.left: parent.left
    anchors.right: row.asking ? confirmButton.left : closeButton.left
    anchors.rightMargin: Style.space(8)
    anchors.verticalCenter: parent.verticalCenter
    label: {
      if (!row.program)
        return "–"
      if (!row.asking)
        return row.program.name

      const count = row.program.pids.length
      const suffix = count > 1 ? " (" + count + ")" : ""
      return row.translations.t("confirm").arg(row.program.name + suffix)
    }
    detail: row.program && !row.asking && row.program.processes > 1 ? "(" + row.program.processes + ")" : ""
    value: row.asking ? "" : row.value
    fraction: row.fraction
  }
  PanelActionButton {
    id: confirmButton
    anchors.right: closeButton.left
    anchors.verticalCenter: parent.verticalCenter
    visible: row.asking
    iconText: "󰄬"
    tooltipText: row.translations.t("close")
    foreground: Commons.Color.urgent
    hoverColor: Commons.Color.urgent
    onClicked: row.confirmed()
  }
  // Placeholders and stale samples keep its space empty, so nothing shifts.
  // While asking, this cancels: a double click must not close anything.
  PanelActionButton {
    id: closeButton
    anchors.right: parent.right
    anchors.verticalCenter: parent.verticalCenter
    visible: row.closable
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
