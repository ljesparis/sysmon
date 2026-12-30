import QtQuick
import QtQuick.Controls as Controls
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

  readonly property int rowCount: 10
  readonly property string query: search.text.trim().toLowerCase()
  readonly property var matches: {
    if (!stats)
      return []
    return stats.top.filter(function(program) {
      return program.name.toLowerCase().includes(query)
    })
  }

  onQueryChanged: {
    confirming = ""
    list.positionViewAtBeginning()
  }
  onPopupOpenChanged: {
    fresh = false
    confirming = ""
    search.clear()
  }

  function close() {
    popupOpen = false
  }

  // SIGTERM, so the program can save its work and exit by itself.
  function terminate(program) {
    confirming = ""
    Quickshell.execDetached(["kill", "-TERM"].concat(program.pids.map(String)))
  }

  function gib(kib) {
    return Commons.I18n.formatNumber(kib / 1048576, 1)
  }

  function size(kib) {
    if (kib >= 1048576)
      return gib(kib) + " GiB"
    return Commons.I18n.formatNumber(Math.round(kib / 1024)) + " MiB"
  }

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("../i18n")
  }

  // Samples only while the card is open, so the closed widget costs nothing.
  Process {
    running: root.popupOpen
    command: {
      const url = String(Qt.resolvedUrl("../bin/sysmon"))
      const path = decodeURIComponent(url.replace(/^file:\/\//, ""))
      return ["setpriv", "--pdeathsig", "TERM", path]
    }
    stdout: SplitParser {
      onRead: function(line) {
        try {
          root.stats = JSON.parse(line)
          root.fresh = root.popupOpen
        } catch (e) {
          console.warn("sysmon: bad sample", e)
        }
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
    contentWidth: popup.fittedContentWidth(Style.space(360))
    contentHeight: popup.fittedContentHeight(column.implicitHeight)

    Column {
      id: column
      width: parent.width
      spacing: Style.space(12)

      CpuSection {
        width: parent.width
        stats: root.stats
        translations: strings
      }
      Column {
        width: parent.width
        spacing: Style.space(4)

        Meter {
          strong: true
          label: strings.t("memory")
          value: {
            if (!root.stats)
              return "–"
            return strings.t("used")
              .arg(root.gib(root.stats.used))
              .arg(root.gib(root.stats.total))
          }
          fraction: root.stats ? root.stats.used / root.stats.total : 0
          secondary: root.stats ? root.stats.cache / root.stats.total : 0
        }
        // What each part of the bar is, with its swatch.
        Row {
          spacing: Style.space(12)

          Repeater {
            model: [
              { key: "usedPart", field: "used", color: Commons.Color.accent },
              { key: "cachePart", field: "cache", color: Util.alpha(Commons.Color.accent, 0.4) },
              { key: "freePart", field: "free", color: Util.alpha(Commons.Color.popups.text, 0.15) }
            ]
            Row {
              required property var modelData
              spacing: Style.space(4)

              Rectangle {
                anchors.verticalCenter: parent.verticalCenter
                width: Style.space(8)
                height: width
                radius: width / 2
                color: modelData.color
              }
              CardText {
                font.pixelSize: Style.font.caption
                color: Commons.Color.muted
                text: strings.t(modelData.key)
                  .arg(root.stats ? root.size(root.stats[modelData.field]) : "–")
              }
            }
          }
        }
      }

      PanelSeparator { width: parent.width }

      CardText {
        text: strings.t("top")
        opacity: 0.7
      }
      TextField {
        id: search
        width: parent.width
        placeholderText: strings.t("search")
        foreground: Commons.Color.popups.text
        // The first Escape clears the search, the next one closes the card.
        Keys.onEscapePressed: {
          if (text)
            clear()
          else
            root.close()
        }
      }
      CardText {
        visible: root.stats !== null && root.matches.length === 0
        text: strings.t("none")
        opacity: 0.7
      }
      // Every match, largest first. Until the first sample, placeholders so the
      // card keeps its size when it lands.
      ListView {
        id: list
        width: parent.width + popup.padding
        height: Math.min(contentHeight, Style.space(360))
        spacing: Style.space(12)
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height

        Controls.ScrollBar.vertical: Controls.ScrollBar {
          policy: Controls.ScrollBar.AsNeeded
          palette.mid: Util.alpha(Commons.Color.popups.text, 0.6)
          palette.dark: Commons.Color.popups.text
        }

        model: ScriptModel {
          values: Array.from({ length: root.stats ? root.matches.length : root.rowCount }, (_, i) => i)
        }

        delegate: ProgramRow {
          required property int index

          width: column.width
          program: root.matches[index] || null
          translations: strings
          value: program ? root.size(program.kib) : ""
          fraction: program ? program.kib / root.stats.total : 0
          fresh: root.fresh
          confirming: program !== null && root.confirming === program.name
          onCloseRequested: root.confirming = program.name
          onCanceled: root.confirming = ""
          onConfirmed: root.terminate(program)
        }
      }
    }
  }
}
