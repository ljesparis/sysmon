import QtQuick
import qs.Commons
import qs.Commons as Commons

// A label, its value, and a bar filled to `fraction`, then lighter up to
// `fraction + secondary`.
Column {
  id: meter

  property string label: ""
  // Muted, right after the label, and never cut.
  property string detail: ""
  property string value: ""
  property real fraction: 0
  property real secondary: 0
  property bool strong: false

  width: parent ? parent.width : 0
  spacing: Style.space(4)

  Item {
    width: parent.width
    height: Math.max(name.implicitHeight, amount.implicitHeight)

    CardText {
      id: name
      anchors.left: parent.left
      width: Math.min(implicitWidth, parent.width - amount.implicitWidth - extra.width - Style.space(12))
      elide: Text.ElideRight
      text: meter.label
      font.bold: meter.strong
    }
    CardText {
      id: extra
      anchors.left: name.right
      width: text ? implicitWidth + Style.space(4) : 0
      horizontalAlignment: Text.AlignRight
      visible: text !== ""
      text: meter.detail
      color: Commons.Color.muted
    }
    CardText {
      id: amount
      anchors.right: parent.right
      text: meter.value
    }
  }

  Rectangle {
    width: parent.width
    height: Style.space(4)
    radius: height / 2
    color: Util.alpha(Commons.Color.popups.text, 0.15)

    // Under the main fill, so only the part past it shows.
    Rectangle {
      visible: meter.secondary > 0
      anchors.left: parent.left
      height: parent.height
      radius: parent.radius
      width: parent.width * Math.max(0, Math.min(1, meter.fraction + meter.secondary))
      color: Util.alpha(Commons.Color.accent, 0.4)
      Behavior on width {
        NumberAnimation {
          duration: Style.duration(180)
          easing.type: Easing.OutCubic
        }
      }
    }
    Rectangle {
      anchors.left: parent.left
      height: parent.height
      radius: parent.radius
      width: parent.width * Math.max(0, Math.min(1, meter.fraction))
      color: meter.strong && meter.fraction >= 0.9 ? Commons.Color.urgent : Commons.Color.accent
      Behavior on width {
        NumberAnimation {
          duration: Style.duration(180)
          easing.type: Easing.OutCubic
        }
      }
    }
  }
}
