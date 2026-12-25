import QtQuick
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Left click: CPU, memory and the top programs by memory. Right click: btop.
BarWidget {
  id: root
  moduleName: "ljesparis.sysmon"
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  property bool popupOpen: false
  property var stats: null

  function close() { popupOpen = false }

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
        try { root.stats = JSON.parse(line) } catch (e) { console.warn("sysmon: bad sample", e) }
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

  PopupCard {
    id: popup
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen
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
      // One row per program received. Until the first sample, 10 placeholders
      // (TOP_COUNT in src/process.zig) so the card keeps its size when it lands.
      Repeater {
        model: root.stats ? root.stats.top.length : 10
        Meter {
          required property int index
          readonly property var program: root.stats ? root.stats.top[index] || null : null
          label: program ? program.name : "–"
          value: program ? root.size(program.kib) : ""
          fraction: program ? program.kib / root.stats.total : 0
        }
      }
    }
  }
}
