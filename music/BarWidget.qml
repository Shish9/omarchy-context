import QtQuick
import Quickshell.Services.Mpris
import qs.Ui
import qs.Commons

// Omarchy Context — the music bar.
//
// A plugin of its own rather than another row in the context panel, because
// Omarchy gives each plugin id exactly one bar widget, and a now-playing
// readout wants what the context indicator does not: its own place in the bar,
// its own section, and its own off switch.
//
// It owns no playback state whatsoever. Two sources meet here and neither of
// them is this file:
//
//   the engine   what it decided to play, and the only way to stop it
//                (mediaPlaying, mediaSource, mediaSources, mediaStartedAt)
//   MPRIS        what is actually coming out of the speakers right now
//                (track title, artist, pause, volume)
//
// The engine is the one that is always there; MPRIS is a bonus that arrives
// only when mpv-mpris is loaded. Everything below degrades to the engine's own
// view when it is not, which is why the widget never blanks out.
//
// Local-first like the rest of the plugin: the title arrives over D-Bus from a
// player this desktop already started, and the cover art a stream advertises is
// deliberately never fetched.
BarWidget {
  id: root
  moduleName: "omarchy-context.music"

  // --------------------------------------------------------------- the engine

  readonly property var contextService: bar && bar.shell
    && typeof bar.shell.firstPartyServiceFor === "function"
    ? bar.shell.firstPartyServiceFor("omarchy-context.engine") : null

  readonly property bool enginePlaying: contextService ? contextService.mediaPlaying === true : false
  readonly property string engineSource: contextService ? String(contextService.mediaSource || "") : ""
  readonly property string engineLabel: contextService ? String(contextService.mediaLabel || "") : ""
  readonly property var engineSources: contextService && contextService.mediaSources ? contextService.mediaSources : []
  // The source as mpv received it: "~/Music/lofi" expanded to a real path. The
  // raw form is what the engine stores and what the SOURCES list shows; this is
  // the only form a player will ever report back.
  readonly property string engineSourcePath: contextService ? String(contextService.mediaSourcePath || "") : ""
  readonly property bool engineIsPlaylist: contextService ? contextService.mediaIsPlaylist === true : false
  readonly property int engineIndex: contextService ? Number(contextService.mediaIndex || 0) : 0
  readonly property real engineStartedAt: contextService ? Number(contextService.mediaStartedAt || 0) : 0
  readonly property var engineContext: contextService && contextService.snapshot
    ? contextService.snapshot.active : null

  // --------------------------------------------------------------- the player

  readonly property var players: Mpris.players ? Mpris.players.values : []
  readonly property var player: pickPlayer()

  function sourceUrlOf(candidate) {
    if (!candidate || !candidate.metadata) return ""
    var url = candidate.metadata["xesam:url"]
    return url === undefined || url === null ? "" : String(url)
  }

  // Does this url name the thing the engine put on? A url source is reported
  // back verbatim, but a local one is not: the engine stores "~/Music/lofi"
  // while mpv reports "file:///home/you/Music/lofi/track.mp3". Comparing only
  // the raw form meant every local source failed to match and fell through to
  // the fallback below.
  function urlMatchesSource(url) {
    if (url === "") return false
    if (engineSource !== "" && url === engineSource) return true
    if (engineSourcePath === "") return false
    // Players percent-encode file urls, and the paths that need decoding are
    // exactly the ones with spaces: "~/Music/Lo Fi Beats" comes back as
    // "Lo%20Fi%20Beats" and would never match the path we handed over.
    var decoded = url
    try { decoded = decodeURIComponent(url) } catch (e) { decoded = url }
    var prefix = "file://" + engineSourcePath
    // A folder matches any file inside it, since that is what mpv is playing.
    return decoded === prefix || decoded.indexOf(prefix + "/") === 0
  }

  // Music can start while the user already has three other players open, so the
  // player showing *our* stream is matched on the source the engine handed to
  // mpv. The fallback covers a player that publishes no url at all -- but only
  // when there is exactly one mpv on the bus. With two and neither claiming our
  // source, either choice is a guess, and guessing wrong puts a Stop button and
  // a volume slider under someone else's music: the user's own mpv, playing
  // their own film. Showing nothing is the honest answer there.
  function pickPlayer() {
    if (!enginePlaying) return null
    var mpvs = []
    for (var i = 0; i < players.length; i++) {
      var candidate = players[i]
      if (!candidate) continue
      if (urlMatchesSource(sourceUrlOf(candidate))) return candidate
      var name = String(candidate.dbusName || candidate.desktopEntry || candidate.identity || "").toLowerCase()
      if (name.indexOf("mpv") !== -1) mpvs.push(candidate)
    }
    return mpvs.length === 1 ? mpvs[0] : null
  }

  readonly property string trackTitle: player ? String(player.trackTitle || "") : ""
  readonly property string trackArtist: player ? String(player.trackArtist || "") : ""
  readonly property bool paused: player !== null && player.isPlaying === false
  readonly property bool canPause: player !== null
    && (player.canTogglePlaying === true || player.canPause === true)
  readonly property bool canVolume: player !== null
    && player.volumeSupported === true && player.canControl === true

  // For the first seconds of a stream -- while yt-dlp is still resolving it --
  // mpv publishes the tail of the url as the title, so the bar would read
  // "watch?v=4xDzrJKXOOY" until the real one arrives.
  //
  // The echo is always the *end* of the url, and testing for that rather than
  // for any substring matters: somafm's groovesalad stream really does publish
  // titles containing "groovesalad", and a plain indexOf threw every one of
  // them away in favour of the bare host.
  readonly property bool titleIsPlaceholder: trackTitle !== "" && engineSource !== ""
    && engineSource.slice(-trackTitle.length) === trackTitle

  // A stream that has not published metadata yet -- and one whose player never
  // will -- still has a host, and a host is a better answer than an echo of the
  // url. Derived here rather than taken from the engine's own label so that it
  // always agrees with the sources list further down.
  readonly property string title: trackTitle !== "" && !titleIsPlaceholder ? trackTitle
    : (engineSource !== "" ? hostOf(engineSource) : engineLabel)
  readonly property bool showArtist: setting("showArtist", true) === true && trackArtist !== ""
  readonly property string barText: showArtist ? title + "  ·  " + trackArtist : title

  readonly property color foreground: bar ? bar.barForeground : Color.foreground
  readonly property color dim: Qt.darker(foreground, 1.5)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  readonly property bool showTitle: setting("showTitle", true) === true && !vertical && barText !== ""
  readonly property bool meterOn: setting("levelMeter", true) === true && !paused

  property bool popupOpen: false
  // The bar host closes open popups on its own terms; this is the hook it uses.
  function close() { popupOpen = false }

  // Nothing to say when nothing is playing. The widget takes no space at all
  // rather than leaving a gap, because a bar full of empty slots is the thing
  // status bars get wrong most often.
  visible: enginePlaying
  implicitWidth: !enginePlaying ? 0 : (vertical ? barSize : content.implicitWidth + Style.space(14))
  implicitHeight: vertical ? (enginePlaying ? content.implicitHeight + Style.space(14) : 0) : barSize

  onEnginePlayingChanged: if (!enginePlaying) popupOpen = false

  // --------------------------------------------------------------- bar content

  // Above the click-catcher below, and it has to be said here rather than on
  // the skip button: z sorts an item against its own siblings, so a z on the
  // button only orders it within this Row. The catcher is a sibling of the Row
  // and is declared after it, which without this would leave it covering the
  // skip button entirely -- clicking the arrow would open the popup, and it
  // would never even light up on hover. Everything else in here ignores the
  // mouse, so those clicks still fall through to the catcher.
  Row {
    id: content
    z: 1
    anchors.centerIn: parent
    spacing: Style.space(7)

    LevelMeter {
      id: meter
      anchors.verticalCenter: parent.verticalCenter
      tint: root.paused ? root.dim : root.foreground
      active: root.meterOn
      maxHeight: Math.max(Style.space(10), Math.round(Style.font.body * 0.95))
    }

    // Clipped rather than elided when it scrolls: a title that runs off the
    // edge and comes back reads as a radio, where an ellipsis just reads as
    // missing information.
    Item {
      id: titleClip
      anchors.verticalCenter: parent.verticalCenter
      visible: root.showTitle
      width: visible ? Math.min(Style.space(root.setting("maxTitleWidth", 180)), titleText.implicitWidth) : 0
      height: titleText.implicitHeight
      clip: true

      Text {
        id: titleText
        text: root.barText
        color: root.paused ? root.dim : root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.body
        renderType: Text.NativeRendering
        anchors.verticalCenter: parent.verticalCenter

        readonly property bool overflows: implicitWidth > titleClip.width

        // Paused music is not going anywhere, and neither should its title.
        NumberAnimation on x {
          running: titleText.overflows && !root.popupOpen && !root.paused && titleClip.visible
          loops: Animation.Infinite
          duration: Math.max(6000, titleText.implicitWidth * 25)
          from: titleClip.width
          to: -titleText.implicitWidth
          easing.type: Easing.Linear
        }

        // Without this the title sits wherever the animation last left it when
        // the track changes to one that fits.
        onOverflowsChanged: if (!overflows) x = 0
        Component.onCompleted: if (!overflows) x = 0
      }
    }

    // Skipping is worth a click of its own rather than a trip through the
    // panel: it is the one thing a listener wants the instant they decide they
    // do not like what is playing. Hidden when there is nothing to skip to, so
    // it never offers something that would do nothing.
    Text {
      id: skipButton
      anchors.verticalCenter: parent.verticalCenter
      visible: root.canSkip && root.setting("showSkip", true) === true && !root.vertical
      text: "󰒭"
      color: skipHover.containsMouse ? root.foreground : root.dim
      font.family: root.fontFamily
      font.pixelSize: Style.font.body

      Behavior on color { ColorAnimation { duration: 140 } }

      MouseArea {
        id: skipHover
        anchors.fill: parent
        anchors.margins: -Style.space(3)
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: root.skip()
        onEntered: if (root.bar) root.bar.showTooltip(root, root.canSkipTrack
          ? "Next track" : "Next source")
        onExited: if (root.bar) root.bar.hideTooltip(root)
      }
    }
  }

  MouseArea {
    anchors.fill: parent
    hoverEnabled: true
    cursorShape: Qt.PointingHandCursor
    acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton

    onClicked: function (mouse) {
      if (mouse.button === Qt.MiddleButton) root.togglePause()
      else if (mouse.button === Qt.RightButton) root.stop()
      else root.popupOpen = !root.popupOpen
    }

    onWheel: function (wheel) {
      if (root.setting("wheelVolume", true) !== true) return
      root.nudgeVolume(wheel.angleDelta.y > 0 ? 0.05 : -0.05)
    }

    onEntered: if (root.bar) root.bar.showTooltip(root, root.tooltipText)
    onExited: if (root.bar) root.bar.hideTooltip(root)
  }

  readonly property string tooltipText: {
    var lines = root.title
    if (root.trackArtist !== "") lines += " — " + root.trackArtist
    if (root.engineContext) lines += "\n" + String(root.engineContext.icon || "") + " "
      + String(root.engineContext.name || "")
    return lines + (root.paused ? "\npaused" : "")
  }

  // ------------------------------------------------------------------ actions

  // Two different "next" exist here, and which one is real depends on what is
  // playing. A folder of local music is an actual playlist, so mpv can advance
  // inside it; a live stream is one endless track, where the only meaningful
  // next is the next source the context was given.
  //
  // The engine decides which, because MPRIS cannot be trusted to. Every source
  // is its own mpv holding a one-entry playlist, and --loop-playlist=inf makes
  // mpv advertise CanGoNext for it regardless -- so taking canGoNext at face
  // value made skip restart the very stream the listener was escaping, while
  // the tooltip promised "Next track".
  readonly property bool canSkipTrack: player !== null && player.canGoNext === true
    && engineIsPlaylist
  readonly property bool canSkipSource: engineSources.length > 1
  readonly property bool canSkip: canSkipTrack || canSkipSource

  function skip() {
    if (canSkipTrack) {
      player.next()
      return
    }
    if (contextService && typeof contextService.nextMediaSource === "function")
      contextService.nextMediaSource()
  }

  function togglePause() {
    if (!player) return
    if (player.canTogglePlaying === true) player.togglePlaying()
    else if (player.isPlaying && player.canPause === true) player.pause()
    else if (!player.isPlaying && player.canPlay === true) player.play()
  }

  // Stop is the engine's, not the player's: killing mpv behind the engine's
  // back would leave it believing it still has music playing.
  function stop() {
    if (contextService) contextService.stopMedia()
    popupOpen = false
  }

  function nudgeVolume(delta) {
    if (!canVolume) return
    player.volume = Math.max(0, Math.min(1, player.volume + delta))
  }

  function hostOf(source) {
    var raw = String(source || "")
    var match = raw.match(/^[a-z][a-z0-9+.-]*:\/\/([^\/?#]+)/i)
    if (match) return match[1]
    var segments = raw.split("/")
    return segments[segments.length - 1] || raw
  }

  // Everything after the last separator: a stream id, or the station name in a
  // direct stream url. Short enough for a list, specific enough to identify.
  function sourceTail(source) {
    var parts = String(source || "").split(/[\/=]/)
    return parts[parts.length - 1] || ""
  }

  // A failover chain usually shares a host -- three of these streams are the
  // same station's -- and "www.youtube.com" three times over tells the user
  // nothing about which one is live. The tail is only worth its space then.
  function sourceLabel(source, index) {
    var host = hostOf(source)
    for (var i = 0; i < engineSources.length; i++) {
      if (i === index || hostOf(engineSources[i]) !== host) continue
      var tail = sourceTail(source)
      return tail === "" ? host : host + "  ·  " + tail
    }
    return host
  }

  function clockText(ms) {
    var total = Math.max(0, Math.floor(Number(ms) / 1000))
    var hours = Math.floor(total / 3600)
    var minutes = Math.floor((total % 3600) / 60)
    var seconds = total % 60
    var mm = hours > 0 && minutes < 10 ? "0" + minutes : String(minutes)
    return (hours > 0 ? hours + ":" : "") + mm + ":" + (seconds < 10 ? "0" + seconds : String(seconds))
  }

  // Only ticks while someone is looking at it.
  property real nowMs: Date.now()
  Timer {
    running: root.popupOpen && root.enginePlaying
    interval: 1000
    repeat: true
    triggeredOnStart: true
    onTriggered: root.nowMs = Date.now()
  }

  // -------------------------------------------------------------------- popup

  PopupCard {
    id: popup
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen && root.enginePlaying
    contentWidth: popup.fittedContentWidth(Style.space(320))
    contentHeight: popup.fittedContentHeight(card.implicitHeight)

    Column {
      id: card
      anchors.fill: parent
      spacing: Style.space(12)

      Row {
        width: parent.width
        spacing: Style.space(12)

        Record {
          id: record
          size: Style.space(58)
          spinning: !root.paused
          tint: root.foreground
        }

        Column {
          width: parent.width - record.width - Style.space(12)
          spacing: Style.space(3)
          anchors.verticalCenter: parent.verticalCenter

          Text {
            width: parent.width
            text: root.title
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.subtitle
            elide: Text.ElideRight
            maximumLineCount: 2
            wrapMode: Text.WordWrap
          }

          Text {
            width: parent.width
            visible: root.trackArtist !== ""
            text: root.trackArtist
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            elide: Text.ElideRight
          }

          // Which context put this on, and how long ago. The first half is the
          // whole point of the plugin: music that appears out of nowhere is
          // unsettling, music you can trace back to a decision is not.
          Text {
            width: parent.width
            text: (root.engineContext
                    ? String(root.engineContext.icon || "") + " " + String(root.engineContext.name || "")
                    : "no context")
                  + "  ·  " + root.clockText(root.nowMs - root.engineStartedAt)
                  + (root.paused ? "  ·  paused" : "")
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            elide: Text.ElideRight
          }
        }
      }

      PanelSeparator { foreground: root.foreground }

      // Volume rides on MPRIS, so the slider moves when the user changes the
      // same volume from the media keys or Omarchy's own media widget.
      Row {
        width: parent.width
        spacing: Style.space(10)
        visible: root.canVolume

        Text {
          anchors.verticalCenter: parent.verticalCenter
          text: root.player && root.player.volume > 0.5 ? "󰕾" : (root.player && root.player.volume > 0 ? "󰕿" : "󰝟")
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
        }

        PanelSlider {
          id: volume
          anchors.verticalCenter: parent.verticalCenter
          width: parent.width - Style.space(66)
          bar: root.bar
          minimum: 0
          maximum: 1
          step: 0.05
          value: root.player ? root.player.volume : 0
          onMoved: function (next) { if (root.player) root.player.volume = next }
        }

        Text {
          anchors.verticalCenter: parent.verticalCenter
          width: Style.space(30)
          horizontalAlignment: Text.AlignRight
          text: Math.round((root.player ? root.player.volume : 0) * 100) + "%"
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }
      }

      // The failover chain, shown only when there is one. Live streams rot, and
      // when the engine walks down the list the user should be able to see that
      // it did rather than wonder why the music is not the one they configured.
      Column {
        width: parent.width
        spacing: Style.space(4)
        visible: root.engineSources.length > 1

        PanelSectionHeader {
          text: "SOURCES"
          foreground: root.foreground
          fontFamily: root.fontFamily
        }

        Repeater {
          model: root.engineSources

          Row {
            id: sourceRow
            required property int index
            required property var modelData
            width: parent.width
            spacing: Style.space(8)

            readonly property bool live: sourceRow.index === root.engineIndex

            Text {
              text: sourceRow.live ? "●" : "○"
              color: sourceRow.live ? root.foreground : root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }

            Text {
              width: sourceRow.width - Style.space(24)
              text: root.sourceLabel(sourceRow.modelData, sourceRow.index)
              color: sourceRow.live ? root.foreground : root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              elide: Text.ElideRight
            }
          }
        }
      }

      Row {
        width: parent.width
        spacing: Style.space(8)

        Button {
          visible: root.canPause
          text: root.paused ? "Play" : "Pause"
          iconText: root.paused ? "󰐊" : "󰏤"
          foreground: root.foreground
          fontFamily: root.fontFamily
          fontSize: Style.font.caption
          bordered: true
          onClicked: root.togglePause()
        }

        Button {
          visible: root.canSkip
          text: root.canSkipTrack ? "Next" : "Next source"
          iconText: "󰒭"
          foreground: root.foreground
          fontFamily: root.fontFamily
          fontSize: Style.font.caption
          bordered: true
          onClicked: root.skip()
        }

        Button {
          text: "Stop"
          iconText: "󰓛"
          foreground: root.foreground
          fontFamily: root.fontFamily
          fontSize: Style.font.caption
          bordered: true
          onClicked: root.stop()
        }
      }
    }
  }

  // ------------------------------------------------------------- the meter
  //
  // Four bars, each on its own clock. The periods share no common factor on
  // purpose: bars that fall back into step every few seconds stop reading as
  // music and start reading as a progress indicator.

  component LevelMeter: Item {
    id: eq

    property color tint: "white"
    property bool active: true
    property real maxHeight: Style.space(12)
    property real barWidth: Math.max(2, Style.space(3))
    property real gap: Math.max(1, Style.space(2))
    readonly property var periods: [530, 730, 610, 870]
    // A flat line rather than nothing while paused: the widget keeps its width,
    // so a pause does not shuffle the whole bar sideways.
    readonly property real floorLevel: 0.16

    implicitWidth: periods.length * barWidth + (periods.length - 1) * gap
    implicitHeight: maxHeight

    Row {
      anchors.fill: parent
      spacing: eq.gap

      Repeater {
        model: eq.periods

        Rectangle {
          required property var modelData
          anchors.bottom: parent.bottom
          width: eq.barWidth
          radius: width / 2
          color: eq.tint
          opacity: eq.active ? 1 : 0.55
          height: Math.max(1, eq.maxHeight * (eq.active ? level : eq.floorLevel))

          // Animated on its own property rather than on height, so the height
          // binding above survives the animation stopping.
          property real level: eq.floorLevel

          SequentialAnimation on level {
            running: eq.active
            loops: Animation.Infinite
            NumberAnimation { to: 1.0; duration: modelData; easing.type: Easing.InOutSine }
            NumberAnimation { to: 0.22; duration: Math.round(modelData * 0.85); easing.type: Easing.InOutSine }
          }

          Behavior on opacity { NumberAnimation { duration: 180 } }
        }
      }
    }
  }

  // ------------------------------------------------------------- the record
  //
  // Drawn rather than downloaded. A stream's cover art is a url this plugin has
  // promised not to fetch, and a turning record says "playing" more plainly
  // than a thumbnail would anyway.

  component Record: Item {
    id: disc

    property real size: Style.space(58)
    property bool spinning: true
    property color tint: Color.foreground

    implicitWidth: size
    implicitHeight: size

    Rectangle {
      id: platter
      anchors.fill: parent
      radius: width / 2
      color: Qt.rgba(disc.tint.r, disc.tint.g, disc.tint.b, 0.14)
      border.width: Math.max(1, Style.space(1))
      border.color: Qt.rgba(disc.tint.r, disc.tint.g, disc.tint.b, 0.45)

      // Grooves.
      Repeater {
        model: [0.76, 0.58]
        Rectangle {
          required property var modelData
          anchors.centerIn: parent
          width: platter.width * modelData
          height: width
          radius: width / 2
          color: "transparent"
          border.width: 1
          border.color: Qt.rgba(disc.tint.r, disc.tint.g, disc.tint.b, 0.30)
        }
      }

      // The label, and the one mark that makes the rotation visible at all.
      Rectangle {
        anchors.centerIn: parent
        width: platter.width * 0.34
        height: width
        radius: width / 2
        color: Qt.rgba(disc.tint.r, disc.tint.g, disc.tint.b, 0.62)

        Rectangle {
          anchors.horizontalCenter: parent.horizontalCenter
          anchors.top: parent.top
          anchors.topMargin: parent.height * 0.14
          width: Math.max(1, Style.space(1))
          height: parent.height * 0.3
          radius: width / 2
          color: Qt.rgba(disc.tint.r, disc.tint.g, disc.tint.b, 0.9)
        }
      }

      // The spindle stays put; only the record turns.
      Rectangle {
        anchors.centerIn: parent
        width: Math.max(2, Style.space(3))
        height: width
        radius: width / 2
        color: Color.popups.background
        z: 2
      }

      RotationAnimator on rotation {
        running: disc.spinning
        loops: Animation.Infinite
        from: 0
        to: 360
        duration: 7200
      }
    }
  }
}
