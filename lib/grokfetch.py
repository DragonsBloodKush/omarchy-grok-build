#!/usr/bin/env python3
"""Checksum-verified, user-level installer for the Grok Build CLI (`grok`).

Why this exists
---------------
xAI documents one install method for Linux: a script served from x.ai/cli that
downloads a prebuilt binary and puts it under ~/.grok. This module does the same
job without running that script and without any shell pipe-to-shell step:

  * every request is HTTPS, and a redirect to anything but HTTPS is refused;
  * the artifact is fetched from the official download host (x.ai/cli) and its
    MD5 and size are compared with the object metadata read from the public
    Google Cloud Storage bucket behind it, so a truncated or swapped CDN copy
    is rejected. That metadata is not a first-install integrity check: it is
    published by the same artifact store as the bytes;
  * before the downloaded file is made executable or run, its SHA-256 must
    match the digest pinned in grok-pins.json next to this file. A missing pin
    or a mismatch is fatal. A digest saved from an earlier download is not
    accepted in place of the pin. --force does not skip the pin;
  * only after that match: the file must be an ELF executable for this machine,
    and only then is it run, to confirm it reports the requested version;
  * a version already installed is never silently replaced by different bytes
    (the SHA-256 recorded at install time must match, unless --force);
  * nothing runs as root and nothing is written outside ~/.grok,
    ~/.local/state/omarchy-grok-build and an optional ~/.local/bin/grok link.

xAI publishes no signature and no checksum file for this binary (the upstream
installer runs it after download; the bucket has no .sha256/.sig object). The
pin in this repository is the first-install check. See README.md ("Security").

The on-disk layout matches xAI's own installer (~/.grok/downloads/grok-<platform>
and a relative ~/.grok/bin/grok symlink), so `grok update` keeps working.

Only the Python standard library is used.
"""
from __future__ import annotations

import argparse
import base64
import gzip
import hashlib
import hmac
import json
import os
import platform
import re
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

USER_AGENT = "omarchy-grok-build/0.1 (+https://x.ai/cli)"
PRIMARY_BASE = "https://x.ai/cli"
BUCKET = "grok-build-public-artifacts"
GCS_DOWNLOAD_BASE = f"https://storage.googleapis.com/{BUCKET}/cli"
GCS_META_BASE = f"https://storage.googleapis.com/storage/v1/b/{BUCKET}/o"
VERSION_RE = re.compile(r"^[0-9]+\.[0-9]+\.[0-9]+(?:-[A-Za-z0-9._]+)?$")
CHANNELS = ("stable", "alpha", "enterprise")
MAX_DOWNLOAD = 512 * 1024 * 1024  # compressed bytes
MAX_BINARY = 768 * 1024 * 1024  # decompressed bytes (decompression-bomb cap)
HTTP_TIMEOUT = 30

# Test hook: lets the test-suite point at a loopback HTTPS server. It only ever
# widens the allowed hosts to 127.0.0.1/localhost; plain http is never allowed.
_TEST_HOSTS = os.environ.get("GROKFETCH_TEST_LOOPBACK") == "1"


if _TEST_HOSTS:  # loopback test server endpoints, honoured only together with the flag above
    PRIMARY_BASE = os.environ.get("GROKFETCH_TEST_PRIMARY", PRIMARY_BASE)
    GCS_DOWNLOAD_BASE = os.environ.get("GROKFETCH_TEST_GCS_DOWNLOAD", GCS_DOWNLOAD_BASE)
    GCS_META_BASE = os.environ.get("GROKFETCH_TEST_GCS_META", GCS_META_BASE)


class FetchError(Exception):
    """A failure with a message that is safe to show to the user."""


def say(msg: str = "") -> None:
    print(msg, file=sys.stderr, flush=True)


