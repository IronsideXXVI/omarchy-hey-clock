"use strict"

const assert = require("node:assert/strict")
const test = require("node:test")
const ClockModel = require("../Model.js")
const HeyModel = require("../HeyModel.js")

test("weekAnchorsForGrid covers every cell in a 6-row grid for both Sunday and Monday starts", () => {
  for (const weekStart of [0, 1, 6]) {
    const grid = ClockModel.monthGrid(2026, 11, weekStart, "2026-12-13")
    const anchors = HeyModel.weekAnchorsForGrid(grid)
    assert.equal(anchors.length, 7)

    const flat = grid.flatMap(w => w.days.map(d => d.key))
    assert.equal(anchors[0], flat[0])
    assert.equal(anchors[anchors.length - 1], flat[flat.length - 1])

    for (let i = 1; i < anchors.length; i++) {
      const prev = Date.parse(anchors[i - 1] + "T00:00:00Z")
      const curr = Date.parse(anchors[i] + "T00:00:00Z")
      const diffDays = (curr - prev) / 86400000
      assert.ok(diffDays > 0 && diffDays <= 7, `gap ${diffDays} out of range`)
    }
  }
})

test("parseWeekEvents keeps both regular and circled events with circled flag", () => {
  const payload = JSON.stringify({
    ok: true,
    data: [
      {
        id: 1,
        title: "Normal meeting",
        starts_at: "2026-12-14T15:00:00Z",
        ends_at: "2026-12-14T16:00:00Z",
        calendar: { name: "Work", color: "blue" }
      },
      {
        id: 2,
        title: "Product launch review",
        starts_at: "2026-12-15T20:00:00Z",
        ends_at: "2026-12-15T20:30:00Z",
        highlighted: true,
        calendar: { name: "alex@example.com", color: "gold" }
      }
    ]
  })

  const res = HeyModel.parseWeekEvents(payload, {
    toLocalDateKey: d => d.toISOString().slice(0, 10),
    isLocalMidnight: d => d.getUTCHours() === 0 && d.getUTCMinutes() === 0
  })

  assert.equal(res.ok, true)
  assert.equal(res.events.length, 2)
  assert.equal(res.events[0].title, "Normal meeting")
  assert.equal(res.events[0].circled, false)
  assert.deepEqual(res.events[0].dates, ["2026-12-14"])

  assert.equal(res.events[1].title, "Product launch review")
  assert.equal(res.events[1].circled, true)
  assert.equal(res.events[1].calendarColor, "gold")
  assert.deepEqual(res.events[1].dates, ["2026-12-15"])
})

test("eventDateKeys handles negative UTC offset evening events without shifting to next day", () => {
  const cstOffsetMs = -6 * 3600 * 1000
  const toCstKey = d => new Date(d.getTime() + cstOffsetMs).toISOString().slice(0, 10)
  const isCstMidnight = d => {
    const shifted = new Date(d.getTime() + cstOffsetMs)
    return shifted.getUTCHours() === 0 && shifted.getUTCMinutes() === 0 && shifted.getUTCSeconds() === 0
  }

  const dates = HeyModel.eventDateKeys(
    {
      starts_at: "2026-12-16T02:00:00Z",
      ends_at: "2026-12-16T03:00:00Z",
      all_day: false
    },
    { toLocalDateKey: toCstKey, isLocalMidnight: isCstMidnight }
  )
  assert.deepEqual(dates, ["2026-12-15"])

  const midnightEnd = HeyModel.eventDateKeys(
    {
      starts_at: "2026-12-16T04:00:00Z",
      ends_at: "2026-12-16T06:00:00Z",
      all_day: false
    },
    { toLocalDateKey: toCstKey, isLocalMidnight: isCstMidnight }
  )
  assert.deepEqual(midnightEnd, ["2026-12-15"])
})

