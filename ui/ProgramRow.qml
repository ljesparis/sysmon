import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// A program's memory and its close button, which asks before closing.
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
  // Always painted, but dimmed and blocked unless a fresh sample allows closing.
  // While asking, this cancels: a double click must not close anything.
  PanelActionButton {
    id: closeButton
    anchors.right: parent.right
    anchors.verticalCenter: parent.verticalCenter
    enabled: row.closable
    iconText: row.asking ? "󰅖" : "󰅙"
    tooltipText: row.translations.t(row.asking ? "cancel" : "close")
    foreground: row.asking ? Commons.Color.popups.text : Commons.Color.urgent
    hoverColor: foreground
    onClicked: {
      if (row.asking)
        row.canceled()
      else
        row.closeRequested()
    }
  }
  // The disabled button ignores the mouse, so its tooltip lives in an item on top.
  Item {
    anchors.fill: closeButton
    visible: row.fresh && row.program !== null && !row.closable
    HoverHandler { id: blockedHover }
    PanelToolTip {
      visible: blockedHover.hovered
      text: row.translations.t("blocked")
    }
  }
}
