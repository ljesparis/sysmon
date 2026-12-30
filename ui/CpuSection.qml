import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Total CPU use, the load average and, expanded, each CPU.
Column {
  id: section

  // The latest sample's `cpu`, null until the first one.
  required property var cpu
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
      detail: section.cpu && section.cpu.temp != null
        ? Commons.I18n.formatNumber(Math.round(section.cpu.temp)) + " °C" : ""
      value: section.cpu ? section.percent(section.cpu.total) : "–"
      fraction: section.cpu ? section.cpu.total : 0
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
  // Load average over 1, 5 and 15 minutes, next to the number of CPUs it compares with.
  CardText {
    width: parent.width
    elide: Text.ElideRight
    font.pixelSize: Style.font.caption
    color: Commons.Color.muted
    text: {
      if (!section.cpu)
        return section.translations.t("loadavg").arg("–").arg("–").arg("–").arg("–")
      const l = section.cpu.loadavg
      return section.translations.t("loadavg")
        .arg(Commons.I18n.formatNumber(l[0], 2))
        .arg(Commons.I18n.formatNumber(l[1], 2))
        .arg(Commons.I18n.formatNumber(l[2], 2))
        .arg(Commons.I18n.formatNumber(section.cpu.cpus.length))
    }
    HoverHandler { id: loadavgHover }
    PanelToolTip {
      visible: loadavgHover.hovered
      text: section.translations.t("loadavgHint")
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
        model: section.expanded && section.cpu ? section.cpu.cpus.length : 0
        Meter {
          required property int index
          readonly property var core: section.cpu.cpus[index] || null
          label: core ? core.name.toUpperCase() : "–"
          value: core ? section.percent(core.busy) : "–"
          fraction: core ? core.busy : 0
        }
      }
    }
  }
}
