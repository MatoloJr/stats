# Stats

A light system monitor that shows CPU, memory, storage, GPU, temperature and network in one slim bar. It warns before your machine runs out of something and names the program responsible.

**Website and downloads:** https://matolojr.github.io/stats/

| Platform | Install (one command) | Code |
|---|---|---|
| Linux (GNOME 46 to 50) | `curl -fsSL https://matolojr.github.io/stats/install.sh \| bash` | [`linux/`](linux/README.md): GNOME Shell extension (GJS) |
| Windows 10/11 | `irm https://matolojr.github.io/stats/install.ps1 \| iex` | [`windows/`](windows/README.md): native Rust/Win32 app |
| macOS | coming next | [`macos/`](macos/README.md) |

Both installers run without admin rights. They check the system first and verify the download against `SHA256SUMS`, and running one again upgrades in place. Each README covers uninstalling.

## How the repo is organised

```
linux/     GNOME Shell extension. It must be JavaScript, so it is its own app.
core/      Rust library `stats_core`: settings, warning levels, blame, bar fitting,
           build-folder rules. No OS calls; used by windows/ now and macOS next.
windows/   Rust/Win32 app (stats.exe) built on core/.
macos/     Placeholder for the next iteration.
shared/    defaults.ini: one list of setting names and defaults that every app is
           checked against (check-spec.mjs for Linux, a core test for Windows).
index.html, styles.css, app.js, assets/
           The download website (static, no build step), served by GitHub Pages
           straight from the repo root.
install.sh, install.ps1, uninstall.ps1
           The one-command installers, served next to the site.
```

The apps share **behaviour, not code**. They use the same setting names, so a key means the same thing everywhere, and CI fails if a default changes on one side without `shared/defaults.ini`. Platform-neutral logic lives in `core/` so each new native app (macOS next) only adds sensors and UI.

## Develop

```bash
cargo test --workspace             # core logic + the Windows side of the spec check
node shared/check-spec.mjs         # Linux side of the spec check
make -C linux test lint            # on Linux: gjs parser tests and ESLint
.\windows\build.ps1 -Install       # on Windows: build and install from the local build
```

Open `index.html` in a browser to work on the site. `.nojekyll` makes Pages serve every file as-is.

## Releasing

Releases are automatic. You do not tag anything.

1. Push to `main`. When **CI** passes, [`release.yml`](.github/workflows/release.yml) checks whether anything in the apps changed since the last release (`core/`, `windows/`, `linux/`, the installers, `Cargo.*`, `VERSION`). Docs-only and website-only pushes are not released.
2. If something changed, it publishes the next version as a GitHub Release, marked **Latest**, with `stats.exe`, `stats@local.shell-extension.zip`, `uninstall.ps1`, `version.txt` and `SHA256SUMS`. The tag is created for you, and the notes list the commits since the last release.
3. The one-line installers and the website's download links always take the latest release, so everyone gets the update on their next install or re-run.

**Version numbers.** `VERSION` holds `MAJOR.MINOR.PATCH`. Each release takes the next patch after the latest tag of that `MAJOR.MINOR` (0.2.0, 0.2.1, 0.2.2, …), worked out by [`scripts/next-version.sh`](scripts/next-version.sh) and written into the build by [`scripts/stamp-version.sh`](scripts/stamp-version.sh). To start a new minor or major, edit `VERSION`, `Cargo.toml` (`[workspace.package]`) and `linux/metadata.json` (`version-name`) together. `bash scripts/stamp-version.sh 0.3.0` does all three. The next release then uses it.

**By hand.** Actions › Release › **Run workflow** releases the current `main` (it still skips when nothing changed).

**Check what users get:** `curl -sSL https://github.com/MatoloJr/stats/releases/latest/download/version.txt`.

One-time setup: in the repo's Settings > Pages, set **Source** to **Deploy from a branch**, branch `main`, folder `/ (root)`. The repository must be public: Pages is only free for public repos, and the installers download release files without a token.
