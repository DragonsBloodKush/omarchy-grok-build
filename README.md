# Grok Build for Omarchy

Install, update and launch [Grok Build](https://x.ai/build) — xAI's terminal coding agent, the `grok` command — from your Omarchy bar, the Omarchy menu and a keyboard shortcut.

- **Bar icon** (optional, it is a normal Omarchy bar widget): dim while Grok Build is not installed, accent-coloured while an update is available. Click to open Grok Build in your default Omarchy terminal. Right-click for the manager. Middle-click to refresh.
- **Omarchy menu** entries *Trigger → Grok Build* and *Update → Grok Build* (added only when you ask).
- **Keybinding** <kbd>Super</kbd> + <kbd>Shift</kbd> + <kbd>K</kbd> (added only when you ask; the plugin refuses a combination that is already taken).
- **One-step install and update** of Grok Build that needs no root, edits none of your shell files and checks what it downloads (see [Security](#security)).

Works with Omarchy 4 (the Quickshell-based shell; plugin manifest `schemaVersion: 1`), on x86_64 and aarch64 Linux. Written for a ThinkPad X1 Carbon on Arch, but nothing is machine-specific.

## Install

```sh
omarchy plugin add <repo-url> --enable
```

That clones the plugin into `~/.config/omarchy/plugins/` and puts the icon on your bar. Omarchy plugins never run install hooks, so **nothing else on your system changes yet**. Then, once:

1. Click the bar icon, or run `~/.config/omarchy/plugins/puna1.grok-build/bin/omarchy-grok-build install`. Grok Build is downloaded, verified and installed in `~/.grok`. If it is already installed it is left as it is (see [Already have Grok Build?](#already-have-grok-build)).
2. Right-click the icon (or run the same script with no arguments) for the manager and pick **Add keybinding** and/or **Add menu entries**. Each shows exactly which file it will edit, saves a copy first, and asks before it writes.
3. Sign in: open Grok Build (<kbd>Super</kbd>+<kbd>Shift</kbd>+<kbd>K</kbd> or click the icon). The first launch opens your browser. On a machine without one, use `grok login --device-auth`. For scripts, export `XAI_API_KEY`. The plugin never reads, stores or sends your credentials; they stay in `~/.grok/auth.json`, managed by `grok` itself.

Prefer a shorter command? `omarchy-grok-build integrate` adds both the menu entries and the keybinding after one confirmation, and `omarchy-grok-build` with no arguments opens the manager. To type that without the long path, add the folder to your PATH or alias it. The bar icon and the menu need neither.

### Requirements

| Needed | Why | On Omarchy |
| --- | --- | --- |
| Omarchy 4 with the plugin shell | runs the bar icon | yes |
| `python3` (standard library only) | verified download, config edits | yes |
| `jq` | reads `manifest.json` and status | yes |
| `gum` | the interactive manager (optional) | yes |
| Network access to `x.ai` and `storage.googleapis.com` over HTTPS | download and version check | needs a connection |

No other packages are installed. No sudo or pkexec is required, and none is ever used.

## Use

| You do | What happens |
| --- | --- |
| Click the bar icon / <kbd>Super</kbd>+<kbd>Shift</kbd>+<kbd>K</kbd> / *Trigger → Grok Build* | Grok Build opens in your default terminal (via `omarchy-launch-tui`, window class `org.omarchy.grok`). If it is not installed yet, the installer opens first. |
| Right-click the icon | The manager: install / update, sign in, add or remove the keybinding and menu entries, check setup. |
| *Update → Grok Build* | Installs the newest stable release in a floating terminal. |
| Middle-click the icon | Re-checks installed and latest versions now. |

Command line (`omarchy-grok-build <command>`):

```
open [args]          open grok in the default Omarchy terminal
install | update     install or update (idempotent; --force reinstalls)
status [--json]      installed / latest version, source, integration state
login                sign in
integrate [menu|keybinding|all] [--keys "SUPER + SHIFT + K"] [--yes] [--force]
unintegrate [menu|keybinding|all]
uninstall [--remove-grok] [--yes]
doctor               check dependencies and connectivity
```

The default keybinding was chosen because Omarchy's own defaults use `SUPER+K`, `SUPER+ALT+K` and `SUPER+CTRL+K` but not `SUPER+SHIFT+K`. Before writing, the plugin scans Omarchy's default bindings and your `~/.config/hypr/*.lua` and refuses a clash. Pick another with `--keys "SUPER + ALT + SHIFT + K"`.

### Bar settings

In the widget's settings (or `shell.json`): *Show version next to the icon* (off by default), *Check for updates* (on) and *Update check interval* (6 hours). The update check fetches one small text file, `https://x.ai/cli/stable`, and sends nothing about you. Turn it off and the plugin never touches the network on its own.

Move or hide the icon with `omarchy bar` (for example `omarchy bar move puna1.grok-build --section left`), or turn it off entirely with `omarchy plugin disable puna1.grok-build`.

### Already have Grok Build?

The plugin uses what you have:

- Installed from a package (Omarchy's *Install → AI → CLI → Grok Build*, or an AUR package): the plugin launches it and shows its version, but leaves updating to your package manager (`omarchy update`).
- Installed some other way outside `~/.grok`: left alone as well.
- Installed in `~/.grok` (by this plugin or by xAI's own installer): the plugin updates it in place, using the same file layout, so `grok update` keeps working too.

## Security

Grok Build runs as you and can edit files and run commands, so how it gets onto your machine matters.

What the plugin does when it installs or updates:

1. Every request is **HTTPS**; a redirect to a plain-HTTP URL or to an unexpected host is refused. Only `x.ai` and `storage.googleapis.com` are contacted.
2. The release number comes from `https://x.ai/cli/stable` (xAI's documented channel pointer), with the official bucket as a fallback.
3. The artifact is downloaded from `https://x.ai/cli/` and its **size and MD5 are compared with the object metadata that the official Google Cloud Storage bucket `grok-build-public-artifacts` reports through its JSON API** — a second, independent channel from the CDN that served the bytes. A truncated, stale or swapped download is rejected and, if the CDN copy fails, the bucket copy must pass the same checks.
4. The unpacked file must be a 64-bit **ELF executable for this CPU**, within a size cap, and must run and report exactly the requested version before it replaces anything. A failed install leaves your working copy untouched.
5. The SHA-256 of every installed release is recorded (`~/.local/state/omarchy-grok-build/installed.json`); if the same version number ever arrives with different bytes, the update is refused.
6. Everything is user-level. Nothing runs as root. Nothing is piped into a shell. Your `.bashrc`, `.zshrc` and other shell files are not edited (Omarchy already has `~/.local/bin` on `PATH`, where the plugin links `grok` if nothing is there yet).

**What it cannot do:** xAI publishes **no signatures and no checksum files** for Grok Build, so there is no vendor-signed digest to check. Steps 3–5 are the strongest verification the published artifacts allow; they protect against corruption, truncation and CDN-level tampering, not against xAI's own bucket being compromised. If you want Arch's signed-package chain instead, install Grok Build from Omarchy's package (*Install → AI → CLI → Grok Build*); the plugin will then just launch and monitor it.

The plugin does not store or transmit secrets, keys or tokens, never opens `~/.grok/auth.json` (it only checks whether the file exists, to show "not signed in yet"), and has no telemetry.

### Config edits (opt-in, reversible)

The menu and keybinding edits are made **only when you ask**, between marker lines:

```
// >>> omarchy-grok-build >>>   ...   // <<< omarchy-grok-build <<<      (menu, JSONC)
-- >>> omarchy-grok-build >>>   ...   -- <<< omarchy-grok-build <<<      (Hyprland Lua)
```

in `~/.config/omarchy/extensions/omarchy-menu.jsonc` and `~/.config/hypr/bindings.lua`. A copy of each file is saved to `~/.local/state/omarchy-grok-build/backups/` first, symlinked (dotfile-managed) files are edited through the link, and removal restores the files byte for byte. Both edits are also self-disabling: the menu rows only show, and the binding only registers, while the plugin is installed **and** enabled.

## Disable, uninstall

| Goal | Command |
| --- | --- |
| Hide the bar icon (keeps everything else) | `omarchy plugin disable puna1.grok-build` |
| Turn it back on | `omarchy plugin enable puna1.grok-build` |
| Remove the menu entries and keybinding | `omarchy-grok-build unintegrate` |
| Remove the plugin's edits **and** hide the icon | `omarchy-grok-build uninstall` |
| …and also remove the Grok Build program this plugin installed | `omarchy-grok-build uninstall --remove-grok` |
| Delete the plugin | `omarchy plugin remove puna1.grok-build` |

Your Grok sign-in, settings and sessions in `~/.grok` are **never** deleted by the plugin. Remove that folder yourself if you want them gone. Disabling the plugin hides the menu rows at once and drops the keybinding at the next Hyprland reload; `unintegrate` deletes the text outright.

Suggested order for a full removal: `omarchy-grok-build uninstall --remove-grok`, then `omarchy plugin remove puna1.grok-build`.

## How it works

Omarchy plugins are QML widgets that run inside `omarchy-shell`; `omarchy plugin add` clones the repository and runs no scripts. So this plugin is a thin bar widget (`BarWidget.qml`) plus one script:

```
manifest.json         plugin manifest (schemaVersion 1, bar-widget)
BarWidget.qml         bar icon: status, click handling
bin/omarchy-grok-build   CLI and interactive manager (bash)
lib/grokfetch.py      verified install / update / check (Python standard library)
lib/integrate.py      reversible menu + keybinding edits
tests/                offline test-suite (see below)
```

Official sources used: the install location and release channels of Grok Build from [x.ai/cli](https://x.ai/cli) and the [Grok Build docs](https://docs.grok.com/build/overview); the source of the CLI is [xai-org/grok-build](https://github.com/xai-org/grok-build).

## Development

```sh
tests/run.sh             # offline: loopback HTTPS server, compiled stand-in `grok`, simulated $HOME
tests/run.sh --online    # also installs the real Grok Build from x.ai into a throw-away $HOME
omarchy plugin validate .
```

`tests/run.sh` never touches your real home directory. Set `OMARCHY_SRC` (an Omarchy checkout) and `MARKETPLACE_SRC` (a checkout of `omacom/omarchy-plugin-marketplace`) to also run Omarchy's own manifest validator and the marketplace's compatibility and security-baseline checks.

## License

MIT. Grok Build itself is a separate product of SpaceXAI under its own terms.
