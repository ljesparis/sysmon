import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Total CPU use and, expanded, each CPU.
Column {
  id: section

  // The latest sample, null until the first one.
  required property var stats
  required property var translations
  property bool expanded: false

  spacing: Style.space(4)

  function percent(fraction) {
    return Commons.I18n.formatNumber(Math.round(fraction * 100)) + "%"
  }

  // The whole row shows or hides the CPUs; the arrow hints at it.
  Item {
    width: parent.width
    height: total.implicitHeight

    Meter {
      id: total
      strong: true
      label: section.translations.t("cpu") + (section.expanded ? " 󰅀" : " 󰅂")
      // Hidden without a known sensor.
      detail: section.stats && section.stats.cpu_temp != null
        ? Commons.I18n.formatNumber(Math.round(section.stats.cpu_temp)) + " °C" : ""
      value: section.stats ? section.percent(section.stats.cpu) : "–"
      fraction: section.stats ? section.stats.cpu : 0
    }
    MouseArea {
      id: mouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: section.expanded = !section.expanded
    }
    PanelToolTip {
      visible: mouse.containsMouse
      text: section.translations.t(section.expanded ? "hideCpus" : "showCpus")
    }
  }
  // Scrolls past a certain height, so many CPUs don't push the programs off the card.
  Flickable {
    id: list
    visible: section.expanded
    x: Style.space(12)
    width: parent.width - x
    height: Math.min(contentHeight, Style.space(240))
    contentHeight: cpus.implicitHeight
    clip: true
    interactive: contentHeight > height
    boundsBehavior: Flickable.StopAtBounds
    WheelScroll { flickable: list }

    Column {
      id: cpus
      width: parent.width
      spacing: Style.space(6)

      Repeater {
        model: section.expanded && section.stats ? section.stats.cpus.length : 0
        Meter {
          required property int index
          readonly property var cpu: section.stats.cpus[index] || null
          label: cpu ? cpu.name.toUpperCase() : "–"
          value: cpu ? section.percent(cpu.busy) : "–"
          fraction: cpu ? cpu.busy : 0
        }
      }
    }
  }
}
