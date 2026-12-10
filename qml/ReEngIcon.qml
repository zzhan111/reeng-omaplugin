import QtQuick
import QtQuick.Shapes
import "."

// 原创图标：逆时针回绕的弧线 + 三根声纹竖条（见 design/wireframes/02）。
Item {
  id: icon
  property color color: Theme.fg
  property real stroke: Math.max(1.2, width / 11)
  implicitWidth: 16
  implicitHeight: 16
  readonly property real cx: width / 2
  readonly property real cy: height / 2
  readonly property real r: width * 0.4
  function px(deg) { return cx + r * Math.cos(deg * Math.PI / 180) }
  function py(deg) { return cy + r * Math.sin(deg * Math.PI / 180) }
  Shape {
    anchors.fill: parent
    preferredRendererType: Shape.CurveRenderer
    ShapePath {
      strokeColor: icon.color; strokeWidth: icon.stroke; fillColor: "transparent"; capStyle: ShapePath.RoundCap; joinStyle: ShapePath.RoundJoin
      startX: icon.px(-80); startY: icon.py(-80)
      PathArc { x: icon.px(-12); y: icon.py(-12); radiusX: icon.r; radiusY: icon.r; useLargeArc: true; direction: PathArc.Counterclockwise }
      PathMove { x: icon.px(-12) - icon.width * 0.16; y: icon.py(-12) + icon.height * 0.10 }
      PathLine { x: icon.px(-12); y: icon.py(-12) }
      PathLine { x: icon.px(-12) + icon.width * 0.12; y: icon.py(-12) + icon.height * 0.15 }
    }
    ShapePath {
      strokeColor: icon.color; strokeWidth: icon.stroke * 0.95; fillColor: "transparent"; capStyle: ShapePath.RoundCap
      startX: icon.cx - icon.width * 0.16; startY: icon.cy - icon.height * 0.10
      PathLine { x: icon.cx - icon.width * 0.16; y: icon.cy + icon.height * 0.10 }
      PathMove { x: icon.cx; y: icon.cy - icon.height * 0.19 }
      PathLine { x: icon.cx; y: icon.cy + icon.height * 0.19 }
      PathMove { x: icon.cx + icon.width * 0.16; y: icon.cy - icon.height * 0.13 }
      PathLine { x: icon.cx + icon.width * 0.16; y: icon.cy + icon.height * 0.13 }
    }
  }
}