# --------------------------------------------------------------------------
# HTTPS-only networking
# --------------------------------------------------------------------------
class _HttpsOnlyRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):  # noqa: D401
        _require_https(newurl)
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def _require_https(url: str) -> None:
    parts = urllib.parse.urlsplit(url)
    if parts.scheme != "https":
        raise FetchError(f"refusing non-HTTPS URL: {url}")
    if _TEST_HOSTS and parts.hostname in ("127.0.0.1", "localhost"):
        return
    allowed = {"x.ai", "storage.googleapis.com", "www.googleapis.com"}
    if parts.hostname not in allowed:
        raise FetchError(f"refusing unexpected host {parts.hostname!r}")


def _opener() -> urllib.request.OpenerDirector:
    import ssl

    ctx = ssl.create_default_context()  # system CA store, hostname checks on
    if _TEST_HOSTS and os.environ.get("GROKFETCH_TEST_CA"):
        ctx.load_verify_locations(os.environ["GROKFETCH_TEST_CA"])
    return urllib.request.build_opener(
        _HttpsOnlyRedirect(), urllib.request.HTTPSHandler(context=ctx)
    )


def _open(url: str):
    _require_https(url)
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    try:
        return _opener().open(req, timeout=HTTP_TIMEOUT)
    except urllib.error.HTTPError as err:
        raise FetchError(f"HTTP {err.code} for {url}") from None
    except (urllib.error.URLError, OSError) as err:
        raise FetchError(f"network error for {url}: {getattr(err, 'reason', err)}") from None


def _get_text(url: str, limit: int = 1 << 20) -> str:
    with _open(url) as resp:
        data = resp.read(limit + 1)
    if len(data) > limit:
        raise FetchError(f"unexpectedly large response from {url}")
    return data.decode("utf-8", "replace")


# --------------------------------------------------------------------------
# Platform and version helpers
# --------------------------------------------------------------------------
def platform_tag() -> str:
    if sys.platform != "linux":
        raise FetchError(f"unsupported OS: {sys.platform} (Linux only)")
    machine = platform.machine().lower()
    arch = {"x86_64": "x86_64", "amd64": "x86_64", "aarch64": "aarch64", "arm64": "aarch64"}.get(machine)
    if not arch:
        raise FetchError(f"unsupported architecture: {machine}")
    return f"linux-{arch}"


def _version_key(version: str):
    core, _, suffix = version.partition("-")
    nums = tuple(int(n) for n in core.split("."))
    # a pre-release sorts before the plain release of the same number
    return nums, (1, "") if not suffix else (0, suffix)


def latest_version(channel: str) -> str:
    if channel not in CHANNELS:
        raise FetchError(f"invalid channel {channel!r}")
    errors = []
    for base in (PRIMARY_BASE, GCS_DOWNLOAD_BASE):
        try:
            text = _get_text(f"{base}/{channel}", 4096)
        except FetchError as err:
            errors.append(str(err))
            continue
        version = (text.splitlines() or [""])[0].strip()
        if VERSION_RE.match(version):
            return version
        errors.append(f"{base}/{channel} returned an invalid version string")
    raise FetchError("could not determine the latest version: " + "; ".join(errors))


def binary_version(binary: Path) -> str | None:
    """Return the version a `grok` binary reports, or None."""
    try:
        out = subprocess.run(
            [str(binary), "--version"],
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            timeout=20,
            check=False,
        ).stdout
    except (OSError, subprocess.SubprocessError):
        return None
    match = re.search(r"\b([0-9]+\.[0-9]+\.[0-9]+(?:-[A-Za-z0-9._]+)?)\b", out)
    return match.group(1) if match else None


# --------------------------------------------------------------------------
# Paths
# --------------------------------------------------------------------------
class Paths:
    def __init__(self) -> None:
        home = Path(os.environ.get("HOME") or Path.home())
        self.home = home
        self.grok_home = Path(os.environ.get("GROK_BUILD_HOME") or home / ".grok")
        self.downloads = self.grok_home / "downloads"
        self.bin_dir = self.grok_home / "bin"
        self.link = self.bin_dir / "grok"
        state = Path(os.environ.get("XDG_STATE_HOME") or home / ".local" / "state")
        self.state_dir = state / "omarchy-grok-build"
        self.state_file = self.state_dir / "installed.json"
        self.local_bin = home / ".local" / "bin" / "grok"


