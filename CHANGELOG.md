# Changelog

## 0.2.1

- Dispatch defaults to **Edit in a new git worktree** (still never `--always-approve`). If the picked folder is not a git repository, a notification says so and the picker offers in-place editing or read-only, instead of failing silently.
- The dispatch input is self-explanatory: Omarchy's input widget only supports a prompt (used as the placeholder) so that prompt is now *Describe what Grok should do, e.g. fix the failing tests*. The project and permissions pickers use clear *Grok Build: …* headers. In a terminal, gum shows a header, the example placeholder and a hint (*Enter to continue, Esc to cancel. Next you'll pick a project.*).


## 0.2.0

- **Quick dispatch** (`SUPER + ALT + SHIFT + K`, middle-click, *Grok Build: Dispatch*): type a task, pick a recent project, and Grok Build runs it headless in the background (`--prompt-file`, `--output-format json`). Read-only by default; optional worktree or in-place editing with `acceptEdits` and Grok's workspace sandbox. Never `--always-approve`. Desktop notification on completion with *Open session* / *Show result*; time limit; `jobs` list.
- **Project-aware launch**: `SUPER + SHIFT + K` and the bar click open Grok Build in the focused terminal's folder; falls back to `$HOME` or a project picker (`open_fallback`).
- **One-click resume** (`SUPER + CTRL + SHIFT + K`, *Grok Build: Resume*): recent sessions in Omarchy's menu, reopened with `grok --resume` in their folder.
- **Live bar status**: running agents, agents waiting for you (opt-in Grok hook), today's tokens; local files only, no network.
- Keybindings: three actions, default combos you already use are skipped instead of replaced; explicit conflicts refuse the change; a 0.1 binding is upgraded in place keeping your combo.
- Optional config file `~/.config/omarchy-grok-build/config`.
- Test-suite: 159 offline checks (fake headless grok, focused-terminal pty, hook events, token accounting).

## 0.1.0

- Bar widget (`puna1.grok-build`): status icon with version / update dot, click to launch.
- `omarchy-grok-build` CLI: verified install and update of Grok Build into `~/.grok`, no root.
- Opt-in Omarchy menu entries and a `SUPER + SHIFT + K` keybinding, both reversible byte-for-byte.
- Offline test-suite (89 checks) plus an `--online` real-download check.
