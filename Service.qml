import QtQuick
import Quickshell
import Quickshell.Io
import "Model.js" as ClockModel
import "HeyModel.js" as HeyModel

// Shared HEY Calendar sync service, instantiated once per Omarchy shell via the
// `service` plugin kind. Every bar widget instance (across monitors) shares
// this cache and single `hey watch` connection.
Item {
  id: root

  property var shell: null
  property var settings: ({})
  // Local fallback instance stays inert when the shell provides a shared service.
  property bool active: true

  property bool probed: false
  property bool installed: true
  property bool authenticated: true
  property bool liveConnected: false
  property bool loading: false
  property string lastError: ""
  property date lastUpdated: new Date(0)

  // Map of "YYYY-MM-DD" -> array of HEY event objects (each tagged with `circled`).
  property var eventsByDate: ({})

  readonly property bool liveUpdatesEnabled: setting("liveUpdates", true) !== false
  readonly property string openAction: {
    var v = String(setting("openAction", "app"))
    return (v === "app" || v === "browser" || v === "none") ? v : "app"
  }

  // Internal week cache: anchorDateKey -> array of circled events.
  property var _weekCache: ({})
  property var _weekCacheOrder: []
  property var _activeAnchors: []
  property var _fetchQueue: []
  property var _inFlight: ({})
  property int _generation: 0

  property string _probeStdout: ""
  property string _probeStderr: ""
  property bool _probeLimitExceeded: false
  property string _probeLimitError: ""
  property bool _watchStopping: false
  property string _watchLastStderr: ""
  property int _watchRestartMs: 0
  property double _watchStartedAtMs: 0
  property double _watchWindowStartMs: 0
  property int _watchEventCount: 0
  property int _watchWindowBytes: 0
  property int _watchStderrWindowBytes: 0
  property var _watchStdoutState: ({ buffer: "", bytes: 0 })
  property var _watchStderrState: ({ buffer: "", bytes: 0 })
  property bool _watchRateLimited: false

  readonly property int refreshIntervalMs: 15 * 60 * 1000
  // Stale-while-revalidate window on panel open: keeps existing dots/circles
  // visible immediately while silently refreshing in the background to pick up
  // async external calendar imports (e.g. Google/Holiday subscriptions).
  readonly property int openStaleMs: 15 * 1000
  readonly property int watchEventLimit: 256
  readonly property int watchEventWindowMs: 1000
  readonly property int watchAbuseRestartMs: 60000

  function setting(name, fallback) {
    var value = settings ? settings[name] : undefined
    return value === undefined || value === null ? fallback : value
  }

  onActiveChanged: {
    if (!active) {
      stopWatch()
      return
    }
    ensureProbedAndLoaded()
  }

  onLiveUpdatesEnabledChanged: {
    if (!active) return
    if (liveUpdatesEnabled && installed && authenticated) startWatch(false)
    else stopWatch()
  }

  Component.onCompleted: {
    if (active) {
      // Pre-warm the current month as soon as the shell starts so clicking
      // the clock shows circled dates immediately.
      var now = new Date()
      var grid = ClockModel.monthGrid(now.getFullYear(), now.getMonth(), 0, ClockModel.keyForDate(now))
      _activeAnchors = HeyModel.weekAnchorsForGrid(grid)
      ensureProbedAndLoaded()
    }
  }

  function ensureProbedAndLoaded() {
    if (!active) return
    if (probeProcess.running) return
    _probeStdout = ""
    _probeStderr = ""
    _probeLimitExceeded = false
    _probeLimitError = ""
    probeProcess.running = true
  }

  // Called by Panel.qml whenever the visible month grid changes or panel opens.
  function ensureGrid(weeks) {
    if (!active) return
    var anchors = HeyModel.weekAnchorsForGrid(weeks)
    _activeAnchors = anchors
    if (!probed) {
      ensureProbedAndLoaded()
      return
    }
    if (!installed || !authenticated) {
      // Retry probe when panel opens so logging in externally recovers automatically.
      ensureProbedAndLoaded()
      return
    }
    scheduleMissingAnchors(anchors)
  }

  // Invalidate cache and reload the currently active month grid (used on manual
  // refresh or live HEY watch updates). Keeps current UI state until new weeks arrive.
  function refreshAll() {
    if (!active) return
    _generation++
    _weekCache = ({})
    _weekCacheOrder = []
    _fetchQueue = []
    _inFlight = ({})
    if (!probed || !installed || !authenticated) {
      ensureProbedAndLoaded()
      return
    }
    scheduleMissingAnchors(_activeAnchors)
  }

  // Background stale-while-revalidate for the visible month without wiping
  // cached weeks for other months or flickering the current UI.
  function revalidateActive() {
    if (!active) return
    if (!probed || !installed || !authenticated) {
      ensureProbedAndLoaded()
      return
    }
    if (!Array.isArray(_activeAnchors) || _activeAnchors.length === 0) return
    for (var i = 0; i < _activeAnchors.length; i++) {
      var key = _activeAnchors[i]
      if (!HeyModel.isDateKey(key)) continue
      if (_inFlight[key]) continue
      if (_fetchQueue.indexOf(key) !== -1) continue
      _fetchQueue.push(key)
    }
    dispatchWorkers()
  }

  function refreshIfStale() {
    if (!active) return
    var age = Date.now() - (lastUpdated instanceof Date ? lastUpdated.getTime() : 0)
    if (!probed || !installed || !authenticated) {
      refreshAll()
    } else if (age >= refreshIntervalMs) {
      refreshAll()
    } else if (age >= openStaleMs) {
      revalidateActive()
    } else {
      scheduleMissingAnchors(_activeAnchors)
    }
  }

  function openDayInHey(dateKey) {
    if (openAction === "none") return
    var url = HeyModel.dayUrl(dateKey)
    if (!url) return
    if (openAction === "app") Quickshell.execDetached(["omarchy-launch-webapp", url])
    else Qt.openUrlExternally(url)
  }

  function rebuildEventMap() {
    var lists = []
    for (var k in _weekCache) {
      if (Object.prototype.hasOwnProperty.call(_weekCache, k)) {
        lists.push(_weekCache[k])
      }
    }
    eventsByDate = HeyModel.buildDateEventMap(lists)
  }

  function scheduleMissingAnchors(anchors) {
    if (!active || !installed || !authenticated) return
    if (!Array.isArray(anchors) || anchors.length === 0) return

    for (var i = 0; i < anchors.length; i++) {
      var key = anchors[i]
      if (!HeyModel.isDateKey(key)) continue
      if (Object.prototype.hasOwnProperty.call(_weekCache, key)) continue
      if (_inFlight[key]) continue
      if (_fetchQueue.indexOf(key) !== -1) continue
      _fetchQueue.push(key)
    }
    dispatchWorkers()
  }

  function dispatchWorkers() {
    if (!active || !installed || !authenticated) return
    var anyRunning = false
    for (var i = 0; i < workerPool.count; i++) {
      var worker = workerPool.itemAt(i)
      if (!worker) continue
      if (worker.busy) {
        anyRunning = true
        continue
      }
      if (_fetchQueue.length > 0) {
        var nextKey = _fetchQueue.shift()
        _inFlight[nextKey] = true
        worker.startFetch(nextKey, _generation)
        anyRunning = true
      }
    }
    loading = anyRunning || _fetchQueue.length > 0
  }

  function handleWorkerDone(anchorKey, gen, exitCode, stdout, stderr, limitError) {
    delete _inFlight[anchorKey]

    if (gen === _generation) {
      if (limitError) {
        lastError = HeyModel.cleanText(limitError, 140)
      } else if (exitCode === 0) {
        var parsed = HeyModel.parseWeekEvents(stdout)
        if (parsed.ok) {
          _weekCache[anchorKey] = parsed.events
          var idx = _weekCacheOrder.indexOf(anchorKey)
          if (idx !== -1) _weekCacheOrder.splice(idx, 1)
          _weekCacheOrder.push(anchorKey)
          _weekCacheOrder = HeyModel.pruneWeekCache(_weekCache, _weekCacheOrder, HeyModel.MAX_CACHED_WEEKS)
          lastError = ""
          lastUpdated = new Date()
          rebuildEventMap()
        } else {
          lastError = HeyModel.cleanText(parsed.error || "Could not parse HEY week response", 140)
        }
      } else {
        var failure = HeyModel.parseWeekEvents(stdout)
        if (exitCode === 3 || failure.code === "auth") {
          authenticated = false
          stopWatch()
        } else {
          lastError = HeyModel.cleanText(failure.error || stderr || "Could not read HEY Calendar", 140)
        }
      }
    }

    dispatchWorkers()
  }

  function finishProbe(exitCode, stdout, stderr, limitError) {
    probed = true
    if (limitError) {
      installed = true
      authenticated = false
      lastError = HeyModel.cleanText(limitError, 140)
      stopWatch()
      return
    }
    var text = String(stdout || "").trim()
    if (text === "missing") {
      installed = false
      authenticated = false
      eventsByDate = ({})
      lastError = ""
      stopWatch()
      return
    }
    installed = true

    var auth = HeyModel.parseAuthStatus(text)
    if (!auth.ok) {
      authenticated = false
      lastError = HeyModel.cleanText(stderr || auth.error || "Could not check HEY status", 140)
      stopWatch()
      return
    }

    authenticated = auth.authenticated
    if (!authenticated) {
      eventsByDate = ({})
      lastError = ""
      stopWatch()
      return
    }

    lastError = ""
    if (liveUpdatesEnabled) startWatch(false)
    scheduleMissingAnchors(_activeAnchors)
  }

  function resetWatchBuffers() {
    _watchStdoutState = ({ buffer: "", bytes: 0 })
    _watchStderrState = ({ buffer: "", bytes: 0 })
  }

  function resetWatchWindowIfNeeded(now) {
    if (_watchWindowStartMs <= 0 || now - _watchWindowStartMs >= watchEventWindowMs) {
      _watchWindowStartMs = now
      _watchEventCount = 0
      _watchWindowBytes = 0
      _watchStderrWindowBytes = 0
    }
  }

  function abortWatchForLimit() {
    _watchRateLimited = true
    resetWatchBuffers()
    liveConnected = false
    watchDebounce.stop()
    if (watchProcess.running) watchProcess.running = false
    calendarSyncFollowup.restart()
  }

  function startWatch(isRetry) {
    if (!active || !liveUpdatesEnabled || !installed || !authenticated) return
    if (watchProcess.running) return
    _watchStopping = false
    _watchRateLimited = false
    _watchLastStderr = ""
    _watchWindowStartMs = 0
    _watchEventCount = 0
    _watchWindowBytes = 0
    _watchStderrWindowBytes = 0
    resetWatchBuffers()
    _watchStartedAtMs = Date.now()
    if (!isRetry) _watchRestartMs = 0
    watchProcess.command = [
      "env", "HEY_NONINTERACTIVE=1",
      "hey", "watch", "--json",
      "--events",
      "recording_added,recording_updated,recording_deleted,calendar_added,calendar_updated,calendar_deleted,calendar_resync"
    ]
    watchProcess.running = true
  }

  function stopWatch() {
    watchRestartTimer.stop()
    watchDebounce.stop()
    liveConnected = false
    resetWatchBuffers()
    if (watchProcess.running) {
      _watchStopping = true
      watchProcess.running = false
    }
  }

  function handleWatchStdoutChunk(chunk) {
    if (_watchStopping || _watchRateLimited) return
    resetWatchWindowIfNeeded(Date.now())
    _watchWindowBytes += HeyModel.utf8ByteLength(chunk)
    if (_watchWindowBytes > HeyModel.MAX_WATCH_WINDOW_BYTES) {
      abortWatchForLimit()
      return
    }

    var framed = HeyModel.consumeBoundedLineChunk(_watchStdoutState, chunk, HeyModel.MAX_WATCH_LINE_BYTES)
    if (framed.exceeded) {
      abortWatchForLimit()
      return
    }
    _watchStdoutState = ({ buffer: framed.buffer, bytes: framed.bytes })
    for (var i = 0; i < framed.lines.length; i++) {
      handleWatchLine(framed.lines[i])
      if (_watchStopping || _watchRateLimited) return
    }
  }

  function handleWatchStderrChunk(chunk) {
    if (_watchStopping || _watchRateLimited) return
    resetWatchWindowIfNeeded(Date.now())
    _watchStderrWindowBytes += HeyModel.utf8ByteLength(chunk)
    if (_watchStderrWindowBytes > HeyModel.MAX_WATCH_STDERR_WINDOW_BYTES) {
      abortWatchForLimit()
      return
    }

    var framed = HeyModel.consumeBoundedLineChunk(_watchStderrState, chunk, HeyModel.MAX_WATCH_STDERR_LINE_BYTES)
    if (framed.exceeded) {
      abortWatchForLimit()
      return
    }
    _watchStderrState = ({ buffer: framed.buffer, bytes: framed.bytes })
    for (var i = 0; i < framed.lines.length; i++) {
      var cleaned = HeyModel.cleanText(framed.lines[i], 180)
      if (cleaned) _watchLastStderr = cleaned
    }
    if (framed.lines.length === 0 && framed.buffer) {
      var partial = HeyModel.cleanText(framed.buffer.slice(0, 256), 180)
      if (partial) _watchLastStderr = partial
    }
  }

  function handleWatchLine(line) {
    resetWatchWindowIfNeeded(Date.now())
    _watchEventCount++
    if (_watchEventCount > watchEventLimit) {
      abortWatchForLimit()
      return
    }

    var ev = HeyModel.parseWatchLine(line)
    if (!ev) return
    if (ev.isDisconnected) {
      liveConnected = false
      return
    }
    if (ev.isReady) {
      liveConnected = true
      return
    }
    if (ev.isCalendarChange) {
      watchDebounce.restart()
      if (ev.change === "calendar_added" || ev.change === "calendar_updated" || ev.change === "calendar_resync") {
        calendarSyncFollowup.restart()
      }
    }
  }

  function handleWatchExited(exitCode) {
    liveConnected = false
    watchDebounce.stop()
    resetWatchBuffers()
    if (_watchStopping) {
      _watchStopping = false
      return
    }
    if (!active || !liveUpdatesEnabled || !installed || !authenticated) return
    if (_watchRateLimited) {
      watchRestartTimer.interval = watchAbuseRestartMs
      watchRestartTimer.restart()
      return
    }
    if (exitCode === 3) {
      authenticated = false
      return
    }
    var ranForMs = Date.now() - _watchStartedAtMs
    _watchRestartMs = ranForMs > 60000 ? 2000 : Math.min(60000, Math.max(2000, _watchRestartMs * 2))
    watchRestartTimer.interval = _watchRestartMs
    watchRestartTimer.restart()
  }

  // Periodic safety-net refresh alongside live `hey watch`.
  Timer {
    id: periodicRefreshTimer
    interval: root.refreshIntervalMs
    repeat: true
    running: root.active && root.installed && root.authenticated
    onTriggered: root.refreshAll()
  }

  Timer {
    id: watchDebounce
    interval: 400
    repeat: false
    onTriggered: root.refreshAll()
  }

  // External calendar subscriptions finish importing events a few seconds after
  // `calendar_added` fires; re-check silently so all-day/holiday imports appear.
  Timer {
    id: calendarSyncFollowup
    interval: 5000
    repeat: false
    onTriggered: root.refreshAll()
  }

  Timer {
    id: watchRestartTimer
    repeat: false
    onTriggered: root.startWatch(true)
  }

  // Probe whether `hey` is installed and signed in without touching the network.
  // Both stdout and stderr are capped at the pipe boundary and monitored while
  // reading so an oversized response cannot exhaust shell memory.
  Process {
    id: probeProcess
    running: false
    command: [
      "bash", "-c",
      'set -o pipefail; command -v hey >/dev/null 2>&1 || { printf missing; exit 0; }; { { timeout --kill-after=2 10 env HEY_NONINTERACTIVE=1 hey auth status --json 3>&- | head -c "$1" >&3; } 2>&1 | head -c "$2" >&2 3>&-; } 3>&1',
      "hey-clock-probe",
      String(HeyModel.MAX_PROBE_STDOUT_BYTES + 1),
      String(HeyModel.MAX_STDERR_BYTES + 1)
    ]
    stdout: StdioCollector {
      id: probeStdout
      waitForEnd: false
      onDataChanged: {
        if (!root._probeLimitExceeded && (data ? data.byteLength : 0) > HeyModel.MAX_PROBE_STDOUT_BYTES) {
          root._probeLimitExceeded = true
          root._probeLimitError = "HEY status response exceeded size limit"
          probeProcess.running = false
        }
      }
      onStreamFinished: {
        if (!root._probeLimitExceeded) root._probeStdout = text
      }
    }
    stderr: StdioCollector {
      id: probeStderr
      waitForEnd: false
      onDataChanged: {
        if (!root._probeLimitExceeded && (data ? data.byteLength : 0) > HeyModel.MAX_STDERR_BYTES) {
          root._probeLimitExceeded = true
          root._probeLimitError = "HEY status error output exceeded size limit"
          probeProcess.running = false
        }
      }
      onStreamFinished: {
        if (!root._probeLimitExceeded) root._probeStderr = text
      }
    }
    onExited: function(exitCode) {
      var outBytes = probeStdout.data ? probeStdout.data.byteLength : 0
      var errBytes = probeStderr.data ? probeStderr.data.byteLength : 0
      var outExceeded = outBytes > HeyModel.MAX_PROBE_STDOUT_BYTES
      var errExceeded = errBytes > HeyModel.MAX_STDERR_BYTES
      var limitError = root._probeLimitError
        || (outExceeded ? "HEY status response exceeded size limit" : "")
        || (errExceeded ? "HEY status error output exceeded size limit" : "")
      var outText = limitError ? "" : String(probeStdout.text || root._probeStdout || "")
      var errText = limitError ? "" : String(probeStderr.text || root._probeStderr || "")
      root._probeStdout = ""
      root._probeStderr = ""
      root.finishProbe(exitCode, outText, errText, limitError)
    }
  }

  // Live websocket subscription to HEY Calendar changes.
  // Reads raw unbuffered chunks (splitMarker: "") so oversized or newline-free
  // output is bounded in bytes before line assembly or JSON parsing.
  Process {
    id: watchProcess
    running: false
    command: []
    stdout: SplitParser {
      splitMarker: ""
      onRead: function(chunk) { root.handleWatchStdoutChunk(chunk) }
    }
    stderr: SplitParser {
      splitMarker: ""
      onRead: function(chunk) { root.handleWatchStderrChunk(chunk) }
    }
    onExited: function(exitCode) { root.handleWatchExited(exitCode) }
  }

  // Bounded 4-worker pool to fetch visible week windows in parallel without
  // shell interpolation or unbounded subprocess buffering.
  Repeater {
    id: workerPool
    model: 4

    Item {
      id: workerItem
      property bool busy: workerProc.running
      property string currentAnchor: ""
      property int currentGen: 0
      property string outBuf: ""
      property string errBuf: ""
      property bool stdoutLimitExceeded: false
      property bool stderrLimitExceeded: false

      function startFetch(anchorKey, gen) {
        if (!HeyModel.isDateKey(anchorKey)) {
          root.handleWorkerDone(anchorKey, gen, 1, "", "Invalid week date key", "")
          return
        }
        currentAnchor = anchorKey
        currentGen = gen
        outBuf = ""
        errBuf = ""
        stdoutLimitExceeded = false
        stderrLimitExceeded = false
        workerProc.command = [
          "bash", "-c",
          'set -o pipefail; { { timeout --kill-after=2 15 env HEY_NONINTERACTIVE=1 hey event week "$1" --all --json 3>&- | head -c "$2" >&3; } 2>&1 | head -c "$3" >&2 3>&-; } 3>&1',
          "hey-clock-week",
          anchorKey,
          String(HeyModel.MAX_WEEK_STDOUT_BYTES + 1),
          String(HeyModel.MAX_STDERR_BYTES + 1)
        ]
        workerProc.running = true
      }

      Process {
        id: workerProc
        running: false
        command: []
        stdout: StdioCollector {
          id: workerStdout
          waitForEnd: false
          onDataChanged: {
            if (!workerItem.stdoutLimitExceeded && (data ? data.byteLength : 0) > HeyModel.MAX_WEEK_STDOUT_BYTES) {
              workerItem.stdoutLimitExceeded = true
              workerProc.running = false
            }
          }
          onStreamFinished: {
            if (!workerItem.stdoutLimitExceeded && !workerItem.stderrLimitExceeded) {
              workerItem.outBuf = text
            }
          }
        }
        stderr: StdioCollector {
          id: workerStderr
          waitForEnd: false
          onDataChanged: {
            if (!workerItem.stderrLimitExceeded && (data ? data.byteLength : 0) > HeyModel.MAX_STDERR_BYTES) {
              workerItem.stderrLimitExceeded = true
              workerProc.running = false
            }
          }
          onStreamFinished: {
            if (!workerItem.stdoutLimitExceeded && !workerItem.stderrLimitExceeded) {
              workerItem.errBuf = text
            }
          }
        }
        onExited: function(exitCode) {
          var outBytes = workerStdout.data ? workerStdout.data.byteLength : 0
          var errBytes = workerStderr.data ? workerStderr.data.byteLength : 0
          var outExceeded = workerItem.stdoutLimitExceeded || outBytes > HeyModel.MAX_WEEK_STDOUT_BYTES
          var errExceeded = workerItem.stderrLimitExceeded || errBytes > HeyModel.MAX_STDERR_BYTES
          var limitError = outExceeded
            ? "HEY week response exceeded size limit"
            : (errExceeded ? "HEY error output exceeded size limit" : "")
          var outText = limitError ? "" : String(workerStdout.text || workerItem.outBuf || "")
          var errText = limitError ? "" : String(workerStderr.text || workerItem.errBuf || "")
          workerItem.outBuf = ""
          workerItem.errBuf = ""
          root.handleWorkerDone(
            workerItem.currentAnchor,
            workerItem.currentGen,
            exitCode,
            outText,
            errText,
            limitError
          )
        }
      }
    }
  }
}