test("eventDateKeys handles single-day and multi-day inclusive HEY all-day events without TZ shift", () => {
  assert.deepEqual(
    HeyModel.eventDateKeys({
      all_day: true,
      starts_at: "2026-12-31T00:00:00Z",
      ends_at: "2026-12-31T00:00:00Z"
    }),
    ["2026-12-31"]
  )

  assert.deepEqual(
    HeyModel.eventDateKeys({
      all_day: true,
      starts_at: "2026-12-24T00:00:00Z",
      ends_at: "2026-12-26T00:00:00Z"
    }),
    ["2026-12-24", "2026-12-25", "2026-12-26"]
  )

  assert.deepEqual(
    HeyModel.eventDateKeys({
      all_day: true,
      starts_at: "2026-12-24T00:00:00Z",
      ends_at: "2026-12-26T23:59:59Z"
    }),
    ["2026-12-24", "2026-12-25", "2026-12-26"]
  )
})

test("buildDateEventMap deduplicates overlapping weeks and sorts circled, then all-day, then timed", () => {
  const evRegularTimed = {
    key: "10|2026-12-15T15:00:00Z",
    id: "10",
    title: "Morning standup",
    circled: false,
    allDay: false,
    startsMs: Date.parse("2026-12-15T15:00:00Z"),
    dates: ["2026-12-15"]
  }
  const evRegularAllDay = {
    key: "11|2026-12-15T00:00:00Z",
    id: "11",
    title: "Team offsite",
    circled: false,
    allDay: true,
    startsMs: 0,
    dates: ["2026-12-15"]
  }
  const evCircledTimed = {
    key: "12|2026-12-15T20:00:00Z",
    id: "12",
    title: "Keynote",
    circled: true,
    allDay: false,
    startsMs: Date.parse("2026-12-15T20:00:00Z"),
    dates: ["2026-12-15"]
  }

  const map = HeyModel.buildDateEventMap([
    [evRegularTimed, evCircledTimed],
    [evRegularTimed, evRegularAllDay]
  ])
  assert.equal(map["2026-12-15"].length, 3)
  assert.equal(map["2026-12-15"][0].title, "Keynote")
  assert.equal(map["2026-12-15"][1].title, "Team offsite")
  assert.equal(map["2026-12-15"][2].title, "Morning standup")
  assert.equal(HeyModel.hasCircledEvent(map["2026-12-15"]), true)
  assert.equal(HeyModel.firstCircledEvent(map["2026-12-15"]).title, "Keynote")
})

test("formatDayTooltip marks circled events, neutralizes markup, and caps overflow", () => {
  const events = [
    { title: '<img src="https://evil.invalid/track"> <b>Big Day</b>', circled: true, allDay: false, startsMs: 1000 },
    { title: "All hands", circled: false, allDay: true, startsMs: 0 },
    { title: "Event 3", circled: false, allDay: true, startsMs: 0 },
    { title: "Event 4", circled: false, allDay: true, startsMs: 0 },
    { title: "Event 5", circled: false, allDay: true, startsMs: 0 },
    { title: "Event 6", circled: false, allDay: true, startsMs: 0 },
    { title: "Event 7", circled: false, allDay: true, startsMs: 0 }
  ]

  const tip = HeyModel.formatDayTooltip(
    events,
    { allDay: "All day", moreEvents: n => `+${n} more events` },
    () => "2:00 PM"
  )

  assert.ok(!tip.includes("<img"), "must neutralize HTML tag openers")
  assert.ok(!tip.includes("<b>"), "must neutralize inline tags")
  assert.ok(tip.startsWith("◎ 2:00 PM · "), "circled event should carry ◎ prefix")
  assert.ok(tip.includes("\nAll day · All hands"), "regular event should not carry ◎ prefix")
  assert.ok(tip.includes("+1 more events"))
})

test("parseWatchLine classifies calendar changes vs ready/disconnected/mail", () => {
  assert.equal(HeyModel.parseWatchLine('{"change":"ready"}').isReady, true)
  assert.equal(HeyModel.parseWatchLine('{"change":"disconnected"}').isDisconnected, true)
  assert.equal(HeyModel.parseWatchLine('{"change":"recording_updated"}').isCalendarChange, true)
  assert.equal(HeyModel.parseWatchLine('{"change":"calendar_resync"}').isCalendarChange, true)
  assert.equal(HeyModel.parseWatchLine('{"change":"added"}').isCalendarChange, false)
  assert.equal(HeyModel.parseWatchLine("not json"), null)
})