def read_state(paths: Paths) -> dict:
    try:
        return json.loads(paths.state_file.read_text())
    except (OSError, ValueError):
        return {}


def write_state(paths: Paths, data: dict) -> None:
    paths.state_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
    tmp = paths.state_file.with_suffix(".tmp")
    tmp.write_text(json.dumps(data, indent=2, sort_keys=True) + "\n")
    os.replace(tmp, paths.state_file)


# --------------------------------------------------------------------------
# Pinned digests (first-install integrity)
# --------------------------------------------------------------------------
def _pins_path() -> Path:
    """The digest file trusted before any download.

    GROKFETCH_TEST_PINS replaces it only together with GROKFETCH_TEST_LOOPBACK
    (the offline test server). Any other environment keeps the file committed
    next to this module, so a stray env var cannot point a real install at a
    different pin.
    """
    override = os.environ.get("GROKFETCH_TEST_PINS")
    if override and _TEST_HOSTS:
        return Path(override)
    return Path(__file__).resolve().parent / "grok-pins.json"


def load_pins() -> dict:
    path = _pins_path()
    try:
        data = json.loads(path.read_text())
    except (OSError, ValueError):
        raise FetchError(f"pinned digests are missing or unreadable ({path.name})") from None
    if not isinstance(data, dict) or data.get("algorithm") != "sha256":
        raise FetchError("pinned digests must be a sha256 pin file")
    versions = data.get("versions")
    if not isinstance(versions, dict):
        raise FetchError("pinned digests have no versions")
    return versions


def pinned_digest(version: str, tag: str) -> str | None:
    """Return the pinned SHA-256 for version+platform, or None if that release is not pinned.

    A present but malformed digest is an error (fail closed), not a miss.
    """
    entry = load_pins().get(version)
    if entry is None:
        return None
    if not isinstance(entry, dict) or tag not in entry:
        return None
    digest = entry[tag]
    if not isinstance(digest, str) or re.fullmatch(r"[0-9a-f]{64}", digest) is None:
        raise FetchError(f"pinned digest for {version} ({tag}) is malformed")
    return digest


def _require_pin(version: str, tag: str) -> str:
    digest = pinned_digest(version, tag)
    if digest is None:
        raise FetchError(
            f"Grok Build {version} ({tag}) has no SHA-256 pinned in this plugin, "
            "so the downloaded file will not be run. "
            "Bucket metadata and a digest saved from an earlier download are not "
            "a first install check. Update this plugin when it pins that release "
            "(see README, \"Updating the pinned digest\")."
        )
    return digest


# --------------------------------------------------------------------------
# Verification
# --------------------------------------------------------------------------
def gcs_object_meta(name: str) -> dict | None:
    """Metadata (size, md5Hash) of cli/<name> in the official bucket, or None if absent."""
    url = f"{GCS_META_BASE}/{urllib.parse.quote('cli/' + name, safe='')}"
    try:
        meta = json.loads(_get_text(url))
    except FetchError as err:
        if "HTTP 404" in str(err):
            return None
        raise
    except ValueError:
        raise FetchError(f"malformed bucket metadata for {name}") from None
    if not isinstance(meta, dict) or "md5Hash" not in meta or "size" not in meta:
        raise FetchError(f"incomplete bucket metadata for {name}")
    try:
        meta["md5"] = base64.b64decode(meta["md5Hash"]).hex()
        meta["size"] = int(meta["size"])
    except (ValueError, TypeError):
        raise FetchError(f"malformed bucket metadata for {name}") from None
    return meta


