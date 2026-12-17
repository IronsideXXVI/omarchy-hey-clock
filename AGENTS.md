# Omarchy HEY Clock — Agent & Dev Guide

Project-specific workflow and invariants for `ironsidexxvi.hey-clock`. General Omarchy plugin guidelines live in the `omarchy-make-plugin` skill.

## Branching (Public Plugin)

- GitHub's default branch is **`prod`** on purpose: `omarchy plugin add` clones the default branch and `omarchy plugin update` fast-forwards `origin/HEAD`, so users always receive stable releases.
- Normal work still branches off **`dev`** (`feat/...`, `fix/...`, `chore/...`) and opens PRs explicitly targeting **`--base dev`**.
- Promote verified changes to users by opening a release PR from `dev` -> `prod`.

## Dev vs. Installed Plugin Copy

- Make all edits in this repository, not directly inside `~/.config/omarchy/plugins/ironsidexxvi.hey-clock`.
- **Do not symlink** `~/.config/omarchy/plugins/ironsidexxvi.hey-clock` to this repository. `omarchy plugin validate` rejects symlinks, which also causes `omarchy plugin update` to fail validation and roll back.
- Preview UI changes safely without touching the live bar:
  ```bash
  omarchy agent look plugin .
  ```
- After a release is merged into `prod`, update the installed shell copy with:
  ```bash
  omarchy plugin update ironsidexxvi.hey-clock
  ```

## Verification

Run before opening a PR:

```bash
node --test tests/hey-model.test.js
omarchy plugin validate .
```

For UI or rendering changes, also run `omarchy agent look plugin .` and inspect the output. Keep temporary screenshots out of git (`.gitignore` ignores `*.png` except `preview.png`).

## Project Invariants

- **Drop-in `omarchy.clock` replacement (`clonedFrom: omarchy.clock`):** preserve built-in clock features, keyboard shortcuts, settings behavior, and `omarchy.clock` IPC compatibility.
- **Graceful fallback:** when the `hey` CLI is missing or signed out, fall back cleanly to the normal Omarchy clock without errors or retry loops.
- **Qt 6.12 & UI safety:** qualify `qs.Commons` references cleanly (e.g. `Commons.Color.accent` in QML components) and render dynamic text through `PlainText.qml` / `Text.PlainText`.
