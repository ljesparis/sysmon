import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Left click: CPU, memory and the programs by memory, with a search. Right click: btop.
BarWidget {
  id: root
  moduleName: "ljesparis.sysmon"
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  property bool popupOpen: false
  property var stats: null
  // False until a sample arrives after opening: older pids may have been reused.
  property bool fresh: false
  // Name of the program waiting for confirmation. Not its row: rows get reordered.
  property string confirming: ""

  // The binary sends every program, largest first; the card shows this many.
  readonly property int rowCount: 10
  readonly property string query: search.text.trim().toLowerCase()
  readonly property var matches: !stats ? [] : stats.top.filter(function(program) {
    return program.name.toLowerCase().includes(query)
  })

  onQueryChanged: confirming = ""
  onPopupOpenChanged: { fresh = false; confirming = ""; search.clear() }

  function close() { popupOpen = false }

  // SIGTERM, so the program can save its work and exit by itself.
  function terminate(program) {
    confirming = ""
    Quickshell.execDetached(["kill", "-TERM"].concat(program.pids.map(String)))
  }

  function gib(kib) { return Commons.I18n.formatNumber(kib / 1048576, 1) }
  function size(kib) {
    return kib >= 1048576 ? gib(kib) + " GiB" : Commons.I18n.formatNumber(Math.round(kib / 1024)) + " MiB"
  }
  function percent(fraction) { return Commons.I18n.formatNumber(Math.round(fraction * 100)) + "%" }

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("../i18n") }

  // Samples only while the card is open, so the closed widget costs nothing.
  Process {
    running: root.popupOpen
    command: ["setpriv", "--pdeathsig", "TERM",
      decodeURIComponent(String(Qt.resolvedUrl("../bin/sysmon")).replace(/^file:\/\//, ""))]
    stdout: SplitParser {
      onRead: function(line) {
        try { root.stats = JSON.parse(line); root.fresh = root.popupOpen } catch (e) { console.warn("sysmon: bad sample", e) }
      }
    }
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "󰍛"
    tooltipText: root.popupOpen ? "" : strings.t("tooltip")
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.RightButton) {
        root.close()
        root.bar.run("omarchy-launch-or-focus-tui btop")
      } else {
        root.popupOpen = !root.popupOpen
      }
    }
  }

  // Not a PopupCard: those only get the keyboard after a click inside.
  KeyboardPanel {
    id: popup
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen
    focusTarget: search
    contentWidth: popup.fittedContentWidth(Style.space(300))
    contentHeight: popup.fittedContentHeight(column.implicitHeight)

    Column {
      id: column
      width: parent.width
      spacing: Style.space(12)

      Meter {
        strong: true
        label: strings.t("cpu")
        value: root.stats ? root.percent(root.stats.cpu) : "–"
        fraction: root.stats ? root.stats.cpu : 0
      }
      Meter {
        strong: true
        label: strings.t("memory")
        value: root.stats ? strings.t("used").arg(root.gib(root.stats.used)).arg(root.gib(root.stats.total)) : "–"
        fraction: root.stats ? root.stats.used / root.stats.total : 0
      }

      PanelSeparator { width: parent.width }

      Text {
        textFormat: Text.PlainText
        text: strings.t("top")
        color: Commons.Color.popups.text
        opacity: 0.7
        font.family: Style.font.family
        font.pixelSize: Style.font.body
      }
      TextField {
        id: search
        width: parent.width
        placeholderText: strings.t("search")
        foreground: Commons.Color.popups.text
        // The first Escape clears the search, the next one closes the card.
        Keys.onEscapePressed: text ? clear() : root.close()
      }
      Text {
        visible: root.stats !== null && root.matches.length === 0
        textFormat: Text.PlainText
        text: strings.t("none")
        color: Commons.Color.popups.text
        opacity: 0.7
        font.family: Style.font.family
        font.pixelSize: Style.font.body
      }
      // The largest matches. Until the first sample, placeholders so the card
      // keeps its size when it lands.
      Repeater {
        model: root.stats ? Math.min(root.rowCount, root.matches.length) : root.rowCount
        Item {
          id: row
          required property int index
          readonly property var program: root.matches[index] || null
          readonly property bool closable: root.fresh && program !== null && program.pids.length > 0
          readonly property bool asking: closable && root.confirming === program.name
          width: parent.width
          height: Math.max(meter.implicitHeight, closeButton.height)

          Meter {
            id: meter
            anchors.left: parent.left
            anchors.right: row.asking ? confirmButton.left : closeButton.left
            anchors.rightMargin: Style.space(8)
            anchors.verticalCenter: parent.verticalCenter
            label: !row.program ? "–" : !row.asking ? row.program.name
              : strings.t("confirm").arg(row.program.name
                + (row.program.pids.length > 1 ? " (" + row.program.pids.length + ")" : ""))
            value: row.program && !row.asking ? root.size(row.program.kib) : ""
            fraction: row.program ? row.program.kib / root.stats.total : 0
          }
          PanelActionButton {
            id: confirmButton
            anchors.right: closeButton.left
            anchors.verticalCenter: parent.verticalCenter
            visible: row.asking
            iconText: "󰄬"
            tooltipText: strings.t("close")
            foreground: Commons.Color.urgent
            hoverColor: Commons.Color.urgent
            onClicked: root.terminate(row.program)
          }
          // Always painted, but dimmed and blocked unless a fresh sample allows closing.
          // While asking, this cancels: a double click must not close anything.
          PanelActionButton {
            id: closeButton
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            enabled: row.closable
            iconText: row.asking ? "󰅖" : "󰅙"
            tooltipText: strings.t(row.asking ? "cancel" : "close")
            foreground: row.asking ? Commons.Color.popups.text : Commons.Color.urgent
            hoverColor: foreground
            onClicked: root.confirming = row.asking ? "" : row.program.name
          }
          // The disabled button ignores the mouse, so its tooltip lives in an item on top.
          Item {
            anchors.fill: closeButton
            visible: root.fresh && row.program !== null && !row.closable
            HoverHandler { id: blockedHover }
            PanelToolTip {
              visible: blockedHover.hovered
              text: strings.t("blocked")
            }
          }
        }
      }
    }
  }
}
