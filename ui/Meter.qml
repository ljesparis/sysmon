import QtQuick
import qs.Commons
import qs.Commons as Commons

// A label, its value, and a bar filled to `fraction`.
Column {
  id: meter

  property string label: ""
  property string value: ""
  property real fraction: 0
  property bool strong: false

  width: parent ? parent.width : 0
  spacing: Style.space(4)

  Item {
    width: parent.width
    height: Math.max(name.implicitHeight, amount.implicitHeight)

    Text {
      id: name
      anchors.left: parent.left
      width: parent.width - amount.implicitWidth - Style.space(12)
      elide: Text.ElideRight
      textFormat: Text.PlainText
      text: meter.label
      color: Commons.Color.popups.text
      font.family: Style.font.family
      font.pixelSize: Style.font.body
      font.bold: meter.strong
    }
    Text {
      id: amount
      anchors.right: parent.right
      textFormat: Text.PlainText
      text: meter.value
      color: Commons.Color.popups.text
      font.family: Style.font.family
      font.pixelSize: Style.font.body
    }
  }

  Rectangle {
    width: parent.width
    height: Style.space(4)
    radius: height / 2
    color: Util.alpha(Commons.Color.popups.text, 0.15)

    Rectangle {
      anchors.left: parent.left
      height: parent.height
      radius: parent.radius
      width: parent.width * Math.max(0, Math.min(1, meter.fraction))
      color: meter.strong && meter.fraction >= 0.9 ? Commons.Color.urgent : Commons.Color.accent
      Behavior on width { NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic } }
    }
  }
}
