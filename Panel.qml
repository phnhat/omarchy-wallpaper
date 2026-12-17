import QtQuick
import QtQuick.Controls as QQC
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import qs.Ui

Item {
  id: root

  property var anchorItem: null
  property var host: null
  property var bar: null
  property bool opened: false

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  // ── Settings (inline keys on this widget's entry in shell.json) ──────
  // Wallhaven's own three categories, only to label the current wallpaper:
  // the filter is `tags` (any number of wallhaven tags), and searches cover
  // all three.
  readonly property var categoryKeys: ["general", "anime", "people"]
  readonly property var purityKeys: ["sfw", "sketchy", "nsfw"]
  readonly property var rangeKeys: ["1d", "3d", "1w", "1M", "3M", "6M", "1y"]
  // Slider stops for the rotation interval, in minutes (1 min … 24 h).
  readonly property var intervalSteps: [1, 2, 5, 10, 15, 20, 30, 45, 60, 90, 120, 180, 240, 360, 480, 720, 1080, 1440]

  function setting(name, fallback) {
    return host && typeof host.setting === "function" ? host.setting(name, fallback) : fallback
  }

  // `omarchy bar set` stores plain values as strings, so accept "true" and
  // JSON- or comma-encoded lists as well.
  function settingBool(name, fallback) {
    var v = setting(name, fallback)
    return v === true || v === "true"
  }

  function settingList(name, fallback, allowed) {
    var v = setting(name, fallback)
    if (typeof v === "string") {
      try { v = JSON.parse(v) } catch (e) { v = v.split(",") }
    }
    if (!Array.isArray(v)) v = fallback
    var out = []
    for (let i = 0; i < allowed.length; i++)
      if (v.indexOf(allowed[i]) >= 0) out.push(allowed[i])
    return out.length > 0 ? out : fallback
  }

  // Chosen tags as [{ id, name }]; empty means wallpapers from any tag.
  readonly property int maxTags: 50
  function settingTags() {
    var v = setting("tags", [])
    if (typeof v === "string") {
      try { v = JSON.parse(v) } catch (e) { v = [] }
    }
    if (!Array.isArray(v)) return []
    var out = [], seen = {}
    for (let i = 0; i < v.length && out.length < maxTags; i++) {
      let t = v[i]
      if (!t || typeof t !== "object") continue
      let id = Number(t.id)
      if (!Number.isInteger(id) || id <= 0 || id > 9999999999 || seen[id]) continue
      seen[id] = true
      let name = String(t.name || "").replace(/[\u0000-\u001f\u007f]/g, "").slice(0, 80)
      out.push({ id: id, name: name !== "" ? name : "#" + id })
    }
    return out
  }

  readonly property bool autoEnabled: settingBool("enabled", true)
  readonly property var tags: settingTags()
  readonly property var purity: settingList("purity", ["sfw"], purityKeys)
  readonly property string range: {
    var r = String(setting("range", "1M"))
    return rangeKeys.indexOf(r) >= 0 ? r : "1M"
  }
  readonly property int intervalMinutes: {
    var n = Math.round(Number(setting("intervalMinutes", 60)))
    return isFinite(n) ? Math.max(1, Math.min(1440, n)) : 60
  }
  readonly property var keepDaysOptions: [1, 3, 7, 14, 30]
  readonly property bool pauseWhenAway: settingBool("pauseWhenAway", true)
  readonly property int awaySeconds: 300
  readonly property int keepDays: {
    var n = Math.round(Number(setting("keepDays", 7)))
    return keepDaysOptions.indexOf(n) >= 0 ? n : 7
  }

  function bits(selected, keys) {
    var s = ""
    for (let i = 0; i < keys.length; i++) s += selected.indexOf(keys[i]) >= 0 ? "1" : "0"
    return s
  }

  function saveSetting(key, value) {
    var result = IpcRegistry.call("shell", "setBarWidget", ["edwin.wallhaven", key, JSON.stringify(value), "{}"])
    if (!result.ran || result.output !== "ok")
      root.errorText = strings.t("error.saveSetting").arg(result.ran ? result.output : "shell")
  }

  // Toggles one value of a multi-choice setting; the last one stays on.
  function toggleChoice(key, current, keys, value) {
    var next = []
    for (let i = 0; i < keys.length; i++) {
      let on = current.indexOf(keys[i]) >= 0
      if (keys[i] === value) on = !on
      if (on) next.push(keys[i])
    }
    if (next.length === 0) return
    saveSetting(key, next)
  }

  function hasTag(id) {
    for (let i = 0; i < tags.length; i++)
      if (tags[i].id === id) return true
    return false
  }

  // Adds a tag to the filter, or takes it out if it's already there.
  function toggleTag(tag) {
    var next = [], found = false
    for (let i = 0; i < tags.length; i++) {
      if (tags[i].id === tag.id) found = true
      else next.push({ id: tags[i].id, name: tags[i].name })
    }
    if (!found) {
      // The hint under Categories says so when it's full.
      if (next.length >= maxTags) return
      next.push({ id: tag.id, name: tag.name })
    }
    saveSetting("tags", next)
  }

  function commitInterval(index) {
    let minutes = intervalSteps[Math.max(0, Math.min(intervalSteps.length - 1, index))]
    if (minutes !== intervalMinutes) saveSetting("intervalMinutes", minutes)
  }

  function nearestStep(minutes) {
    var best = 0
    for (let i = 1; i < intervalSteps.length; i++)
      if (Math.abs(intervalSteps[i] - minutes) < Math.abs(intervalSteps[best] - minutes)) best = i
    return best
  }

  // ── Paths ────────────────────────────────────────────────────────────
  readonly property string helperPath: decodeURIComponent(String(Qt.resolvedUrl("wallhaven-fetch")).replace(/^file:\/\//, ""))
  readonly property string stateDir: (Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state")) + "/omarchy-wallhaven"
  readonly property string dataDir: (Quickshell.env("XDG_DATA_HOME") || (Quickshell.env("HOME") + "/.local/share")) + "/omarchy-wallhaven"

  // ── State ────────────────────────────────────────────────────────────
  property var current: null          // last wallpaper set by the helper
  property string errorText: ""
  property real lastFailMs: 0
  property real nowMs: Date.now()
  property bool hasKey: false
  readonly property bool busy: nextProc.running

  // When the wallpaper last changed. It only ever moves forward, so a stale
  // or unreadable current.json can't make a change look overdue and set off
  // a second one straight after the first.
  property real lastChangeMs: 0
  property bool stateLoaded: false
  function noteChange(ms) { if (ms > lastChangeMs) lastChangeMs = ms }
  onCurrentChanged: if (current) noteChange(current.time * 1000)
  readonly property real dueMs: lastChangeMs + intervalMinutes * 60000
  property bool offline: false
  readonly property real retryDelayMs: offline ? 60000 : Math.min(intervalMinutes, 5) * 60000

  // ── Presence ─────────────────────────────────────────────────────────
  // Changes only happen while someone is at the computer: never while the
  // session is locked (which also covers waking from suspend/hibernate,
  // since Omarchy locks before sleeping), and, unless turned off, not after
  // `awaySeconds` without input. Nothing runs at all while suspended.
  property bool locked: false

  // Asks whichever lock plugin is active (omarchy.lock or a clone of it).
  function refreshLocked() {
    var r = IpcRegistry.call("lock", "isLocked", [])
    root.locked = r.ran === true && r.output === "true"
  }

  IdleMonitor {
    id: idleMonitor
    enabled: root.pauseWhenAway
    timeout: root.awaySeconds
    respectInhibitors: true
  }

  readonly property bool away: pauseWhenAway && idleMonitor.isIdle

  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color muted: Util.alpha(foreground, 0.72)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  function formatInterval(minutes) {
    if (minutes < 60) return strings.tn("unit.minutes", minutes).arg(Commons.I18n.formatNumber(minutes))
    var h = Math.floor(minutes / 60)
    var m = minutes % 60
    if (m === 0) return strings.tn("unit.hours", h).arg(Commons.I18n.formatNumber(h))
    return strings.t("unit.hoursMinutes").arg(Commons.I18n.formatNumber(h)).arg(Commons.I18n.formatNumber(m))
  }

  readonly property string countdownText: {
    var left = dueMs - nowMs
    if (left < 60000) return strings.t("status.soon")
    return strings.t("status.nextIn").arg(formatInterval(Math.ceil(left / 60000)))
  }

  readonly property bool overdue: nowMs >= dueMs

  readonly property string statusText: busy ? strings.t("status.fetching")
    : errorText !== "" ? strings.t("status.error")
    : !autoEnabled ? strings.t("status.paused")
    : offline ? strings.t("status.offline")
    : overdue && locked ? strings.t("status.waitLocked")
    : overdue && away ? strings.t("status.waitAway")
    : countdownText

  // ── Current wallpaper (written by the helper) ────────────────────────
  function parseCurrent(text) {
    try {
      let c = JSON.parse(String(text).slice(0, 4096))
      if (!c || !/^[a-z0-9]{4,12}$/.test(c.id)) return null
      let file = String(c.file)
      if (file.indexOf(root.dataDir + "/wallhaven-") !== 0 || !/^[^\n]*\.(jpg|png)$/.test(file)) return null
      return {
        id: c.id,
        file: file,
        resolution: /^[0-9]{2,5}x[0-9]{2,5}$/.test(c.resolution) ? c.resolution : "",
        category: root.categoryKeys.indexOf(c.category) >= 0 ? c.category : "",
        purity: root.purityKeys.indexOf(c.purity) >= 0 ? c.purity : "",
        // The tag it was picked for, when a tag filter is on.
        tag: typeof c.tag === "string" ? c.tag.replace(/[\u0000-\u001f\u007f]/g, "").slice(0, 80) : "",
        time: Math.max(0, Number(c.time) || 0)
      }
    } catch (e) {
      return null
    }
  }

  FileView {
    id: currentFile
    path: root.stateDir + "/current.json"
    printErrors: false
    blockLoading: true
    watchChanges: true
    onFileChanged: reload()
    onLoaded: {
      let c = root.parseCurrent(text())
      if (c && (!root.current || c.time >= root.current.time)) root.current = c
      root.stateLoaded = true
    }
    // No current.json yet (first run): nothing has been set, so a change is due.
    onLoadFailed: root.stateLoaded = true
  }

  // ── Rotation ─────────────────────────────────────────────────────────
  // A short tick rather than a one-shot timer, so suspend/resume and shell
  // restarts pick up an overdue change on their own. Each tick is only a
  // few comparisons and one in-process call.
  Timer {
    interval: 5000
    running: true
    repeat: true
    onTriggered: {
      root.nowMs = Date.now()
      root.maybeRotate()
    }
  }

  // Keeps the countdown live while the panel is visible.
  Timer {
    interval: 1000
    running: root.opened
    repeat: true
    triggeredOnStart: true
    onTriggered: root.nowMs = Date.now()
  }

  // A shorter interval can make a change due right away.
  onIntervalMinutesChanged: Qt.callLater(function() {
    root.nowMs = Date.now()
    root.maybeRotate()
  })

  // For `omarchy-shell edwin.wallhaven status`: why it is or isn't changing.
  function statusJson() {
    let t = function(ms) { return ms > 0 ? new Date(ms).toTimeString().slice(0, 8) : "" }
    return JSON.stringify({
      stateLoaded: root.stateLoaded, enabled: root.autoEnabled, intervalMinutes: root.intervalMinutes,
      tags: root.tags.map(function(t) { return t.name }),
      lastChange: t(root.lastChangeMs), due: t(root.dueMs), now: t(Date.now()),
      busy: root.busy, locked: root.locked, away: root.away, offline: root.offline,
      lastFail: t(root.lastFailMs), error: root.errorText
    })
  }

  function maybeRotate() {
    root.refreshLocked()
    // Until current.json has been read the last change time is unknown, and
    // everything would look overdue.
    if (!root.stateLoaded) return
    if (!root.autoEnabled || root.busy || root.locked || root.away) return
    if (root.lastFailMs > 0 && root.nowMs - root.lastFailMs < root.retryDelayMs) return
    if (root.nowMs >= root.dueMs) root.next()
  }

  function next() {
    if (nextProc.running) return
    root.errorText = ""
    // All three wallhaven categories: the chosen tags (if any) do the filtering.
    var command = ["/usr/bin/timeout", "180", "/usr/bin/bash", root.helperPath, "next",
      "111", root.bits(root.purity, root.purityKeys), root.range]
    if (root.tags.length > 0)
      command.push(root.tags.map(function(t) { return String(t.id) }).join(","))
    nextProc.command = command
    nextProc.running = true
  }

  function finishNext(exitCode) {
    root.nowMs = Date.now()
    if (exitCode === 0) {
      root.lastFailMs = 0
      root.offline = false
      let c = root.parseCurrent(String(nextOut.text || "").trim())
      if (c) root.current = c
      // Count the change even if its output wasn't readable.
      root.noteChange(c ? c.time * 1000 : root.nowMs)
      Qt.callLater(function() { root.clean(root.keepDays) })
      return
    }
    // curl may print its own message first, so match on any line.
    var m = /^error:([a-z-]+)/m.exec(String(nextErr.text || ""))
    var code = exitCode === 124 ? "timeout" : (m ? m[1] : "unknown")
    // Another bar (other monitor) is already fetching; its result arrives
    // through current.json.
    if (code === "busy") return
    // No network: not an error, just wait and check again every minute.
    root.offline = code === "offline"
    if (root.offline) {
      root.lastFailMs = root.nowMs
      return
    }
    var known = ["nsfw-needs-key", "network", "no-results", "download", "bad-image", "bad-response", "set-background", "timeout"]
    root.errorText = strings.t("error." + (known.indexOf(code) >= 0 ? code : "unknown"))
    root.lastFailMs = root.nowMs
  }

  Process {
    id: nextProc
    stdout: StdioCollector { id: nextOut }
    stderr: StdioCollector { id: nextErr }
    onExited: function(exitCode) { root.finishNext(exitCode) }
  }

  // ── API key (stored by the helper in a 0600 file, never in shell.json) ─
  Process {
    id: hasKeyProc
    command: ["/usr/bin/bash", root.helperPath, "has-key"]
    onExited: function(exitCode) { root.hasKey = exitCode === 0 }
  }

  Process {
    id: setKeyProc
    property string secret: ""
    command: ["/usr/bin/timeout", "15", "/usr/bin/bash", root.helperPath, "set-key"]
    stdinEnabled: true
    onStarted: {
      write(secret + "\n")
      secret = ""
    }
    onExited: function(exitCode) {
      if (exitCode !== 0) root.errorText = strings.t("error.bad-key")
      else {
        root.errorText = ""
        root.lastFailMs = 0
      }
      hasKeyProc.running = true
    }
  }

  function saveKey(value) {
    if (setKeyProc.running) return
    setKeyProc.secret = String(value).trim().slice(0, 256)
    setKeyProc.running = true
    keyField.text = ""
  }

  Component.onCompleted: hasKeyProc.running = true

  // ── Category (tag) search ────────────────────────────────────────────
  // Runs a moment after typing stops. One search at a time: when it ends
  // and the text has moved on, the next one starts. Results are kept per
  // term, so backspacing doesn't search again.
  readonly property int minSearchLength: 2
  property string searchedTerm: ""    // the term searchResults belong to
  property var searchResults: []
  property string searchError: ""
  property var searchCache: ({})
  property int searchCacheSize: 0
  readonly property string searchTerm: categoryField.text.trim()
  // Tags outside the purity filter would bring no (or few) wallpapers.
  readonly property var visibleResults: searchResults.filter(function(t) {
    return root.purity.indexOf(t.purity) >= 0
  })
  readonly property bool resultsCurrent: searchedTerm !== "" && searchedTerm === searchTerm

  readonly property string searchStatus: {
    if (searchTerm.length < minSearchLength) return ""
    if (!resultsCurrent) return visibleResults.length > 0 ? "" : strings.t("categories.searching")
    if (searchError !== "") return searchError
    if (searchResults.length === 0) return strings.t("categories.none").arg(searchTerm)
    if (visibleResults.length === 0) return strings.t("categories.hiddenByPurity")
    return ""
  }

  function parseTags(text) {
    var out = []
    try {
      let list = JSON.parse(String(text).slice(0, 65536))
      if (!Array.isArray(list)) return out
      for (let i = 0; i < list.length && out.length < 30; i++) {
        let t = list[i]
        if (!t || typeof t !== "object") continue
        let id = Number(t.id)
        if (!Number.isInteger(id) || id <= 0 || id > 9999999999) continue
        if (typeof t.name !== "string" || t.name === "") continue
        if (root.purityKeys.indexOf(t.purity) < 0) continue
        out.push({
          id: id,
          name: t.name.replace(/[\u0000-\u001f\u007f]/g, "").slice(0, 80),
          category: typeof t.category === "string" ? t.category.replace(/[\u0000-\u001f\u007f]/g, "").slice(0, 40) : "",
          count: Math.max(0, Math.round(Number(t.count) || 0)),
          purity: t.purity
        })
      }
    } catch (e) {}
    return out
  }

  function runSearch() {
    var term = root.searchTerm
    if (term.length < root.minSearchLength) {
      root.searchedTerm = ""
      root.searchResults = []
      root.searchError = ""
      return
    }
    if (term === root.searchedTerm && root.searchError === "") return
    if (root.searchCache[term] !== undefined) {
      root.searchedTerm = term
      root.searchResults = root.searchCache[term]
      root.searchError = ""
      return
    }
    if (tagSearchProc.running) return
    tagSearchProc.term = term
    tagSearchProc.command = ["/usr/bin/timeout", "30", "/usr/bin/bash", root.helperPath, "tags", term]
    tagSearchProc.running = true
  }

  // While searching, keeps the search field and what opens under it in
  // view: the panel can be taller than the screen.
  function revealSearch() {
    if (!root.opened || !categoryField.activeFocus) return
    var last = resultsList.visible ? resultsList : searchStatusText.visible ? searchStatusText : categoryField
    panelFlick.reveal(categoryField.mapToItem(column, 0, 0).y - Style.space(4),
      last.mapToItem(column, 0, last.height).y + Style.space(4))
  }

  // A pick from the search results. Adding one clears the search, ready to
  // type the next; taking one out leaves the results up.
  function pickResult(tag) {
    var adding = !root.hasTag(tag.id) && root.tags.length < root.maxTags
    root.toggleTag(tag)
    if (adding) root.clearSearch()
  }

  function clearSearch() {
    searchDebounce.stop()
    categoryField.text = ""
    root.searchedTerm = ""
    root.searchResults = []
    root.searchError = ""
  }

  Timer {
    id: searchDebounce
    interval: 350
    onTriggered: root.runSearch()
  }

  Process {
    id: tagSearchProc
    property string term: ""
    stdout: StdioCollector { id: tagSearchOut }
    stderr: StdioCollector { id: tagSearchErr }
    onExited: function(exitCode) {
      let term = tagSearchProc.term
      if (exitCode === 0) {
        let results = root.parseTags(String(tagSearchOut.text || "").trim())
        if (root.searchCacheSize >= 100) {
          root.searchCache = ({})
          root.searchCacheSize = 0
        }
        root.searchCache[term] = results
        root.searchCacheSize++
        root.searchedTerm = term
        root.searchResults = results
        root.searchError = ""
      } else {
        let m = /^error:([a-z-]+)/m.exec(String(tagSearchErr.text || ""))
        root.searchedTerm = term
        root.searchResults = []
        root.searchError = strings.t(m && m[1] === "offline" ? "categories.offline" : "categories.failed")
      }
      // The text moved on while this search ran.
      if (root.searchTerm !== term) Qt.callLater(root.runSearch)
    }
  }

  // ── Download cleanup ─────────────────────────────────────────────────
  // Hourly, and right after each new wallpaper: delete downloads not on
  // screen for `keepDays` days. `days` 0 clears everything but the current one.
  property var storage: null          // { count, bytes } left on disk

  function clean(days) {
    if (cleanProc.running) return
    cleanProc.command = ["/usr/bin/timeout", "90", "/usr/bin/bash", root.helperPath, "clean", String(days)]
    cleanProc.running = true
  }

  Process {
    id: cleanProc
    stdout: StdioCollector { id: cleanOut }
    onExited: function(exitCode) {
      if (exitCode !== 0) return
      try {
        let s = JSON.parse(String(cleanOut.text || "").trim().slice(0, 256))
        root.storage = { count: Math.max(0, Number(s.count) || 0), bytes: Math.max(0, Number(s.bytes) || 0) }
      } catch (e) {}
    }
  }

  Timer {
    interval: 3600000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: root.clean(root.keepDays)
  }

  onKeepDaysChanged: clean(keepDays)

  readonly property string storageText: {
    if (!storage) return strings.t("storage.hint")
    var mb = storage.bytes / (1024 * 1024)
    return strings.tn("storage.summary", storage.count)
      .arg(Commons.I18n.formatNumber(storage.count))
      .arg(Commons.I18n.formatNumber(mb, mb < 10 ? 1 : 0))
  }

  // ── Panel control ────────────────────────────────────────────────────
  function open() {
    root.opened = true
    root.nowMs = Date.now()
    panelFlick.contentY = 0
    Qt.callLater(function() { if (root.opened) panelKeys.forceActiveFocus() })
  }

  function close() {
    root.opened = false
    keyField.text = ""
    root.clearSearch()
  }

  function toggle() {
    if (root.opened) root.close()
    else root.open()
  }

  // ── UI ───────────────────────────────────────────────────────────────
  component PlainText: Text {
    textFormat: Text.PlainText
    color: root.foreground
    font.family: root.fontFamily
    font.pixelSize: Style.font.body
  }

  // Label and description on the left, the control (children) on the right.
  component SettingRow: Item {
    id: settingRow
    property string label: ""
    property string description: ""
    default property alias control: settingControl.data

    width: parent ? parent.width : 0
    implicitHeight: Math.max(settingText.implicitHeight, settingControl.implicitHeight) + Style.space(10)

    Column {
      id: settingText
      anchors.left: parent.left
      anchors.leftMargin: Style.space(4)
      anchors.right: settingControl.left
      anchors.rightMargin: Style.space(10)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(1)

      PlainText {
        width: parent.width
        text: settingRow.label
        font.pixelSize: Style.font.subtitle
        elide: Text.ElideRight
      }
      PlainText {
        width: parent.width
        visible: text !== ""
        text: settingRow.description
        color: root.muted
        font.pixelSize: Style.font.caption
        wrapMode: Text.WordWrap
      }
    }

    Row {
      id: settingControl
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(4)
    }
  }

  KeyboardPanel {
    id: popupPanel
    anchorItem: root.anchorItem
    owner: root.host || root
    bar: root.bar
    open: root.opened
    focusTarget: panelKeys
    contentWidth: popupPanel.fittedContentWidth(Style.space(460))
    contentHeight: popupPanel.fittedContentHeight(column.implicitHeight)

    // Scrolls when the panel is taller than the screen leaves room for,
    // e.g. with category search results open on a 1080p screen.
    Flickable {
      id: panelFlick
      anchors.fill: parent
      contentWidth: width
      contentHeight: column.implicitHeight
      clip: true
      boundsBehavior: Flickable.StopAtBounds
      flickableDirection: Flickable.VerticalFlick
      interactive: contentHeight > height
      QQC.ScrollBar.vertical: QQC.ScrollBar { policy: QQC.ScrollBar.AsNeeded }

      // Scrolls just enough to show column y `top` to `bottom`, keeping
      // `top` in view when both don't fit.
      function reveal(top, bottom) {
        var maxY = Math.max(0, contentHeight - height)
        var y = contentY
        if (bottom > y + height) y = bottom - height
        if (top < y) y = top
        contentY = Math.max(0, Math.min(maxY, y))
      }

      Column {
        id: column
        width: panelFlick.width
        spacing: Style.space(10)

        Item {
          id: panelKeys
          width: 0
          height: 0
          Keys.onPressed: function(event) {
            if (event.key === Qt.Key_Escape) {
              root.close()
              event.accepted = true
            } else if (event.key === Qt.Key_N || event.key === Qt.Key_Space) {
              root.next()
              event.accepted = true
            }
          }
        }

        PanelHero {
          width: parent.width
          title: strings.t("title")
          meta: root.statusText
          foreground: root.foreground
          fontFamily: root.fontFamily
          iconComponent: Component {
            Text {
              textFormat: Text.PlainText
              text: "󰸉"
              color: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.display
            }
          }
          trailingControl: Component {
            Row {
              spacing: Style.space(2)

              PanelActionButton {
                iconText: "󰑐"
                tooltipText: strings.t("action.next")
                foreground: root.foreground
                enabled: !root.busy
                onClicked: root.next()
              }

              PanelActionButton {
                visible: root.current !== null
                iconText: "\uf08e"
                tooltipText: strings.t("action.open")
                foreground: root.foreground
                onClicked: {
                  Qt.openUrlExternally("https://wallhaven.cc/w/" + root.current.id)
                  root.close()
                }
              }
            }
          }
        }

        // ── Current wallpaper ──
        Rectangle {
          width: parent.width
          height: Math.round(width * 9 / 16)
          radius: Style.cornerRadius
          color: Util.alpha(root.foreground, 0.06)
          clip: true

          SizedImage {
            anchors.fill: parent
            crop: true
            url: root.current ? "file://" + root.current.file : ""
            visible: root.current !== null
          }

          PlainText {
            anchors.centerIn: parent
            visible: root.current === null
            text: root.busy ? strings.t("status.fetching") : strings.t("preview.none")
            color: root.muted
          }

          Rectangle {
            anchors.fill: parent
            visible: root.busy && root.current !== null
            color: Util.alpha(Commons.Color.popups.background, 0.55)
            PlainText {
              anchors.centerIn: parent
              text: strings.t("status.fetching")
            }
          }
        }

        PlainText {
          width: parent.width
          visible: root.current !== null
          horizontalAlignment: Text.AlignHCenter
          color: root.muted
          font.pixelSize: Style.font.caption
          elide: Text.ElideRight
          text: root.current
            ? [root.current.id, root.current.resolution,
               root.current.tag !== "" ? root.current.tag
                 : root.current.category !== "" ? strings.t("category." + root.current.category) : "",
               root.current.purity !== "" ? strings.t("purity." + root.current.purity) : ""]
                .filter(function(s) { return s !== "" }).join("  ·  ")
            : ""
        }

        PlainText {
          width: parent.width
          visible: root.errorText !== ""
          text: root.errorText
          color: Commons.Color.urgent
          wrapMode: Text.WordWrap
        }

        // ── Rotation ──
        PanelSectionHeader {
          width: parent.width
          text: strings.t("section.rotation")
          foreground: root.foreground
          fontFamily: root.fontFamily
        }

        SettingRow {
          label: strings.t("setting.enabled")
          description: strings.t("setting.enabledHint")

          ToggleSwitch {
            checked: root.autoEnabled
            foreground: root.foreground
            onToggled: root.saveSetting("enabled", !root.autoEnabled)
          }
        }

        SettingRow {
          label: strings.t("setting.pauseWhenAway")
          description: strings.t("setting.pauseWhenAwayHint")
          opacity: root.autoEnabled ? 1 : 0.5

          ToggleSwitch {
            checked: root.pauseWhenAway
            foreground: root.foreground
            onToggled: root.saveSetting("pauseWhenAway", !root.pauseWhenAway)
          }
        }

        Column {
          width: parent.width
          spacing: Style.space(6)
          opacity: root.autoEnabled ? 1 : 0.5

          Item {
            width: parent.width
            implicitHeight: intervalLabel.implicitHeight

            PlainText {
              id: intervalLabel
              anchors.left: parent.left
              anchors.leftMargin: Style.space(4)
              text: strings.t("setting.interval")
              font.pixelSize: Style.font.subtitle
            }
            PlainText {
              anchors.right: parent.right
              anchors.baseline: intervalLabel.baseline
              text: root.formatInterval(root.intervalSteps[Math.round(intervalSlider.liveValue)] || root.intervalMinutes)
              color: root.muted
            }
          }

          PanelSlider {
            id: intervalSlider
            width: parent.width
            bar: root.bar
            minimum: 0
            maximum: root.intervalSteps.length - 1
            step: 1
            integer: true
            value: root.nearestStep(root.intervalMinutes)
            // Remember where the drag is, and save it however the drag ends:
            // PanelSlider only emits released() on a clean mouse-up (and per
            // wheel step); if the drag is cancelled, e.g. the layer-shell
            // window loses the pointer grab, it snaps back and emits nothing.
            property int pendingIndex: -1
            onMoved: function(v) { pendingIndex = Math.round(v) }
            onReleased: function(v) {
              pendingIndex = -1
              root.commitInterval(Math.round(v))
            }
            // A normal mouse-up clears `dragging` just before it emits
            // released(), so check one turn later, once released() has run.
            onDraggingChanged: if (!dragging) Qt.callLater(function() {
              if (intervalSlider.dragging || intervalSlider.pendingIndex < 0) return
              let i = intervalSlider.pendingIndex
              intervalSlider.pendingIndex = -1
              root.commitInterval(i)
            })
          }
        }

        // ── Filters ──
        PanelSectionHeader {
          width: parent.width
          text: strings.t("section.filters")
          foreground: root.foreground
          fontFamily: root.fontFamily
        }

        // Categories: any number of wallhaven tags, found by searching. With
        // none chosen, wallpapers come from anywhere.
        Column {
          width: parent.width
          spacing: Style.space(6)

          Item {
            width: parent.width
            implicitHeight: Math.max(categoriesLabel.implicitHeight, clearTagsButton.implicitHeight)

            PlainText {
              id: categoriesLabel
              anchors.left: parent.left
              anchors.leftMargin: Style.space(4)
              anchors.verticalCenter: parent.verticalCenter
              text: strings.t("setting.categories")
              font.pixelSize: Style.font.subtitle
            }

            Button {
              id: clearTagsButton
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              visible: root.tags.length > 1
              text: strings.t("categories.clear")
              foreground: root.foreground
              fontFamily: root.fontFamily
              fontSize: Style.font.caption
              onClicked: root.saveSetting("tags", [])
            }
          }

          PlainText {
            width: parent.width
            leftPadding: Style.space(4)
            rightPadding: Style.space(4)
            text: root.tags.length === 0 ? strings.t("categories.any")
              : root.tags.length >= root.maxTags ? strings.t("categories.full").arg(Commons.I18n.formatNumber(root.maxTags))
              : strings.t("categories.some")
            color: root.muted
            font.pixelSize: Style.font.caption
            wrapMode: Text.WordWrap
          }

          // The chosen ones; click to take one out.
          Flow {
            width: parent.width
            visible: root.tags.length > 0
            spacing: Style.space(4)
            // A new chip row pushes the results down.
            onHeightChanged: Qt.callLater(root.revealSearch)

            Repeater {
              model: root.tags
              Button {
                required property var modelData
                iconText: "󰅖"
                text: modelData.name
                tooltipText: strings.t("categories.remove")
                selected: true
                bordered: true
                foreground: root.foreground
                fontFamily: root.fontFamily
                onClicked: root.toggleTag(modelData)
              }
            }
          }

          TextField {
            id: categoryField
            width: parent.width
            foreground: root.foreground
            placeholderText: strings.t("categories.placeholder")
            maximumLength: 64
            onTextChanged: searchDebounce.restart()
            onActiveFocusChanged: if (activeFocus) Qt.callLater(root.revealSearch)
            // Enter picks the best match.
            onAccepted: if (root.resultsCurrent && root.visibleResults.length > 0) root.pickResult(root.visibleResults[0])
            Keys.onEscapePressed: {
              if (text !== "") root.clearSearch()
              else root.close()
            }
          }

          PlainText {
            id: searchStatusText
            width: parent.width
            visible: text !== ""
            onVisibleChanged: Qt.callLater(root.revealSearch)
            leftPadding: Style.space(4)
            rightPadding: Style.space(4)
            text: root.searchStatus
            color: root.searchError !== "" && root.resultsCurrent ? Commons.Color.urgent : root.muted
            font.pixelSize: Style.font.caption
            wrapMode: Text.WordWrap
          }

          ListView {
            id: resultsList
            width: parent.width
            visible: root.searchTerm.length >= root.minSearchLength && count > 0
            // About six rows; more scroll inside the list.
            height: visible ? Math.min(contentHeight, Style.space(240)) : 0
            onHeightChanged: Qt.callLater(root.revealSearch)
            clip: true
            interactive: contentHeight > height
            boundsBehavior: Flickable.StopAtBounds
            model: root.visibleResults
            opacity: root.resultsCurrent ? 1 : 0.6

            delegate: Rectangle {
              id: resultRow
              required property var modelData
              readonly property bool picked: root.hasTag(modelData.id)

              width: ListView.view ? ListView.view.width : 0
              implicitHeight: resultText.implicitHeight + Style.space(8)
              height: implicitHeight
              radius: Style.cornerRadius
              color: resultMouse.containsMouse ? Style.hoverFillFor(root.foreground, Commons.Color.accent) : "transparent"

              Column {
                id: resultText
                anchors.left: parent.left
                anchors.leftMargin: Style.space(6)
                anchors.right: resultMark.left
                anchors.rightMargin: Style.space(6)
                anchors.verticalCenter: parent.verticalCenter

                PlainText {
                  width: parent.width
                  text: resultRow.modelData.name
                  font.bold: resultRow.picked
                  elide: Text.ElideRight
                }
                PlainText {
                  width: parent.width
                  text: [resultRow.modelData.category,
                         strings.tn("categories.count", resultRow.modelData.count)
                           .arg(Commons.I18n.formatNumber(resultRow.modelData.count))]
                    .filter(function(s) { return s !== "" }).join("  ·  ")
                  color: root.muted
                  font.pixelSize: Style.font.caption
                  elide: Text.ElideRight
                }
              }

              PlainText {
                id: resultMark
                anchors.right: parent.right
                anchors.rightMargin: Style.space(8)
                anchors.verticalCenter: parent.verticalCenter
                text: resultRow.picked ? "✓" : "+"
                color: resultRow.picked ? Commons.Color.accent : root.muted
                font.pixelSize: Style.font.subtitle
              }

              MouseArea {
                id: resultMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.pickResult(resultRow.modelData)
              }
            }
          }
        }

        SettingRow {
          label: strings.t("setting.purity")
          description: root.purity.indexOf("nsfw") >= 0 && !root.hasKey ? strings.t("setting.purityNeedsKey") : ""

          Repeater {
            model: root.purityKeys
            Button {
              required property string modelData
              text: strings.t("purity." + modelData)
              selected: root.purity.indexOf(modelData) >= 0
              bordered: true
              foreground: root.foreground
              fontFamily: root.fontFamily
              onClicked: root.toggleChoice("purity", root.purity, root.purityKeys, modelData)
            }
          }
        }

        SettingRow {
          label: strings.t("setting.range")
          description: strings.t("setting.rangeHint")

          Dropdown {
            width: Style.spacing.dropdownWidth
            showLabel: false
            fontFamily: root.fontFamily
            foreground: root.foreground
            value: root.range
            options: root.rangeKeys.map(function(k) { return { value: k, label: strings.t("range." + k) } })
            onChanged: function(v) { if (v !== root.range) root.saveSetting("range", v) }
          }
        }

        // ── Downloads ──
        PanelSectionHeader {
          width: parent.width
          text: strings.t("section.downloads")
          foreground: root.foreground
          fontFamily: root.fontFamily
        }

        SettingRow {
          label: strings.t("setting.keepDays")
          description: root.storageText

          Dropdown {
            width: Style.spacing.dropdownWidth
            showLabel: false
            fontFamily: root.fontFamily
            foreground: root.foreground
            value: String(root.keepDays)
            options: root.keepDaysOptions.map(function(d) {
              return { value: String(d), label: strings.tn("keep.days", d).arg(Commons.I18n.formatNumber(d)) }
            })
            onChanged: function(v) { if (Number(v) !== root.keepDays) root.saveSetting("keepDays", Number(v)) }
          }
        }

        SettingRow {
          label: strings.t("setting.clear")
          description: strings.t("setting.clearHint")

          Button {
            text: strings.t("action.clear")
            bordered: true
            enabled: !cleanProc.running && !root.busy && root.storage !== null && root.storage.count > 1
            foreground: root.foreground
            fontFamily: root.fontFamily
            onClicked: root.clean(0)
          }
        }

        // ── API key ──
        PanelSectionHeader {
          width: parent.width
          text: strings.t("section.account")
          foreground: root.foreground
          fontFamily: root.fontFamily
        }

        PlainText {
          width: parent.width
          leftPadding: Style.space(4)
          rightPadding: Style.space(4)
          text: root.hasKey ? strings.t("key.saved") : strings.t("key.hint")
          color: root.muted
          font.pixelSize: Style.font.caption
          wrapMode: Text.WordWrap
        }

        RowLayout {
          width: parent.width
          spacing: Style.space(6)

          TextField {
            id: keyField
            Layout.fillWidth: true
            password: true
            foreground: root.foreground
            placeholderText: root.hasKey ? strings.t("key.replace") : strings.t("key.placeholder")
            onAccepted: if (text.trim() !== "") root.saveKey(text)
            Keys.onEscapePressed: root.close()
          }

          Button {
            text: strings.t("key.save")
            bordered: true
            enabled: keyField.text.trim() !== "" && !setKeyProc.running
            foreground: root.foreground
            fontFamily: root.fontFamily
            onClicked: root.saveKey(keyField.text)
          }

          PanelActionButton {
            visible: root.hasKey
            iconText: "\uf1f8"
            tooltipText: strings.t("key.remove")
            foreground: root.foreground
            hoverColor: Commons.Color.urgent
            enabled: !setKeyProc.running
            onClicked: root.saveKey("")
          }
        }
      }
    }
  }
}
