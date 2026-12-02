import QtQuick
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Grok Build on the Omarchy bar.
//
//   click        open Grok's agents view in the focused terminal's folder
//                (installs it first, in a floating terminal, if it is missing)
//   middle-click open the same agents view (cursor on + New Agent; the
//                dispatch box is focused only when no agents are open)
//                (dispatch_ui=form: the opt-in background-run form instead)
//   right-click  manager: resume, dispatched tasks, install/update, keybindings...
//
// Beside the icon: how many Grok agents are running, how many wait for you (!),
// and today's tokens. All of it comes from Grok's own files under ~/.grok, read
// locally every few seconds by lib/agents.py; nothing goes over the network.
// The icon dims while Grok Build is not installed and takes the bar's accent
// colour while an agent waits for you or an update is available.
// Strings live in i18n/ (Omarchy plugin guide: Translations + live language).
BarWidget {
  id: root
  moduleName: "dragonsbloodkush.grok-build"

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  readonly property string pluginDir: decodeURIComponent(Qt.resolvedUrl(".").toString().replace(/^file:\/\//, "").replace(/\/$/, ""))
  readonly property string launcher: pluginDir + "/bin/omarchy-grok-build"

  readonly property bool showVersion: setting("showVersion", false) === true
  readonly property bool checkForUpdates: setting("checkForUpdates", true) !== false
  readonly property int checkIntervalHours: Math.max(1, Math.min(72, Number(setting("checkIntervalHours", 6)) || 6))
  readonly property bool showAgents: setting("showAgents", true) !== false
  readonly property bool showTokens: setting("showTokens", true) !== false
  readonly property int agentPollSeconds: Math.max(3, Math.min(120, Number(setting("agentPollSeconds", 10)) || 10))

  property bool installed: false
  property string version: ""
  property string latest: ""
  property string source: "none"
  property bool updateAvailable: false
  property bool signedIn: false
  property bool loaded: false

  property int running: 0
  property int dispatched: 0
  property int waiting: 0
  property bool waitingTracked: false
  property real tokensToday: 0

  // Command output and files are untrusted (plugin guide: never feed markup
  // to a sink whose Text format the plugin cannot set, e.g. tooltipText).
  function plain(s) {
    return String(s || "").replace(/[<>&]/g, "")
  }

  function compact(n) {
    if (n >= 1e9) return (n / 1e9).toFixed(n >= 1e10 ? 0 : 1) + "B"
    if (n >= 1e6) return (n / 1e6).toFixed(n >= 1e7 ? 0 : 1) + "M"
    if (n >= 1e3) return (n / 1e3).toFixed(n >= 1e4 ? 0 : 1) + "k"
    return Commons.I18n.formatNumber(Math.round(n))
  }

  // A vertical bar has no room for figures beside the glyph; the tooltip carries them.
  readonly property string labelText: {
    if (root.vertical || !root.installed) return ""
    var parts = []
    if (root.showAgents && root.running > 0) parts.push(Commons.I18n.formatNumber(root.running))
    if (root.showAgents && root.waiting > 0) parts.push("!" + Commons.I18n.formatNumber(root.waiting))
    if (root.showTokens && root.tokensToday > 0) parts.push(root.compact(root.tokensToday))
    if (root.showVersion && root.version !== "") parts.push(root.plain(root.version))
    return parts.join(" · ")
  }

  readonly property string tooltipString: {
    if (!root.loaded) return strings.t("tooltip.loading")
    if (!root.installed) return strings.t("tooltip.notInstalled")
    let lines = [strings.t("tooltip.title").arg(root.plain(root.version))]
    if (root.running > 0) {
      let agents = strings.tn("tooltip.agentsRunning", root.running).arg(Commons.I18n.formatNumber(root.running))
      if (root.dispatched > 0)
        agents += strings.t("tooltip.agentsDispatched").arg(Commons.I18n.formatNumber(root.dispatched))
      lines.push(agents)
    } else {
      lines.push(strings.t("tooltip.noAgents"))
    }
    if (root.waiting > 0)
      lines.push(strings.tn("tooltip.waiting", root.waiting).arg(Commons.I18n.formatNumber(root.waiting)))
    else if (!root.waitingTracked)
      lines.push(strings.t("tooltip.waitingOff"))
    lines.push(strings.t("tooltip.tokensToday").arg(root.compact(root.tokensToday)))
    if (root.updateAvailable) {
      let ver = root.plain(root.latest)
      lines.push(root.source === "managed"
        ? strings.t("tooltip.updateManaged").arg(ver)
        : strings.t("tooltip.updatePackaged").arg(ver))
    }
    if (!root.signedIn) lines.push(strings.t("tooltip.notSignedIn"))
    lines.push(strings.t("tooltip.hints"))
    return lines.join("\n")
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  function refresh() {
    if (!statusProc.running) statusProc.running = true
    refreshAgents()
  }

  function refreshAgents() {
    if (!agentsProc.running) agentsProc.running = true
  }

  function applyAgents(raw) {
    var data
    try {
      data = JSON.parse(String(raw || "").trim())
    } catch (e) {
      return
    }
    root.running = Math.max(0, Number(data.running) || 0)
    root.dispatched = Math.max(0, Number(data.dispatched) || 0)
    root.waiting = Math.max(0, Number(data.waiting) || 0)
    root.waitingTracked = data.waitingTracked === true
    root.tokensToday = Math.max(0, Number(data.tokensToday) || 0)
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

  function dispatch() {
    if (root.bar) root.bar.run("'" + root.launcher + "' dispatch")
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

  // Running / waiting agents and today's tokens: local files only (stat + small JSON).
  Process {
    id: agentsProc
    command: ["python3", root.pluginDir + "/lib/agents.py", "status", "--json"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applyAgents(text)
    }
  }

  Timer {
    interval: root.agentPollSeconds * 1000
    running: root.installed && (root.showAgents || root.showTokens)
    repeat: true
    triggeredOnStart: true
    onTriggered: root.refreshAgents()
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
    // nf-md-robot U+F06A9 (Omarchy plugin guide: brace-escape for glyphs past U+FFFF)
    text: "\u{F06A9}"
    labelText: root.labelText
    active: root.updateAvailable || root.waiting > 0
    dimmed: root.loaded && !root.installed
    slotSize: Style.bar.statusSlot
    tooltipText: root.tooltipString

    onPressed: function(b) {
      if (b === Qt.RightButton) root.manage()
      else if (b === Qt.MiddleButton) root.dispatch()
      else root.openGrok()
    }
  }
}