def _download(url: str, dest: Path, expect_size: int, expect_md5: str, show: bool) -> str:
    """Download url to dest. Returns the sha256 of the received bytes.

    Raises FetchError (and removes dest) if size or MD5 differ from the bucket metadata.
    """
    md5, sha = hashlib.md5(usedforsecurity=False), hashlib.sha256()
    got = 0
    started = time.monotonic()
    try:
        with _open(url) as resp, open(dest, "wb") as out:
            while True:
                chunk = resp.read(1 << 20)
                if not chunk:
                    break
                got += len(chunk)
                if got > MAX_DOWNLOAD or got > expect_size:
                    raise FetchError("download is larger than the size the bucket reports")
                md5.update(chunk)
                sha.update(chunk)
                out.write(chunk)
                if show:
                    pct = got * 100 // max(expect_size, 1)
                    print(f"\r  downloading {got >> 20} / {expect_size >> 20} MiB ({pct}%)", end="", file=sys.stderr, flush=True)
    except BaseException:
        dest.unlink(missing_ok=True)
        raise
    finally:
        if show:
            print(file=sys.stderr)
    if got != expect_size:
        dest.unlink(missing_ok=True)
        raise FetchError(f"size mismatch: got {got} bytes, bucket says {expect_size}")
    if md5.hexdigest() != expect_md5:
        dest.unlink(missing_ok=True)
        raise FetchError("MD5 mismatch: the download does not match the official bucket metadata")
    say(f"  size and MD5 match the bucket metadata ({time.monotonic() - started:.1f}s)")
    return sha.hexdigest()


def _gunzip(src: Path, dest: Path) -> str:
    sha = hashlib.sha256()
    total = 0
    try:
        with gzip.open(src, "rb") as zin, open(dest, "wb") as out:
            while True:
                chunk = zin.read(1 << 20)
                if not chunk:
                    break
                total += len(chunk)
                if total > MAX_BINARY:
                    raise FetchError("decompressed binary exceeds the sanity limit")
                sha.update(chunk)
                out.write(chunk)
    except (OSError, EOFError) as err:  # gzip.BadGzipFile is an OSError
        dest.unlink(missing_ok=True)
        raise FetchError(f"corrupt archive: {err}") from None
    except BaseException:
        dest.unlink(missing_ok=True)
        raise
    return sha.hexdigest()


_ELF_MACHINE = {"x86_64": 0x3E, "aarch64": 0xB7}


def check_elf(path: Path, tag: str) -> None:
    with open(path, "rb") as fh:
        head = fh.read(20)
    if len(head) < 20 or head[:4] != b"\x7fELF" or head[4] != 2 or head[5] != 1:
        raise FetchError("downloaded file is not a 64-bit little-endian ELF executable")
    machine = int.from_bytes(head[18:20], "little")
    want = _ELF_MACHINE[tag.split("-", 1)[1]]
    if machine != want:
        raise FetchError("downloaded binary is built for a different CPU architecture")


# --------------------------------------------------------------------------
# Public operations
# --------------------------------------------------------------------------
def current_install(paths: Paths) -> dict:
    """Describe the grok that this tool manages (the ~/.grok/bin/grok link)."""
    info = {"managed": False, "binary": None, "version": None}
    if paths.link.exists():
        info["managed"] = True
        info["binary"] = str(paths.link)
        info["version"] = binary_version(paths.link)
    return info


def check(channel: str) -> dict:
    paths = Paths()
    cur = current_install(paths)
    latest = latest_version(channel)
    update = bool(
        cur["version"]
        and _version_key(latest) > _version_key(cur["version"])
    )
    return {
        "channel": channel,
        "installed": cur["version"],
        "latest": latest,
        "updateAvailable": update,
        "managed": cur["managed"],
    }


