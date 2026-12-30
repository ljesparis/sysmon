import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// A program's processes, under its row when expanded: each one's command line
// and memory, then its pid, user, state and how long it has been running.
// Shows the first `shown`; a button below asks for more.
Column {
  id: details

  // The program's `details`, largest first by memory.
  required property var processes
  required property var translations
  // How many to show; the card raises it in steps of `step`.
  required property int shown
  required property int step
  // Where the row's memory column ends, so the numbers line up with it.
  required property real memoryRight
  required property var size

  signal moreRequested()

  readonly property int remaining: Math.max(0, processes.length - shown)

  spacing: Style.space(4)
  leftPadding: Style.space(12)

  function age(seconds) {
    if (seconds < 60)
      return seconds + " s"
    const minutes = Math.floor(seconds / 60)
    if (minutes < 60)
      return minutes + " min"
    const hours = Math.floor(minutes / 60)
    if (hours < 24)
      return hours + " h " + (minutes % 60) + " min"
    return Math.floor(hours / 24) + " d " + (hours % 24) + " h"
  }

  function state(letter) {
    const keys = {
      "R": "stateRunning", "S": "stateSleeping", "D": "stateWaiting", "Z": "stateZombie",
      "T": "stateStopped", "t": "stateTraced", "I": "stateIdle", "X": "stateDead"
    }
    return keys[letter] ? translations.t(keys[letter]) : letter
  }

  // The executable's file name instead of its whole path, so the arguments
  // that tell helpers apart fit.
  function shortCommand(command) {
    const space = command.indexOf(" ")
    const program = space < 0 ? command : command.slice(0, space)
    return program.slice(program.lastIndexOf("/") + 1) + (space < 0 ? "" : command.slice(space))
  }

  Repeater {
    model: details.processes.slice(0, details.shown)

    Column {
      id: entry
      required property var modelData
      width: details.width - details.leftPadding

      Item {
        width: parent.width
        height: command.implicitHeight

        CardText {
          id: command
          anchors.left: parent.left
          width: kib.x - Style.space(8)
          elide: Text.ElideRight
          font.pixelSize: Style.font.caption
          // Some processes clear their command line.
          text: entry.modelData.command ? details.shortCommand(entry.modelData.command) : "–"

          HoverHandler { id: commandHover }
          PanelToolTip {
            visible: commandHover.hovered && command.truncated
            text: entry.modelData.command
          }
        }
        CardText {
          id: kib
          anchors.right: parent.right
          anchors.rightMargin: details.memoryRight
          font.pixelSize: Style.font.caption
          text: details.size(entry.modelData.kib)
        }
      }
      CardText {
        width: parent.width
        elide: Text.ElideRight
        font.pixelSize: Style.font.caption
        color: Commons.Color.muted
        text: [
          entry.modelData.pid,
          entry.modelData.user,
          details.state(entry.modelData.state),
          details.age(entry.modelData.age)
        ].join(" · ")
      }
    }
  }
  CardText {
    visible: details.remaining > 0
    font.pixelSize: Style.font.caption
    color: moreMouse.containsMouse ? Commons.Color.popups.text : Commons.Color.accent
    text: details.translations.t("more")
      .arg(Math.min(details.step, details.remaining))
      .arg(details.remaining)

    MouseArea {
      id: moreMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: details.moreRequested()
    }
  }
}
