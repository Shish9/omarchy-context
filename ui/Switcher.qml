import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import qs.Commons
import qs.Ui

// Omarchy Context — the context switcher.
//
// A keyboard-first overlay for taking manual control: search, activate, lock,
// hold for a while, or hand the desktop back to automatic detection. It shares
// the [menu] theme tokens, so it looks like the rest of Omarchy without
// hardcoding a single colour.
//
// Summoned by the shell:  omarchy-shell shell toggle omarchy-context.engine
Item {
  id: root

  property var shell: null
  property var manifest: null
  property string omarchyPath: Quickshell.env("OMARCHY_PATH")

  property bool opened: false
  property string filterText: ""
  property int selectedIndex: 0

  // Assigned by the shell host when the overlay is summoned; the binding is
  // the fallback for a load that beats the injection.
  property var service: shell && typeof shell.firstPartyServiceFor === "function"
    ? shell.firstPartyServiceFor("omarchy-context.engine") : null
  readonly property var snapshot: service ? service.snapshot : null
  readonly property var active: snapshot ? snapshot.active : null
  readonly property string lockedId: snapshot ? String(snapshot.locked || "") : ""

  property color background: Color.menu.background
  property color foreground: Color.menu.text
  property color border: Color.menu.border
  property var borderSpec: Border.surfaceSpec("menu", "border", border, Math.max(1, Style.space(2)))
  property color scrim: Color.menu.scrim
  property color selectedBackground: Color.menu.selectedBackground
  property color selectedText: Color.menu.selectedText
  readonly property color dim: Qt.darker(foreground, 1.5)
  property string fontFamily: Style.font.menuFamily
  readonly property int contentMargin: Style.spacing.panelPadding

  readonly property int cardWidth: Math.min(Style.space(460), panel.width - Style.gapsOut * 2)
  readonly property int rowHeight: Math.max(Style.space(34), Style.font.body + Style.spacing.md * 2)

  // The full catalogue, each row carrying its live confidence, ordered so the
  // most likely context is the one already under the cursor.
  readonly property var rows: {
    if (!service) return []
    var payload = service.contextsPayload()
    var list = []
    for (var i = 0; i < payload.contexts.length; i++) {
      var entry = payload.contexts[i]
      if (entry.enabled === false) continue
      list.push(entry)
    }
    list.sort(function (a, b) { return b.confidence - a.confidence })
    return list
  }

  readonly property var filtered: {
    var needle = String(root.filterText || "").toLowerCase().trim()
    if (!needle) return rows
    var out = []
    for (var i = 0; i < rows.length; i++) {
      if (String(rows[i].name).toLowerCase().indexOf(needle) !== -1
        || String(rows[i].id).toLowerCase().indexOf(needle) !== -1) out.push(rows[i])
    }
    return out
  }

  function open(payloadJson) {
    root.opened = true
    root.filterText = ""
    root.selectedIndex = 0
    if (service) service.scheduleTick()
    Qt.callLater(function () { keyCatcher.forceActiveFocus() })
  }

  function close() { root.opened = false }

  function dismiss() {
    root.opened = false
    if (root.shell && typeof root.shell.hide === "function")
      root.shell.hide((root.manifest && root.manifest.id) || "omarchy-context.engine")
  }

  function toggle() { root.opened ? root.dismiss() : root.open("{}") }

  function moveSelection(delta) {
    var count = root.filtered.length
    if (count === 0) return
    root.selectedIndex = ((root.selectedIndex + delta) % count + count) % count
  }

  function activateSelected(mode) {
    if (root.filtered.length === 0 || !service) return
    var entry = root.filtered[Math.max(0, Math.min(root.filtered.length - 1, root.selectedIndex))]
    if (mode === "lock") service.lockContext(entry.id)
    else if (mode === "hold") service.holdFor(entry.id, 120)
    else service.activateContext(entry.id, { manual: true })
    root.dismiss()
  }

  Connections {
    target: root.service
    enabled: root.service !== null
    function onSwitcherRequested() { root.toggle() }
  }

  PanelWindow {
    id: panel
    visible: root.opened
    anchors { top: true; bottom: true; left: true; right: true }
    color: "transparent"
    WlrLayershell.namespace: "omarchy-context-switcher"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive
    exclusionMode: ExclusionMode.Ignore

    Rectangle { anchors.fill: parent; color: root.scrim }
    MouseArea { anchors.fill: parent; onClicked: root.dismiss() }

    BorderSurface {
      id: card
      width: root.cardWidth
      height: Math.min(Style.space(520), body.implicitHeight + root.contentMargin * 2)
      radius: Style.cornerRadius
      anchors.centerIn: parent
      color: root.background
      borderSpec: root.borderSpec
      padding: root.contentMargin

      MouseArea { anchors.fill: parent; onClicked: {} }

      Item {
        id: keyCatcher
        anchors.fill: parent
        focus: true

        Keys.onPressed: function (event) {
          if (event.key === Qt.Key_Escape) { root.dismiss(); event.accepted = true }
          else if (event.key === Qt.Key_Down || (event.key === Qt.Key_N && (event.modifiers & Qt.ControlModifier))) {
            root.moveSelection(1); event.accepted = true
          } else if (event.key === Qt.Key_Up || (event.key === Qt.Key_P && (event.modifiers & Qt.ControlModifier))) {
            root.moveSelection(-1); event.accepted = true
          } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
            if (event.modifiers & Qt.ShiftModifier) root.activateSelected("lock")
            else if (event.modifiers & Qt.ControlModifier) root.activateSelected("hold")
            else root.activateSelected("switch")
            event.accepted = true
          } else if (event.key === Qt.Key_Backspace) {
            root.filterText = root.filterText.slice(0, -1)
            root.selectedIndex = 0
            event.accepted = true
          } else if (event.text && event.text.length === 1 && event.text.charCodeAt(0) >= 32) {
            root.filterText += event.text
            root.selectedIndex = 0
            event.accepted = true
          }
        }

        Column {
          id: body
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.top: parent.top
          spacing: Style.spacing.md

          // ------------------------------------------------------- header

          Row {
            width: parent.width
            spacing: Style.space(10)

            Text {
              anchors.verticalCenter: parent.verticalCenter
              text: "✦"
              color: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
              opacity: 0.7
            }

            Text {
              anchors.verticalCenter: parent.verticalCenter
              width: parent.width - Style.space(150)
              text: root.filterText === "" ? "Search contexts…" : root.filterText
              color: root.filterText === "" ? root.dim : root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
              elide: Text.ElideRight
            }

            Text {
              anchors.verticalCenter: parent.verticalCenter
              text: root.active
                ? (String(root.active.icon || "") + " " + root.active.name + (root.lockedId ? " 🔒" : ""))
                : "automatic"
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }
          }

          PanelSeparator { width: parent.width; foreground: root.foreground }

          // -------------------------------------------------------- rows

          Column {
            width: parent.width
            spacing: Style.space(2)

            Repeater {
              model: root.filtered

              Rectangle {
                id: row
                required property var modelData
                required property int index
                width: parent.width
                height: root.rowHeight
                radius: Style.space(4)
                color: index === root.selectedIndex ? root.selectedBackground : "transparent"

                Row {
                  anchors.fill: parent
                  anchors.leftMargin: Style.space(10)
                  anchors.rightMargin: Style.space(10)
                  spacing: Style.space(10)

                  Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: String(row.modelData.icon || "•")
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.body
                  }
                  Text {
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width - Style.space(180)
                    text: row.modelData.name
                    color: row.index === root.selectedIndex ? root.selectedText : root.foreground
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.body
                    elide: Text.ElideRight
                  }
                  Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: row.modelData.automatic ? "auto" : ""
                    color: root.dim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                  }
                  Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: row.modelData.confidence + "%"
                    color: row.modelData.confidence >= 70 ? root.foreground : root.dim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                  }
                }

                MouseArea {
                  anchors.fill: parent
                  hoverEnabled: true
                  cursorShape: Qt.PointingHandCursor
                  onEntered: root.selectedIndex = row.index
                  onClicked: root.activateSelected("switch")
                }
              }
            }

            Text {
              width: parent.width
              visible: root.filtered.length === 0
              text: "No context matches that."
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
              horizontalAlignment: Text.AlignHCenter
            }
          }

          PanelSeparator { width: parent.width; foreground: root.foreground }

          // ------------------------------------------------------ footer

          Row {
            width: parent.width
            spacing: Style.space(12)

            Text {
              text: "↵ switch   ⇧↵ lock   ^↵ hold 2h   esc close"
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }
          }

          Row {
            width: parent.width
            spacing: Style.space(8)

            Button {
              text: "Automatic"
              foreground: root.foreground
              fontFamily: root.fontFamily
              fontSize: Style.font.bodySmall
              bordered: true
              tooltipText: "Unlock and return to automatic detection"
              onClicked: { if (root.service) root.service.resumeAutomatic(); root.dismiss() }
            }
            Button {
              text: "Deactivate"
              foreground: root.foreground
              fontFamily: root.fontFamily
              fontSize: Style.font.bodySmall
              bordered: true
              visible: root.active !== null
              onClicked: { if (root.service) root.service.deactivateContext(); root.dismiss() }
            }
            Button {
              text: "New from current"
              foreground: root.foreground
              fontFamily: root.fontFamily
              fontSize: Style.font.bodySmall
              bordered: true
              tooltipText: "Create a custom context from what is running right now"
              onClicked: {
                if (root.service) root.service.createContextFromCurrent("My context", "✦")
                root.dismiss()
              }
            }
          }
        }
      }
    }
  }
}