def install(channel: str, version: str | None, force: bool, link_local_bin: bool, quiet: bool) -> dict:
    tag = platform_tag()
    paths = Paths()
    target = version or latest_version(channel)
    if not VERSION_RE.match(target):
        raise FetchError(f"invalid version {target!r}")

    cur = current_install(paths)
    state = read_state(paths)
    result = {"version": target, "previous": cur["version"], "changed": False, "platform": tag}

    if cur["version"] == target and not force:
        say(f"Grok Build {target} is already installed and current.")
        _ensure_local_bin(paths, link_local_bin)
        return result
    if cur["version"] and not force and version is None and _version_key(cur["version"]) > _version_key(target):
        say(f"Installed {cur['version']} is newer than the {channel} release {target}; leaving it alone.")
        _ensure_local_bin(paths, link_local_bin)
        result["version"] = cur["version"]
        return result

    # Fail before any download when this release is not pinned. The compare
    # against the actual bytes happens again after the download, before exec.
    pinned = _require_pin(target, tag)

    say(f"{'Updating' if cur['version'] else 'Installing'} Grok Build {target} ({tag})...")
    paths.downloads.mkdir(parents=True, exist_ok=True)
    paths.bin_dir.mkdir(parents=True, exist_ok=True)

    # Prefer the gzip artifact (smaller); fall back to the raw binary.
    meta = None
    suffix = ".gz"
    name = f"grok-{target}-{tag}"
    meta = gcs_object_meta(name + ".gz")
    if meta is None:
        suffix = ""
        meta = gcs_object_meta(name)
    if meta is None:
        raise FetchError(f"version {target} is not published for {tag}")
    if meta["size"] > MAX_DOWNLOAD:
        raise FetchError("artifact is larger than the sanity limit")

    tmp_dl = _tempfile(paths.downloads, ".dl-")
    tmp_bin = _tempfile(paths.downloads, ".bin-")
    try:
        url = f"{PRIMARY_BASE}/{name}{suffix}"
        try:
            sha_dl = _download(url, tmp_dl, meta["size"], meta["md5"], not quiet and sys.stderr.isatty())
        except FetchError as err:
            # Whatever went wrong with the CDN copy (error, truncation, MD5 mismatch),
            # the bucket copy must pass the very same checks before it is used.
            say(f"  {err}; trying the bucket directly")
            sha_dl = _download(f"{GCS_DOWNLOAD_BASE}/{name}{suffix}", tmp_dl, meta["size"], meta["md5"], not quiet and sys.stderr.isatty())

        if suffix:
            sha_bin = _gunzip(tmp_dl, tmp_bin)
        else:
            shutil.copyfile(tmp_dl, tmp_bin)
            sha_bin = sha_dl

        if not hmac.compare_digest(pinned, sha_bin):
            raise FetchError(
                f"Grok Build {target} ({tag}) does not match the SHA-256 pinned in this plugin. "
                "The downloaded file was not run."
            )
        say("  SHA-256 matches the digest pinned in this plugin")

        # A digest remembered from a previous download. Not a substitute for the
        # pin above: that check has already passed. --force may replace a
        # recorded digest; it cannot skip the pin.
        known = state.get("sha256", {}).get(target)
        if known and known != sha_bin and not force:
            raise FetchError(
                f"Grok Build {target} was installed before with a different SHA-256; "
                "the artifact changed under the same version number. Refusing (use --force to override)."
            )

        check_elf(tmp_bin, tag)
        os.chmod(tmp_bin, 0o755)
        reported = binary_version(tmp_bin)
        if reported != target:
            raise FetchError(f"binary reports version {reported!r}, expected {target!r}")

        final = paths.downloads / f"grok-{tag}"
        os.replace(tmp_bin, final)
        _link(paths, final)
    finally:
        tmp_dl.unlink(missing_ok=True)
        tmp_bin.unlink(missing_ok=True)

    sha_map = dict(state.get("sha256", {}))
    sha_map[target] = sha_bin
    write_state(paths, {
        "version": target,
        "channel": channel,
        "sha256": sha_map,
        "installedAt": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
        "source": f"{PRIMARY_BASE}/{name}{suffix}",
        "verified": "https; bucket md5+size; pinned sha256; elf; version",
    })
    _write_cli_config(paths)
    _ensure_local_bin(paths, link_local_bin)
    say(f"  installed {target} -> {paths.link}")
    result["changed"] = True
    return result


