import QtQuick
import QtQuick.Controls as Controls
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Left click: CPU, memory and the programs by memory or CPU, with a search. Right click: btop.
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
  // Name of the program picked with ↑/↓, for the same reason.
  property string selected: ""
  // "memory" or "cpu": what the programs are sorted by.
  property string sortBy: "memory"
  // Name of the program whose processes are shown, and how many of them.
  property string expanded: ""
  property int shownProcesses: processStep

  readonly property int processStep: 5
  readonly property int rowCount: 10
  // Program columns, shared by the header and every row.
  readonly property real memoryWidth: Style.space(80)
  readonly property real cpuWidth: Style.space(56)
  readonly property real actionWidth: Math.round(Style.space(22)) | 1
  readonly property string query: search.text.trim().toLowerCase()
  readonly property var matches: {
    if (!stats)
      return []
    const found = stats.programs.filter(function(program) {
      return program.name.toLowerCase().includes(query)
    })
    // The sample comes largest first by memory, which also breaks CPU ties.
    if (sortBy === "cpu")
      found.sort(function(a, b) { return b.cpu - a.cpu || b.kib - a.kib })
    return found
  }
  readonly property int selectedIndex: matches.findIndex(function(program) {
    return program.name === selected
  })

  onQueryChanged: {
    confirming = ""
    selected = ""
    expanded = ""
    list.positionViewAtBeginning()
  }
  // Collapse a program that has exited, so it doesn't reopen if it comes back.
  onStatsChanged: {
    if (expanded && stats && !stats.programs.some(function(p) { return p.name === expanded }))
      expanded = ""
  }
  onSortByChanged: {
    selected = ""
    list.positionViewAtBeginning()
  }
  onPopupOpenChanged: {
    fresh = false
    confirming = ""
    selected = ""
    expanded = ""
    search.clear()
  }

  // Shows the first processes of `program`, or hides them if they were shown.
  // Only one program at a time.
  function toggle(program) {
    shownProcesses = processStep
    expanded = expanded === program.name ? "" : program.name
  }

  // Moves the selection `step` rows, starting at the first one, and scrolls to it.
  function move(step) {
    if (matches.length === 0)
      return
    const index = selectedIndex < 0 ? 0 : Math.max(0, Math.min(matches.length - 1, selectedIndex + step))
    confirming = ""
    selected = matches[index].name
    list.positionViewAtIndex(index, ListView.Contain)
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

  // One decimal: most programs use well under 1% of the machine.
  function percent(fraction) {
    return Commons.I18n.formatNumber(fraction * 100, 1) + "%"
  }

  // A column name that sorts the list by `key`, marked while it does.
  component SortHeader: CardText {
    id: header
    required property string key
    readonly property bool active: root.sortBy === key

    anchors.verticalCenter: parent.verticalCenter
    horizontalAlignment: Text.AlignRight
    text: strings.t(key) + (active ? " ↓" : "")
    font.pixelSize: Style.font.caption
    font.bold: active
    color: active || headerMouse.containsMouse ? Commons.Color.popups.text : Commons.Color.muted

    MouseArea {
      id: headerMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: root.sortBy = header.key
    }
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
        cpu: root.stats ? root.stats.cpu : null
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
              .arg(root.gib(root.stats.memory.used))
              .arg(root.gib(root.stats.memory.total))
          }
          fraction: root.stats ? root.stats.memory.used / root.stats.memory.total : 0
          secondary: root.stats ? root.stats.memory.cache / root.stats.memory.total : 0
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
                  .arg(root.stats ? root.size(root.stats.memory[modelData.field]) : "–")
              }
            }
          }
        }
      }

      PanelSeparator { width: parent.width }

      TextField {
        id: search
        width: parent.width
        placeholderText: strings.t("search")
        foreground: Commons.Color.popups.text
        Keys.onUpPressed: root.move(-1)
        Keys.onDownPressed: root.move(1)
        // Asks to close the selected program; otherwise deletes text as usual.
        Keys.onDeletePressed: function(event) {
          const program = root.matches[root.selectedIndex]
          if (root.fresh && program && program.pids.length > 0) {
            root.confirming = program.name
            list.positionViewAtIndex(root.selectedIndex, ListView.Contain)
          } else {
            event.accepted = false
          }
        }
        Keys.onReturnPressed: confirm()
        Keys.onEnterPressed: confirm()
        // Escape cancels a confirmation, then clears the search, then closes the card.
        Keys.onEscapePressed: {
          if (root.confirming)
            root.confirming = ""
          else if (text)
            clear()
          else
            root.close()
        }

        function confirm() {
          const program = root.matches.find(function(p) { return p.name === root.confirming })
          if (program)
            root.terminate(program)
        }
      }
      // Column names, lined up with ProgramRow's. Memory and CPU sort the list.
      Item {
        width: parent.width
        height: programHeader.implicitHeight

        CardText {
          id: programHeader
          anchors.left: parent.left
          text: strings.t("program")
          font.pixelSize: Style.font.caption
          color: Commons.Color.muted
        }
        SortHeader {
          anchors.right: cpuHeader.left
          width: root.memoryWidth
          key: "memory"
        }
        SortHeader {
          id: cpuHeader
          anchors.right: parent.right
          anchors.rightMargin: root.actionWidth + Style.space(8)
          width: root.cpuWidth
          key: "cpu"
        }
      }
      CardText {
        visible: root.stats !== null && root.matches.length === 0
        text: strings.t("none")
        opacity: 0.7
      }
      // Every match, largest first by `sortBy`. Until the first sample,
      // placeholders so the card keeps its size when it lands.
      ListView {
        id: list
        width: parent.width + popup.padding
        height: Math.min(contentHeight, Style.space(360))
        spacing: Style.space(4)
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

        delegate: Column {
          id: entry
          required property int index
          readonly property var program: root.matches[index] || null
          readonly property bool expanded: program !== null && root.expanded === program.name

          width: column.width
          spacing: Style.space(4)

          ProgramRow {
            width: parent.width
            program: entry.program
            translations: strings
            memory: program ? root.size(program.kib) : ""
            cpu: program ? root.percent(program.cpu) : ""
            memoryWidth: root.memoryWidth
            cpuWidth: root.cpuWidth
            actionWidth: root.actionWidth
            fresh: root.fresh
            expanded: entry.expanded
            confirming: program !== null && root.confirming === program.name
            selected: program !== null && root.selected === program.name
            onCloseRequested: root.confirming = program.name
            onCanceled: root.confirming = ""
            onConfirmed: root.terminate(program)
            onToggled: {
              root.toggle(program)
              Qt.callLater(list.positionViewAtIndex, entry.index, ListView.Contain)
            }
          }
          ProgramDetails {
            width: parent.width
            visible: entry.expanded
            processes: entry.expanded ? entry.program.details : []
            translations: strings
            shown: root.shownProcesses
            step: root.processStep
            memoryRight: root.cpuWidth + Style.space(8) + root.actionWidth
            size: root.size
            onMoreRequested: root.shownProcesses += root.processStep
          }
        }
      }
    }
  }
}
