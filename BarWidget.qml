import QtQuick
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Grok Build status icon for the Omarchy bar.
//
//   click        open Grok Build in the default Omarchy terminal
//                (installs it first, in a floating terminal, if it is missing)
//   right-click  manager: install/update, sign in, keybinding, menu entries
//   middle-click refresh now
//
// All work happens in bin/omarchy-grok-build; this file only draws the icon and
// runs that script. The icon dims while Grok Build is not installed and takes the
// bar's accent colour while an update is available.
BarWidget {
  id: root
  moduleName: "puna1.grok-build"

  readonly property string pluginDir: decodeURIComponent(Qt.resolvedUrl(".").toString().replace(/^file:\/\//, "").replace(/\/$/, ""))
  readonly property string launcher: pluginDir + "/bin/omarchy-grok-build"

  readonly property bool showVersion: setting("showVersion", false) === true
  readonly property bool checkForUpdates: setting("checkForUpdates", true) !== false
  readonly property int checkIntervalHours: Math.max(1, Math.min(72, Number(setting("checkIntervalHours", 6)) || 6))

  property bool installed: false
  property string version: ""
  property string latest: ""
  property string source: "none"
  property bool updateAvailable: false
  property bool signedIn: false
  property bool loaded: false

  // A vertical bar has no room for a figure beside the glyph; the tooltip carries it.
  readonly property string labelText: (!root.vertical && root.showVersion && root.installed && root.version !== "") ? root.version : ""

  readonly property string tooltipString: {
    if (!root.loaded) return "Grok Build"
    if (!root.installed) return "Grok Build is not installed\nClick: install   Right-click: manage"
    var lines = ["Grok Build " + root.version]
    if (root.updateAvailable) {
      lines.push(root.source === "managed" ? "Update available: " + root.latest : "Update available: " + root.latest + " (via your package manager)")
    }
    if (!root.signedIn) lines.push("Not signed in yet")
    lines.push("Click: open   Right-click: manage   Middle-click: refresh")
    return lines.join("\n")
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  function refresh() {
    if (!statusProc.running) statusProc.running = true
  }

  function apply(raw) {
    var data
    try {
      data = JSON.parse(String(raw || "").trim())
    } catch (e) {
      return
    }
    root.installed = data.installed === true
    root.version = data.version ? String(data.version) : ""
    root.latest = data.latest ? String(data.latest) : ""
    root.source = data.source ? String(data.source) : "none"
    root.updateAvailable = data.updateAvailable === true
    root.signedIn = data.signedIn === true
    root.loaded = true
  }

  function openGrok() {
    if (root.bar) root.bar.run("'" + root.launcher + "' open")
  }

  function manage() {
    if (root.bar) root.bar.run("omarchy-launch-floating-terminal-with-presentation '" + root.launcher + "' menu")
  }

  Process {
    id: statusProc
    command: [root.launcher, "status", "--json", root.checkForUpdates ? "--check" : "--no-check"]
    environment: ({ "GROK_BUILD_CHECK_HOURS": String(root.checkIntervalHours) })
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.apply(text)
    }
  }

  // Local state is cheap to read (the script caches the version and the release check),
  // so a short timer keeps the icon honest after an install or update in a terminal.
  Timer {
    interval: 120000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: root.refresh()
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "\uDB81\uDEA9"
    labelText: root.labelText
    active: root.updateAvailable
    dimmed: root.loaded && !root.installed
    slotSize: Style.bar.statusSlot
    tooltipText: root.tooltipString

    onPressed: function(b) {
      if (b === Qt.RightButton) root.manage()
      else if (b === Qt.MiddleButton) root.refresh()
      else root.openGrok()
    }
  }
}