def _tempfile(directory: Path, prefix: str) -> Path:
    fd, name = tempfile.mkstemp(prefix=prefix, dir=directory)
    os.close(fd)  # an open descriptor would make the later exec fail with ETXTBSY
    return Path(name)


def _link(paths: Paths, final: Path) -> None:
    """Point ~/.grok/bin/grok at the downloaded binary, like xAI's installer (relative link)."""
    rel = os.path.relpath(final, paths.bin_dir)
    tmp = paths.bin_dir / f".grok.{os.getpid()}"
    tmp.unlink(missing_ok=True)
    os.symlink(rel, tmp)
    os.replace(tmp, paths.link)


def _write_cli_config(paths: Paths) -> None:
    """Same marker xAI's installer writes, but only when there is no config at all."""
    cfg = paths.grok_home / "config.toml"
    if not cfg.exists():
        cfg.write_text('[cli]\ninstaller = "internal"\n')


def _ensure_local_bin(paths: Paths, enabled: bool) -> None:
    """Make `grok` resolvable from Omarchy's PATH (~/.local/bin) without touching shell rc files."""
    if not enabled:
        return
    link = paths.local_bin
    if link.is_symlink() or link.exists():
        return  # never replace something that is already there
    link.parent.mkdir(parents=True, exist_ok=True)
    os.symlink(paths.link, link)
    say(f"  linked {link} -> {paths.link}")


def remove_local_bin() -> bool:
    """Remove ~/.local/bin/grok only if it is our symlink."""
    paths = Paths()
    link = paths.local_bin
    if link.is_symlink() and Path(os.readlink(link)) == paths.link:
        link.unlink()
        return True
    return False


def remove_managed(purge: bool) -> list[str]:
    """Remove the managed binary. Never touches credentials, config, sessions or history."""
    paths = Paths()
    removed = []
    remove_local_bin() and removed.append(str(paths.local_bin))
    if paths.link.is_symlink():
        paths.link.unlink()
        removed.append(str(paths.link))
    if paths.downloads.is_dir():
        for item in paths.downloads.glob("grok-linux-*"):
            item.unlink(missing_ok=True)
            removed.append(str(item))
    if purge:
        shutil.rmtree(paths.state_dir, ignore_errors=True)
    else:
        paths.state_file.unlink(missing_ok=True)
    return removed


# --------------------------------------------------------------------------
def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(prog="grokfetch", description=__doc__.split("\n\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True)

    c = sub.add_parser("check", help="print installed/latest version as JSON")
    c.add_argument("--channel", default="stable", choices=CHANNELS)

    lt = sub.add_parser("latest", help="print the latest published version")
    lt.add_argument("--channel", default="stable", choices=CHANNELS)

    i = sub.add_parser("install", help="install or update (idempotent)")
    i.add_argument("--channel", default="stable", choices=CHANNELS)
    i.add_argument("--version", help="install this exact version")
    i.add_argument("--force", action="store_true", help="reinstall even if current, or if the saved digest differs (does not skip the pinned SHA-256)")
    i.add_argument("--no-local-bin", action="store_true", help="do not create ~/.local/bin/grok")
    i.add_argument("--quiet", action="store_true")

    r = sub.add_parser("remove", help="remove the managed binary (keeps ~/.grok credentials and sessions)")
    r.add_argument("--purge", action="store_true", help="also delete this tool's state directory")

    args = ap.parse_args(argv)
    try:
        if args.cmd == "latest":
            print(latest_version(args.channel))
        elif args.cmd == "check":
            print(json.dumps(check(args.channel)))
        elif args.cmd == "install":
            print(json.dumps(install(args.channel, args.version, args.force, not args.no_local_bin, args.quiet)))
        else:
            print(json.dumps({"removed": remove_managed(args.purge)}))
    except FetchError as err:
        say(f"error: {err}")
        return 1
    except KeyboardInterrupt:
        say("interrupted")
        return 130
    return 0


if __name__ == "__main__":
    sys.exit(main())
