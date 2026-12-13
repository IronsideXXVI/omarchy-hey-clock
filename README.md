# Omarchy HEY Clock (`ironsidexxvi.hey-clock`)

An Omarchy shell plugin (`clonedFrom: omarchy.clock`) that circles dates on Omarchy's menu-bar clock calendar whenever you have an event **Circled** (`highlighted: true`) on your HEY Calendar, and marks regular event days with subtle dots and hover previews.

![Omarchy HEY Clock preview](preview.png)

## Features

- **Drop-in replacement for `omarchy.clock`**: Keeps every built-in Omarchy clock feature (bar format cycling, timezone picker, week-start toggle, ISO week numbers, year progress, Memento Mori, keyboard navigation, and `omarchy.clock` IPC shortcuts). Disabling this plugin cleanly restores the built-in clock.
- **Crossed-`X` circle for Circled events**: Draws a crisp round circle with symmetric crossed `X` tips at the top (or a plain geometric ring) around any date with a Circled HEY event.
- **Subtle dot for regular events**: Marks days with non-circled HEY events using a quiet dot beneath the date numeral so regular events never compete with circled dates.
- **Live sync via `hey watch`**: Automatically updates indicators when events change in HEY, with a shared per-shell service, week-level caching across monitors, and background revalidation for async external calendar subscriptions.
- **Hover details & quick open**: Hover any day with events to see localized start times and titles (with Circled events listed first and marked with `◎`); click any date to open that day in HEY Calendar.
- **Theme & language aware**: Follows your Omarchy theme accent and language live.

## Requirements

- [HEY CLI](https://hey.com) (`hey`) installed and signed in (`hey auth login`). If `hey` is not installed or signed out, the plugin falls back gracefully to the normal Omarchy clock.

## Install

```bash
omarchy plugin add https://github.com/IronsideXXVI/omarchy-hey-clock --enable
```

## Remove

```bash
omarchy plugin remove ironsidexxvi.hey-clock
```

Or disable it without removing it:

```bash
omarchy plugin disable ironsidexxvi.hey-clock
```

Disabling or removing the plugin automatically restores Omarchy's built-in `omarchy.clock` to its original slot in the bar.

## Settings

Configured in `~/.config/omarchy/shell.json` under the `ironsidexxvi.hey-clock` entry (or via Omarchy bar settings):

| Key | Options | Default | Description |
| --- | --- | --- | --- |
| `circleStyle` | `"handdrawn"`, `"ring"` | `"handdrawn"` | Hand-drawn pen loop or crisp geometric ring |
| `circleColor` | `"accent"`, `"hey-red"`, `"calendar"` | `"accent"` | Omarchy theme accent, HEY marker red, or event's HEY calendar color |
| `openAction` | `"app"`, `"browser"`, `"none"` | `"app"` | What happens when clicking any date |
| `liveUpdates` | `true`, `false` | `true` | Stay subscribed to HEY calendar changes via `hey watch` |

## Keyboard Shortcuts (Calendar Open)

All standard `omarchy.clock` shortcuts apply (`Left`/`Right` or `[`/`]` for months, `Up`/`Down` or `{`/`}` for years, `t`/`Enter` for today, `w` for week start), plus:

- `r`: Force-refresh HEY Calendar circles.

## Tests

```bash
node --test tests/hey-model.test.js
omarchy plugin validate .
```