test("dayUrl rejects non-date keys", () => {
  assert.equal(HeyModel.dayUrl("2026-12-15"), "https://app.hey.com/calendar/days/2026-12-15")
  assert.equal(HeyModel.dayUrl("2026-12-15; rm -rf /"), "")
  assert.equal(HeyModel.dayUrl("../etc/passwd"), "")
})

test("pruneWeekCache keeps cache size bounded", () => {
  const cache = { a: [], b: [], c: [], d: [] }
  const nextOrder = HeyModel.pruneWeekCache(cache, ["a", "b", "c", "d"], 2)
  assert.deepEqual(nextOrder, ["c", "d"])
  assert.deepEqual(Object.keys(cache).sort(), ["c", "d"])
})

test("utf8ByteLength matches Buffer.byteLength across ASCII, accented, CJK, and emoji text", () => {
  const samples = [
    "",
    "hello world",
    "Café — résumé",
    "日本語カレンダー",
    "🎉 Launch Party 🚀"
  ]
  for (const s of samples) {
    assert.equal(HeyModel.utf8ByteLength(s), Buffer.byteLength(s, "utf8"))
  }
})

test("consumeBoundedLineChunk frames split chunks and rejects oversized lines before unbounded buffering", () => {
  let state = { buffer: "", bytes: 0 }

  let res = HeyModel.consumeBoundedLineChunk(state, '{"change":"rea', 64)
  assert.equal(res.exceeded, false)
  assert.deepEqual(res.lines, [])
  assert.equal(res.buffer, '{"change":"rea')
  assert.equal(res.bytes, 14)

  state = { buffer: res.buffer, bytes: res.bytes }
  res = HeyModel.consumeBoundedLineChunk(state, 'dy"}\r\n{"change":"recording_updated"}\n{"par', 64)
  assert.equal(res.exceeded, false)
  assert.deepEqual(res.lines, ['{"change":"ready"}', '{"change":"recording_updated"}'])
  assert.equal(res.buffer, '{"par')
  assert.equal(res.bytes, 5)

  // Oversized partial line without any newline must abort immediately and clear buffer.
  state = { buffer: res.buffer, bytes: res.bytes }
  res = HeyModel.consumeBoundedLineChunk(state, "x".repeat(60), 64)
  assert.equal(res.exceeded, true)
  assert.deepEqual(res.lines, [])
  assert.equal(res.buffer, "")
  assert.equal(res.bytes, 0)

  // Multi-byte UTF-8 characters are counted by UTF-8 bytes, not UTF-16 code units.
  const multibyte = "é".repeat(17) // 34 UTF-8 bytes, 17 JS chars
  res = HeyModel.consumeBoundedLineChunk({ buffer: "", bytes: 0 }, multibyte, 32)
  assert.equal(res.exceeded, true)
  assert.equal(res.buffer, "")
  assert.equal(res.bytes, 0)

  // Oversized completed line with newline also aborts.
  res = HeyModel.consumeBoundedLineChunk({ buffer: "", bytes: 0 }, "a".repeat(65) + "\n", 64)
  assert.equal(res.exceeded, true)
  assert.deepEqual(res.lines, [])
})

test("parseWeekEvents and parseWatchLine enforce UTF-8 byte limits", () => {
  // Multi-byte JSON exceeding MAX_JSON_BYTES in UTF-8 bytes even if char length is smaller.
  const bigTitle = "—".repeat(Math.floor(HeyModel.MAX_JSON_BYTES / 3) + 10)
  const oversizedWeek = JSON.stringify({ ok: true, data: [{ id: 1, title: bigTitle, starts_at: "2026-12-15T10:00:00Z" }] })
  assert.ok(Buffer.byteLength(oversizedWeek, "utf8") > HeyModel.MAX_JSON_BYTES)
  assert.ok(oversizedWeek.length < HeyModel.MAX_JSON_BYTES)
  const res = HeyModel.parseWeekEvents(oversizedWeek)
  assert.equal(res.ok, false)
  assert.match(res.error, /size limit/i)

  const oversizedWatch = JSON.stringify({
    change: "recording_updated",
    pad: "—".repeat(Math.floor(HeyModel.MAX_WATCH_LINE_BYTES / 3) + 10)
  })
  assert.equal(HeyModel.parseWatchLine(oversizedWatch), null)
})
