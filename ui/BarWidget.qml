import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland
import qs.Commons
import qs.Ui

// Omarchy Context — the bar indicator and the Context panel.
//
// A view, not a brain: everything it renders comes from the service's
// `snapshot`, and every action it offers is a call back into the service. That
// split is what lets the CLI, the switcher overlay and this panel stay in
// agreement without any of them owning state.
Panel {
  id: root
  moduleName: "omarchy-context.engine"
  manageIpc: false

  property var service: bar && bar.shell && typeof bar.shell.firstPartyServiceFor === "function"
    ? bar.shell.firstPartyServiceFor("omarchy-context.engine") : null
  readonly property var snapshot: service ? service.snapshot : null
  readonly property var active: snapshot ? snapshot.active : null
  readonly property var suggestion: snapshot ? snapshot.suggestion : null
  readonly property var results: snapshot && snapshot.results ? snapshot.results : []
  readonly property string lockedId: snapshot ? String(snapshot.locked || "") : ""

  // context | history | settings
  property string view: "context"
  // A pending suggestion shows in its own passive popup, never in the panel:
  // a card that appears on its own must not take the keyboard away from
  // whatever the user is actually typing into.
  property bool suggestionOpen: false
  property bool cursorActive: false
  property int cursorIndex: 0

  readonly property color foreground: bar ? bar.foreground : Color.foreground
  readonly property color urgent: bar ? bar.urgent : Color.urgent
  readonly property color dim: Qt.darker(foreground, 1.55)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  readonly property bool detectionOn: setting("detection", true) === true
  readonly property bool showLabel: setting("showLabel", true) === true

  // The suggestion is a single event for the session, but a bar exists on every
  // monitor. Only the instance on the focused monitor puts the card up.
  readonly property bool primaryInstance: {
    var window = root.QsWindow ? root.QsWindow.window : null
    var screen = window ? window.screen : null
    if (!screen || !Hyprland.focusedMonitor) return true
    return String(screen.name) === String(Hyprland.focusedMonitor.name)
  }

  // --------------------------------------------------------------- indicator

  readonly property string glyph: active ? String(active.icon || "●") : "○"
  readonly property string label: active ? String(active.label || "") : "AUTO"
  readonly property string indicatorText: showLabel && label !== ""
    ? glyph + "  " + label : glyph
  readonly property string tooltip: {
    if (!detectionOn) return "Omarchy Context — detection off"
    if (!active) return "Omarchy Context — " + (snapshot ? snapshot.state.toLowerCase() : "starting")
    return active.name + " · " + active.confidence + "%" + (lockedId ? " · locked" : "")
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight
  visible: setting("showIndicator", true) === true

  // Push shell.json settings down into the engine whenever they change; the
  // native Omarchy widget-settings UI stays the source of truth for them.
  onSettingsChanged: if (service) service.applySettings(settings)
  Component.onCompleted: if (service) service.applySettings(settings)

  onOpenedChanged: {
    if (opened) {
      cursorActive = false
      cursorIndex = 0
      if (service) service.scheduleTick()
      Qt.callLater(function () { keyCatcher.forceActiveFocus() })
    } else {
      view = "context"
    }
  }

  Connections {
    target: root.service
    enabled: root.service !== null

    function onDetectionUpdated() {
      var pending = root.service.snapshot.suggestion
      root.suggestionOpen = pending !== null && pending !== undefined
        && root.primaryInstance
        && root.setting("suggestions", true) === true
      if (root.suggestionOpen) suggestionTimeout.restart()
      else suggestionTimeout.stop()
    }

    function onPanelRequested() { if (root.primaryInstance) { root.view = "context"; root.toggle() } }
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.indicatorText
    fontSize: Style.font.caption
    tooltipText: root.tooltip
    active: root.lockedId !== ""
    dimmed: !root.detectionOn || !root.active
    onPressed: function (buttonCode) {
      if (buttonCode === Qt.RightButton) {
        if (root.service) root.service.scheduleTick()
      } else if (buttonCode === Qt.MiddleButton) {
        root.bar.run("omarchy-shell shell toggle omarchy-context.engine")
      } else {
        root.view = "context"
        root.toggle()
      }
    }
  }

  // ------------------------------------------------------------------- panel

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(400))
    contentHeight: panel.fittedContentHeight(content.implicitHeight, Style.space(620))

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      onCloseRequested: root.close()
      onTabRequested: function (direction) { root.switchPanel(direction) }
      onMoveRequested: function (dx, dy) {
        if (!root.cursorActive) { root.cursorActive = true; return }
        if (root.view !== "context" || dy === 0) return
        var count = root.otherContexts.length
        if (count === 0) return
        root.cursorIndex = Math.max(0, Math.min(count - 1, root.cursorIndex + dy))
      }
      onActivateRequested: {
        if (root.cursorActive && root.otherContexts.length > 0)
          root.switchTo(root.otherContexts[root.cursorIndex].id)
      }
      onTextKey: function (text) {
        var key = String(text).toLowerCase()
        if (root.suggestion) {
          if (key === "s") { root.answer("switch"); return }
          if (key === "i") { root.answer("ignore"); return }
          if (key === "a") { root.answer("always"); return }
        }
        if (key === "h") root.view = root.view === "history" ? "context" : "history"
        else if (key === ",") root.view = root.view === "settings" ? "context" : "settings"
        else if (key === "l") root.toggleLock()
        else if (key === "u") { if (root.service) root.service.deactivateContext() }
        else if (key === "r") { if (root.service) root.service.scheduleTick() }
      }

      Flickable {
        id: flick
        anchors.fill: parent
        contentWidth: width
        contentHeight: content.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        interactive: contentHeight > height
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        Column {
          id: content
          width: flick.width
          spacing: Style.space(12)

          // ------------------------------------------------------- history

          Loader {
            width: parent.width
            active: root.view === "history"
            visible: active
            sourceComponent: HistoryView { }
          }

          // ------------------------------------------------------ settings

          Loader {
            width: parent.width
            active: root.view === "settings"
            visible: active
            sourceComponent: SettingsView { }
          }

          // ------------------------------------------------- context view

          Loader {
            width: parent.width
            active: root.view === "context"
            visible: active
            sourceComponent: ContextView { }
          }
        }
      }
    }
  }

  // ------------------------------------------------------- suggestion popup

  PopupCard {
    id: suggestionCard
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.suggestionOpen && root.suggestion !== null
    triggerMode: "hover"
    contentWidth: suggestionCard.fittedContentWidth(Style.space(340))
    contentHeight: suggestionCard.fittedContentHeight(suggestionBody.implicitHeight, Style.space(420))

    SuggestionView {
      id: suggestionBody
      width: parent ? parent.width : 0
    }
  }

  // A card nobody answered is not a mandate. After a while it withdraws itself
  // and takes the same snooze that "Ignore" would have.
  Timer {
    id: suggestionTimeout
    interval: 25000
    repeat: false
    onTriggered: if (root.suggestion) root.answer("ignore")
  }

  // ------------------------------------------------------------ derived data

  // Everything except the active context, strongest first, so the panel's
  // "other contexts" list is ordered by what is nearly true right now.
  readonly property var otherContexts: {
    var out = []
    for (var i = 0; i < results.length; i++) {
      if (active && results[i].id === active.id) continue
      out.push(results[i])
    }
    return out.slice(0, 7)
  }

  readonly property var detectedList: {
    if (active && active.matched) return active.matched
    if (results.length > 0) return results[0].matched
    return []
  }

  function stateText() {
    if (!detectionOn) return "Detection off"
    if (!snapshot) return "Starting"
    switch (snapshot.state) {
      case "IDLE": return "Idle — no strong signals"
      case "DETECTING": return "Detecting"
      case "SUGGESTED": return "Waiting for you"
      case "TRANSITIONING": return "Switching"
      case "EXITING": return "Signals fading"
      default: return "Active"
    }
  }

  function relativeTime(timestamp) {
    var value = new Date(Number(timestamp))
    var hours = value.getHours()
    var minutes = value.getMinutes()
    return (hours < 10 ? "0" : "") + hours + ":" + (minutes < 10 ? "0" : "") + minutes
  }

  // --------------------------------------------------------------- commands

  function answer(choice) {
    if (!service || !suggestion) return
    suggestionOpen = false
    suggestionTimeout.stop()
    service.respondToSuggestion(suggestion.id, choice)
  }

  function switchTo(id) {
    if (!service) return
    service.activateContext(id, { manual: true })
    close()
  }

  function toggleLock() {
    if (!service) return
    if (lockedId) service.unlockContext()
    else if (active) service.lockContext(active.id)
  }

  // Writes one inline setting back into this widget's shell.json entry, which
  // is the same storage the native settings UI edits.
  function setSetting(key, value) {
    if (!bar || !bar.shell || typeof bar.shell.mutateShellConfig !== "function") return
    bar.shell.mutateShellConfig(function (config) {
      var sections = ["left", "center", "right"]
      if (!config.bar || !config.bar.layout) return
      for (var s = 0; s < sections.length; s++) {
        var entries = config.bar.layout[sections[s]]
        if (!Array.isArray(entries)) continue
        for (var i = 0; i < entries.length; i++) {
          if (entries[i] && String(entries[i].id) === root.moduleName) entries[i][key] = value
        }
      }
    })
  }

  // ------------------------------------------------------------- components

  component SectionLabel: PanelSectionHeader {
    foreground: root.foreground
    fontFamily: root.fontFamily
  }

  component BodyText: Text {
    color: root.dim
    font.family: root.fontFamily
    font.pixelSize: Style.font.bodySmall
    wrapMode: Text.WordWrap
  }

  component ConfidenceBar: Item {
    property real value: 0
    property color tint: root.foreground
    implicitHeight: Style.space(4)

    Rectangle {
      anchors.fill: parent
      radius: height / 2
      color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.12)
    }
    Rectangle {
      height: parent.height
      width: parent.width * Math.max(0, Math.min(1, parent.value / 100))
      radius: height / 2
      color: parent.tint
      Behavior on width { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
    }
  }

  // ---------------------------------------------------------- context view

  component ContextView: Column {
    width: parent ? parent.width : 0
    spacing: Style.space(12)

    Column {
      width: parent.width
      spacing: Style.space(6)
      visible: root.suggestion !== null

      SectionLabel { text: "SUGGESTED" }

      Row {
        width: parent.width
        spacing: Style.space(8)

        Text {
          anchors.verticalCenter: parent.verticalCenter
          text: root.suggestion
            ? String(root.suggestion.icon || "✦") + "  " + root.suggestion.name
              + "  " + root.suggestion.confidence + "%"
            : ""
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
        }
      }

      Row {
        width: parent.width
        spacing: Style.space(8)

        Button {
          text: "Switch"
          foreground: root.foreground
          fontFamily: root.fontFamily
          fontSize: Style.font.bodySmall
          bordered: true
          tooltipText: "Activate once (s)"
          onClicked: root.answer("switch")
        }
        Button {
          text: "Ignore"
          foreground: root.foreground
          fontFamily: root.fontFamily
          fontSize: Style.font.bodySmall
          bordered: true
          tooltipText: "Not now (i)"
          onClicked: root.answer("ignore")
        }
        Button {
          text: "Always"
          foreground: root.foreground
          fontFamily: root.fontFamily
          fontSize: Style.font.bodySmall
          bordered: true
          tooltipText: "Activate now and automatically in future (a)"
          onClicked: root.answer("always")
        }
      }

      PanelSeparator { foreground: root.foreground }
    }

    PanelHero {
      width: parent.width
      title: root.active ? root.active.name : "No context"
      meta: root.active
        ? (root.active.confidence + "%" + (root.lockedId ? "  ·  locked" : "")
           + (root.active.manual ? "  ·  manual" : ""))
        : root.stateText()
      foreground: root.foreground
      fontFamily: root.fontFamily
      iconComponent: Component {
        Text {
          text: root.glyph
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.display
        }
      }
      trailingControl: Component {
        PanelActionButton {
          iconText: root.lockedId ? "󰌾" : "󰌿"
          tooltipText: root.lockedId ? "Unlock context" : "Lock current context"
          foreground: root.lockedId ? root.urgent : root.foreground
          visible: root.active !== null
          onClicked: root.toggleLock()
        }
      }
    }

    ConfidenceBar {
      width: parent.width
      value: root.active ? root.active.confidence : (root.results.length > 0 ? root.results[0].confidence : 0)
      tint: root.active ? root.foreground : root.dim
    }

    // Music a context started stays visible and stoppable from here, so it can
    // never become audio the user cannot trace back to something.
    Row {
      width: parent.width
      spacing: Style.space(8)
      visible: root.service !== null && root.service.mediaPlaying

      Text {
        anchors.verticalCenter: parent.verticalCenter
        text: "♪"
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
      }
      Text {
        anchors.verticalCenter: parent.verticalCenter
        width: parent.width - Style.space(90)
        text: root.service ? root.service.mediaLabel : ""
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        elide: Text.ElideRight
      }
      Button {
        text: "Stop"
        foreground: root.foreground
        fontFamily: root.fontFamily
        fontSize: Style.font.caption
        bordered: true
        onClicked: if (root.service) root.service.stopMedia()
      }
    }

    PanelSeparator { foreground: root.foreground }

    Column {
      width: parent.width
      spacing: Style.space(6)
      visible: root.detectedList.length > 0

      SectionLabel { text: "DETECTED" }

      Repeater {
        model: root.detectedList
        Row {
          required property var modelData
          width: parent.width
          spacing: Style.space(8)

          Text {
            text: "✓"
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            opacity: 0.7
          }
          Text {
            width: parent.width - Style.space(60)
            text: modelData.label
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            elide: Text.ElideRight
          }
          Text {
            text: "+" + modelData.score
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }
        }
      }
    }

    Column {
      width: parent.width
      spacing: Style.space(6)
      visible: root.otherContexts.length > 0

      SectionLabel { text: "OTHER CONTEXTS" }

      Repeater {
        model: root.otherContexts
        ContextRow {
          required property var modelData
          required property int index
          width: parent.width
          entry: modelData
          rowIndex: index
        }
      }
    }

    PanelSeparator { foreground: root.foreground }

    Row {
      width: parent.width
      spacing: Style.space(8)

      Button {
        text: "Switch"
        foreground: root.foreground
        fontFamily: root.fontFamily
        fontSize: Style.font.bodySmall
        bordered: true
        tooltipText: "Open the context switcher"
        onClicked: {
          root.close()
          root.bar.run("omarchy-shell shell toggle omarchy-context.engine")
        }
      }
      Button {
        text: "History"
        foreground: root.foreground
        fontFamily: root.fontFamily
        fontSize: Style.font.bodySmall
        bordered: true
        onClicked: root.view = "history"
      }
      Button {
        text: "Settings"
        foreground: root.foreground
        fontFamily: root.fontFamily
        fontSize: Style.font.bodySmall
        bordered: true
        onClicked: root.view = "settings"
      }
      Button {
        text: "Auto"
        foreground: root.foreground
        fontFamily: root.fontFamily
        fontSize: Style.font.bodySmall
        bordered: true
        visible: root.active !== null || root.lockedId !== ""
        tooltipText: "Drop the current context and return to automatic detection"
        onClicked: { if (root.service) root.service.resumeAutomatic(); root.close() }
      }
    }
  }

  component ContextRow: CursorSurface {
    id: contextRow
    property var entry: null
    property int rowIndex: 0

    hasCursor: root.cursorActive && root.cursorIndex === rowIndex
    foreground: root.foreground
    implicitHeight: rowContent.implicitHeight + Style.spacing.rowPaddingX

    Row {
      id: rowContent
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(8)
      anchors.rightMargin: Style.space(8)
      spacing: Style.space(8)

      Text {
        anchors.verticalCenter: parent.verticalCenter
        text: contextRow.entry ? String(contextRow.entry.icon || "•") : "•"
        font.family: root.fontFamily
        font.pixelSize: Style.font.body
      }
      Text {
        anchors.verticalCenter: parent.verticalCenter
        width: rowContent.width - Style.space(90)
        text: contextRow.entry ? contextRow.entry.name : ""
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
        elide: Text.ElideRight
      }
      Text {
        anchors.verticalCenter: parent.verticalCenter
        text: contextRow.entry ? contextRow.entry.confidence + "%" : ""
        color: contextRow.entry && contextRow.entry.confidence >= 70 ? root.foreground : root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
      }
    }

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onEntered: { root.cursorActive = true; root.cursorIndex = contextRow.rowIndex }
      onClicked: root.switchTo(contextRow.entry.id)
    }
  }

  // ------------------------------------------------------- suggestion card

  component SuggestionView: Column {
    width: parent ? parent.width : 0
    spacing: Style.space(12)

    PanelHero {
      width: parent.width
      title: root.suggestion ? root.suggestion.name + " detected" : ""
      meta: root.suggestion ? root.suggestion.confidence + "% confidence" : ""
      foreground: root.foreground
      fontFamily: root.fontFamily
      iconComponent: Component {
        Text {
          text: root.suggestion ? String(root.suggestion.icon || "✦") : "✦"
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.display
        }
      }
    }

    BodyText {
      width: parent.width
      color: root.foreground
      text: {
        if (!root.suggestion) return ""
        var labels = []
        for (var i = 0; i < root.suggestion.matched.length && i < 4; i++)
          labels.push(root.suggestion.matched[i].label)
        return labels.join(" + ") + " found."
      }
    }

    Column {
      width: parent.width
      spacing: Style.space(4)
      visible: root.suggestion && root.suggestion.alternatives.length > 1

      Repeater {
        model: root.suggestion ? root.suggestion.alternatives.slice(0, 3) : []
        Row {
          required property var modelData
          width: parent.width
          spacing: Style.space(8)
          Text {
            text: String(modelData.icon || "•") + " " + modelData.name
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }
          Text {
            text: modelData.confidence + "%"
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }
        }
      }
    }

    PanelSeparator { foreground: root.foreground }

    BodyText {
      width: parent.width
      text: "Switch to " + (root.suggestion ? root.suggestion.name : "") + "?"
      color: root.foreground
    }

    Row {
      width: parent.width
      spacing: Style.space(8)

      Button {
        text: "Switch"
        foreground: root.foreground
        fontFamily: root.fontFamily
        fontSize: Style.font.bodySmall
        bordered: true
        tooltipText: "Activate once (s)"
        onClicked: root.answer("switch")
      }
      Button {
        text: "Ignore"
        foreground: root.foreground
        fontFamily: root.fontFamily
        fontSize: Style.font.bodySmall
        bordered: true
        tooltipText: "Do nothing, and stay quiet about it for a while (i)"
        onClicked: root.answer("ignore")
      }
      Button {
        text: "Always"
        foreground: root.foreground
        fontFamily: root.fontFamily
        fontSize: Style.font.bodySmall
        bordered: true
        tooltipText: "Activate now and automatically in future (a)"
        onClicked: root.answer("always")
      }
    }
  }

  // ------------------------------------------------------------- history

  component HistoryView: Column {
    width: parent ? parent.width : 0
    spacing: Style.space(10)

    Row {
      width: parent.width
      spacing: Style.space(8)
      SectionLabel { text: "CONTEXT HISTORY" }
    }

    BodyText {
      width: parent.width
      visible: !root.service || root.service.history.length === 0
      text: root.setting("history", true) === true
        ? "Nothing recorded yet."
        : "History is off. Only a context name and a timestamp would be stored."
    }

    Column {
      width: parent.width
      spacing: Style.space(2)

      Repeater {
        model: root.service ? root.service.history.slice(0, 20) : []
        Row {
          required property var modelData
          width: parent.width
          spacing: Style.space(10)

          Text {
            text: "●"
            color: root.foreground
            opacity: 0.5
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }
          Text {
            text: root.relativeTime(modelData.at)
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }
          Text {
            text: String(modelData.icon || "") + " " + modelData.name
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
          }
          Text {
            text: modelData.manual ? "manual" : modelData.confidence + "%"
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }
        }
      }
    }

    PanelSeparator { foreground: root.foreground }

    Row {
      spacing: Style.space(8)
      Button {
        text: "Back"
        foreground: root.foreground
        fontFamily: root.fontFamily
        fontSize: Style.font.bodySmall
        bordered: true
        onClicked: root.view = "context"
      }
      Button {
        text: "Clear history"
        foreground: root.urgent
        fontFamily: root.fontFamily
        fontSize: Style.font.bodySmall
        bordered: true
        onClicked: if (root.service) root.service.clearHistory()
      }
    }
  }

  // ------------------------------------------------------------- settings

  component SettingsView: Column {
    width: parent ? parent.width : 0
    spacing: Style.space(10)

    SectionLabel { text: "GENERAL" }
    SettingToggle { key: "detection"; label: "Enable context detection" }
    SettingToggle { key: "showIndicator"; label: "Show context indicator" }
    SettingToggle { key: "showLabel"; label: "Show context name in the bar" }
    SettingToggle { key: "suggestions"; label: "Suggest before switching" }
    SettingToggle { key: "notifications"; label: "Notify on context change" }

    SectionLabel { text: "DETECTION" }
    SettingToggle { key: "detectProcesses"; label: "Processes" }
    SettingToggle { key: "detectWindows"; label: "Windows" }
    SettingToggle { key: "detectProjects"; label: "Projects" }
    SettingToggle { key: "detectAudio"; label: "Audio and microphone" }
    SettingToggle { key: "detectTime"; label: "Time of day" }

    SectionLabel { text: "AUTOMATION" }
    SettingToggle { key: "autoWorkspace"; label: "Switch workspaces automatically"; fallback: false }
    SettingToggle { key: "autoLaunch"; label: "Launch configured apps automatically"; fallback: false }
    SettingToggle { key: "autoAudio"; label: "Change volume automatically"; fallback: false }
    SettingToggle { key: "autoMedia"; label: "Play a context's music automatically"; fallback: false }
    SettingToggle { key: "autoNotifications"; label: "Change Do Not Disturb automatically"; fallback: false }

    SectionLabel { text: "LEARNING" }
    SettingToggle { key: "learnAccepted"; label: "Learn from accepted suggestions" }

    SectionLabel { text: "PRIVACY" }
    SettingToggle { key: "history"; label: "Store context history" }
    BodyText {
      width: parent.width
      text: "Local-only. Detection reads process names, window titles, listening ports and audio activity on this machine. Nothing is uploaded, and no keystrokes, screenshots, audio, browser history or file contents are ever read."
    }

    PanelSeparator { foreground: root.foreground }

    Row {
      spacing: Style.space(8)
      Button {
        text: "Back"
        foreground: root.foreground
        fontFamily: root.fontFamily
        fontSize: Style.font.bodySmall
        bordered: true
        onClicked: root.view = "context"
      }
      Button {
        text: "Edit contexts"
        foreground: root.foreground
        fontFamily: root.fontFamily
        fontSize: Style.font.bodySmall
        bordered: true
        tooltipText: "Open contexts.json in your editor"
        onClicked: {
          root.close()
          root.bar.run("omarchy-launch-config-editor " + root.service.contextsPath)
        }
      }
      Button {
        text: "Reset learning"
        foreground: root.urgent
        fontFamily: root.fontFamily
        fontSize: Style.font.bodySmall
        bordered: true
        onClicked: if (root.service) { root.service.engine.resetLearning(); root.service.persistState(); root.service.publish() }
      }
    }
  }

  component SettingToggle: Item {
    id: toggleRow
    property string key: ""
    property string label: ""
    property bool fallback: true
    readonly property bool value: root.setting(key, fallback) === true

    width: parent ? parent.width : 0
    implicitHeight: Math.max(toggleLabel.implicitHeight, toggleSwitch.implicitHeight) + Style.space(4)

    Text {
      id: toggleLabel
      anchors.left: parent.left
      anchors.verticalCenter: parent.verticalCenter
      width: parent.width - toggleSwitch.width - Style.space(12)
      text: toggleRow.label
      color: root.foreground
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
      elide: Text.ElideRight
    }

    ToggleSwitch {
      id: toggleSwitch
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      checked: toggleRow.value
      foreground: root.foreground
      onToggled: root.setSetting(toggleRow.key, !toggleRow.value)
    }
  }
}
